import argparse
import os
import sys
from zoneinfo import ZoneInfo

import qrcode

from sauna_bridge.auth.devices import DeviceAuth
from sauna_bridge.auth.passkeys import PasskeyService
from sauna_bridge.auth.start_guard import StartGuard
from sauna_bridge.clock import SystemClock
from sauna_bridge.config import ConfigError, load_settings
from sauna_bridge.klafs.client import KlafsClient
from sauna_bridge.poller import Poller
from sauna_bridge.store import Store
from sauna_bridge.tracker import SessionTracker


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


class _NoSupervisor:
    # placeholder until Task 15 wires the StartSupervisor
    def started(self, scheduled: tuple[int, int] | None, device_id: int) -> None:
        pass

    def stopped(self) -> None:
        pass


class _NoNotifier:
    # placeholder until Task 15 wires the push Dispatcher
    async def refresh_device_push(self, device_id: int) -> None:
        pass


async def _ignore(*_: object) -> None:
    pass


def _serve() -> int:
    import uvicorn

    from sauna_bridge.api.app import create_app
    from sauna_bridge.api.container import Container

    settings = load_settings(os.environ)
    clock = SystemClock()
    store = Store(settings.db_path)
    try:
        client = KlafsClient(settings)
        tracker = SessionTracker(store, clock)
        guard = StartGuard(store, settings, clock)
        container = Container(
            settings=settings,
            clock=clock,
            store=store,
            client=client,
            tracker=tracker,
            poller=Poller(client, tracker, store, settings, clock, _ignore, _ignore),
            devices=DeviceAuth(store, settings, clock),
            guard=guard,
            passkeys=PasskeyService(store, guard, settings),
            supervisor=_NoSupervisor(),
            notifier=_NoNotifier(),
        )
        uvicorn.run(create_app(container), host="0.0.0.0", port=8080, proxy_headers=True)
    finally:
        store.close()
    return 0


def main(argv: list[str] | None = None) -> int:
    parser = argparse.ArgumentParser(prog="sauna_bridge")
    sub = parser.add_subparsers(dest="command", required=True)
    sub.add_parser("pair", help="Create a one-time pairing code for a new device")
    sub.add_parser("serve", help="Run the HTTP API on port 8080")
    args = parser.parse_args(argv)
    try:
        if args.command == "pair":
            return _pair()
        if args.command == "serve":
            return _serve()
    except ConfigError as e:
        print(f"Konfigurationsfehler: {e}", file=sys.stderr)
        return 2
    return 1


if __name__ == "__main__":
    sys.exit(main())
