import argparse
import asyncio
import logging
import sys
from collections import Counter
from zoneinfo import ZoneInfo

import qrcode

from sauna_bridge.api.container import Container
from sauna_bridge.auth.devices import DeviceAuth
from sauna_bridge.auth.passkeys import PasskeyService
from sauna_bridge.auth.start_guard import StartGuard
from sauna_bridge.clock import Clock, SystemClock
from sauna_bridge.config import ConfigError, Settings, load_settings
from sauna_bridge.klafs.client import KlafsAuthError, KlafsClient, KlafsError
from sauna_bridge.klafs.models import Mode, SaunaState
from sauna_bridge.notify.apns import ApnsClient
from sauna_bridge.notify.dispatcher import Dispatcher
from sauna_bridge.poller import Poller
from sauna_bridge.store import Store
from sauna_bridge.supervisor import StartSupervisor
from sauna_bridge.tracker import SessionTracker

log = logging.getLogger("sauna_bridge")
_SYSTEM_CLOCK = SystemClock()


def _pair() -> int:
    settings = load_settings()
    store = Store(settings.db_path)
    try:
        pc = DeviceAuth(store, settings, SystemClock()).create_pairing_code()
    finally:
        store.close()
    local = pc.expires_at.astimezone(ZoneInfo(settings.timezone))
    print(f"Code: {pc.code}")
    print(f"Gültig bis {local:%d.%m.%Y %H:%M:%S} ({settings.timezone})")
    qr = qrcode.QRCode()
    qr.add_data(pc.qr_payload)
    qr.print_ascii()
    return 0


def build_container(settings: Settings, clock: Clock = _SYSTEM_CLOCK) -> Container:
    """Builds the real object graph used by `serve`."""
    store = Store(settings.db_path)
    client = KlafsClient(settings)
    apns = ApnsClient(settings, clock)
    # The dispatcher needs neither poller nor supervisor, so it is built first and both
    # get its callbacks: poller -> dispatcher <- supervisor, no construction cycle.
    dispatcher = Dispatcher(store, apns, settings, clock)
    tracker = SessionTracker(store, clock)
    poller = Poller(
        client, tracker, store, settings, clock,
        on_status=dispatcher.on_status,
        on_bridge_status=dispatcher.on_bridge_status,
    )
    guard = StartGuard(store, settings, clock)  # the only one: API and passkeys share it
    return Container(
        settings=settings,
        clock=clock,
        store=store,
        client=client,
        tracker=tracker,
        poller=poller,
        devices=DeviceAuth(store, settings, clock),
        guard=guard,
        passkeys=PasskeyService(store, guard, settings),
        supervisor=StartSupervisor(client, poller, store, clock, alert=dispatcher.alert),
        notifier=dispatcher,
        apns=apns,
    )


def configure_logging() -> None:
    logging.basicConfig(
        level=logging.INFO, format="%(asctime)s %(levelname)s %(name)s: %(message)s"
    )
    # httpx logs every request URL at INFO; APNs URLs end in the device token
    logging.getLogger("httpx").setLevel(logging.WARNING)


TRUSTED_PROXIES = "127.0.0.1,::1,172.16.0.0/12"


def _serve() -> int:
    import uvicorn

    from sauna_bridge.api.app import create_app

    configure_logging()
    settings = load_settings()
    c = build_container(settings)
    if c.apns is not None and not c.apns.enabled:
        log.warning("APNS_KEY_PATH/APNS_KEY_ID not set: push notifications are disabled")
    # Only the DSM reverse proxy can reach the port (compose publishes 127.0.0.1:8085); it
    # reaches the container from the Docker network. Trust just that hop: with "*" uvicorn
    # takes the left-most X-Forwarded-For entry, which any client can write itself.
    server = uvicorn.Server(
        uvicorn.Config(
            create_app(c),
            host="0.0.0.0",
            port=8080,
            proxy_headers=True,
            forwarded_allow_ips=TRUSTED_PROXIES,
        )
    )

    async def run() -> None:
        try:
            await server.serve()
        finally:
            await c.aclose()

    asyncio.run(run())
    return 0


_MODE_LABELS = {Mode.SAUNA: "Sauna", Mode.SANARIUM: "Sanarium", Mode.INFRARED: "Infrarot"}
_STATE_LABELS = {
    SaunaState.OFF: "aus",
    SaunaState.SCHEDULED: "Start geplant",
    SaunaState.HEATING: "heizt auf",
    SaunaState.READY: "bereit",
    SaunaState.OFFLINE: "WLAN-Modul offline",
}
_NO_RETRY = "Es wurde kein weiterer Versuch unternommen."


def _celsius(value: int | None) -> str:
    return "–" if value is None else f"{value} °C"


async def _probe_async() -> int:
    """Read-only check against the real Klafs cloud: one login, status, programs."""
    settings = load_settings()
    client = KlafsClient(settings)
    try:
        await client.login()
        status = await client.get_status()
        programs = await client.get_programs()
    except KlafsAuthError as e:
        if e.kind == "account_locked":
            reason = "Konto gesperrt (Sicherheitskontrolle). Bitte in der Klafs-App entsperren."
        else:
            reason = (
                "Benutzername oder Passwort abgelehnt. Bitte KLAFS_USERNAME/KLAFS_PASSWORD "
                "prüfen, bevor du es erneut versuchst – nach 3 Fehlversuchen sperrt Klafs "
                "das Konto."
            )
        print(f"Klafs-Anmeldung fehlgeschlagen: {reason}\n{_NO_RETRY}", file=sys.stderr)
        return 1
    except KlafsError as e:
        print(f"Klafs nicht erreichbar oder unerwartete Antwort: {e}\n{_NO_RETRY}",
              file=sys.stderr)
        return 1
    finally:
        await client.aclose()

    per_mode = Counter(p.mode for p in programs)
    counts = "/".join(str(per_mode[m]) for m in _MODE_LABELS)
    print("Klafs-Anmeldung erfolgreich (nur lesend, kein Steuerbefehl gesendet).")
    print(f"Sauna-ID: {status.sauna_id}")
    print(f"Modus: {_MODE_LABELS[status.mode]}")
    print(f"Zustand: {_STATE_LABELS[status.state]} ({status.state.value})")
    print(
        f"Ist/Soll: {_celsius(status.current_temperature)} / "
        f"{_celsius(status.target_temperature)}"
    )
    if status.current_humidity is not None:
        print(f"Feuchte: {status.current_humidity} %")
    print(f"{len(programs)} Programme ({counts}) – Sauna/Sanarium/Infrarot")
    return 0


def _probe() -> int:
    return asyncio.run(_probe_async())


async def _test_push_async() -> int:
    """Sends a test alert to every paired device; never talks to Klafs."""
    settings = load_settings()
    clock = SystemClock()
    apns = ApnsClient(settings, clock)
    if not apns.enabled:
        await apns.aclose()
        print("Push ist aus: APNS_KEY_PATH/APNS_KEY_ID fehlen.", file=sys.stderr)
        return 1
    store = Store(settings.db_path)
    try:
        results = await Dispatcher(store, apns, settings, clock).send_test()
    finally:
        await apns.aclose()
        store.close()
    delivered = 0
    for device, result in results:
        if result is None:
            outcome = "kein Push-Token (App auf dem Gerät einmal öffnen)"
        elif result.status == 200:
            outcome = "zugestellt"
            delivered += 1
        elif result.status == 0:
            outcome = f"nicht gesendet ({result.reason})"
        else:
            outcome = f"von Apple abgelehnt ({result.status} {result.reason})"
        print(f"{device.name} ({device.person}): {outcome}")
    if not results:
        print("Keine gekoppelten Geräte.")
    return 0 if delivered else 1


def main(argv: list[str] | None = None) -> int:
    parser = argparse.ArgumentParser(prog="sauna_bridge")
    sub = parser.add_subparsers(dest="command", required=True)
    sub.add_parser("pair", help="Create a one-time pairing code for a new device")
    sub.add_parser("serve", help="Run the HTTP API on port 8080")
    sub.add_parser("probe", help="Read-only check: one Klafs login, status and programs")
    sub.add_parser("test-push", help="Send a test notification to every paired device")
    args = parser.parse_args(argv)
    try:
        if args.command == "pair":
            return _pair()
        if args.command == "serve":
            return _serve()
        if args.command == "probe":
            return _probe()
        if args.command == "test-push":
            return asyncio.run(_test_push_async())
    except ConfigError as e:
        print(f"Konfigurationsfehler: {e}", file=sys.stderr)
        return 2
    return 1


if __name__ == "__main__":
    sys.exit(main())
