import asyncio
import logging
from collections.abc import Awaitable, Callable
from datetime import datetime, timedelta
from typing import Literal

from sauna_bridge.clock import Clock
from sauna_bridge.config import Settings
from sauna_bridge.forecast import forecast_ready_at
from sauna_bridge.klafs.client import KlafsAuthError, KlafsClient, KlafsUnavailable
from sauna_bridge.klafs.models import SaunaState, SaunaStatus
from sauna_bridge.store import Store
from sauna_bridge.tracker import Event, SessionTracker

log = logging.getLogger("sauna_bridge.poller")

BridgeStatus = Literal["ok", "klafs_login_failed", "klafs_account_locked", "klafs_unreachable"]
OnStatus = Callable[[SaunaStatus, list[Event], datetime | None], Awaitable[None]]
OnBridgeStatus = Callable[[BridgeStatus], Awaitable[None]]

_BACKOFF = (10, 30, 60, 120, 300)
_RECENT_WINDOW = timedelta(minutes=10)
_AUTH_STATUS: dict[str, BridgeStatus] = {
    "bad_credentials": "klafs_login_failed",
    "account_locked": "klafs_account_locked",
}


def _log_transition(new: BridgeStatus, reason: str) -> None:
    """Logs each bridge-status change once (operators set the bridge up via the log)."""
    match new:
        case "klafs_login_failed":
            log.warning(
                "Klafs-Anmeldung abgelehnt (bad_credentials) – keine weiteren Anmeldeversuche"
                " bis zum Neustart. Zugangsdaten in .env prüfen, erst dann neu starten."
            )
        case "klafs_account_locked":
            log.warning(
                "Klafs-Konto gesperrt (account_locked, Sicherheitskontrolle) – keine weiteren"
                " Anmeldeversuche bis zum Neustart. Konto in der Klafs-App entsperren, erst"
                " dann neu starten."
            )
        case "klafs_unreachable":
            log.warning(
                "Klafs-Server nicht erreichbar (%s) – neuer Versuch mit Wartezeit.", reason
            )
        case "ok":
            log.info("Verbindung zu Klafs wieder in Ordnung.")


def _duration(delta: timedelta) -> str:
    """timedelta → "2 h 05 min" / "7 min" (seconds dropped)."""
    minutes = int(delta.total_seconds()) // 60
    return f"{minutes // 60} h {minutes % 60:02d} min" if minutes >= 60 else f"{minutes} min"


class Poller:
    def __init__(
        self,
        client: KlafsClient,
        tracker: SessionTracker,
        store: Store,
        settings: Settings,
        clock: Clock,
        on_status: OnStatus,
        on_bridge_status: OnBridgeStatus,
    ) -> None:
        self._client = client
        self._tracker = tracker
        self._store = store
        self._settings = settings
        self._clock = clock
        self._on_status = on_status
        self._on_bridge_status = on_bridge_status
        self._wake = asyncio.Event()
        # serializes polls, so the loop and a control command never race on Klafs/tracker
        self._poll_lock = asyncio.Lock()
        self._backoff_index = -1
        self.latest: SaunaStatus | None = None
        self.latest_at: datetime | None = None
        self.forecast: datetime | None = None
        self.bridge_status: BridgeStatus = "ok"
        # last poll that saw the sauna active / scheduled; never reset by a later "off"
        self.active_seen_at: datetime | None = None
        self.scheduled_seen_at: datetime | None = None
        # when the cabin last went offline (for the log)
        self._offline_since: datetime | None = None

    async def poll_once(self, started_by: int | None = None) -> SaunaStatus | None:
        async with self._poll_lock:
            return await self._poll_locked(started_by)

    async def _poll_locked(self, started_by: int | None) -> SaunaStatus | None:
        try:
            status = await self._client.get_status()
        except KlafsAuthError as e:
            await self._set_bridge_status(_AUTH_STATUS[e.kind])
            return None
        except KlafsUnavailable as e:
            self._backoff_index = min(self._backoff_index + 1, len(_BACKOFF) - 1)
            await self._set_bridge_status("klafs_unreachable", reason=str(e))
            return None

        self._backoff_index = -1
        now = self._clock.now()
        self._log_cabin(self.latest, status, now)
        self.latest, self.latest_at = status, now
        if status.is_active:
            self.active_seen_at = now
        if status.state is SaunaState.SCHEDULED:
            self.scheduled_seen_at = now
        events = self._tracker.ingest(status, started_by)
        self.forecast = self._compute_forecast(status, now)
        await self._set_bridge_status("ok")
        try:
            await self._on_status(status, events, self.forecast)
        except Exception:
            log.exception("on_status callback failed")
        return status

    def _log_cabin(self, previous: SaunaStatus | None, status: SaunaStatus, now: datetime) -> None:
        """Logs whether the cabin is connected to Klafs and whether its remote-start release
        (cabin check) ran out: the state after a start, then each change once."""
        if previous is None:
            log.info("Sauna ist %s.", "mit Klafs verbunden" if status.connected
                     else "offline (nicht mit Klafs verbunden)")
            if not status.connected:
                self._offline_since = now
        elif previous.connected and not status.connected:
            self._offline_since = now
            log.warning("Sauna ist offline: nicht mehr mit Klafs verbunden.")
        elif not previous.connected and status.connected:
            since = self._offline_since
            self._offline_since = None
            log.info("Sauna ist wieder mit Klafs verbunden%s.",
                     f" (war {_duration(now - since)} offline)" if since else "")

        was_expired = previous is not None and previous.cabin_check_expired
        if status.cabin_check_expired and not was_expired:
            log.warning("Kabinenkontrolle abgelaufen: Fernstart gesperrt, bis sie am Bedienteil"
                        " erneuert wird.")
        elif was_expired and not status.cabin_check_expired:
            log.info("Kabinenkontrolle erneuert: Fernstart wieder möglich.")

    def _compute_forecast(self, status: SaunaStatus, now: datetime) -> datetime | None:
        if status.state is not SaunaState.HEATING:
            return None
        history = [pts for _, pts in self._store.completed_heatups(status.mode)]
        recent = self._store.recent_points(now - _RECENT_WINDOW)
        return forecast_ready_at(
            now, status.current_temperature, status.target_temperature, history, recent
        )

    async def _set_bridge_status(self, new: BridgeStatus, reason: str = "") -> None:
        if new == self.bridge_status:
            return
        self.bridge_status = new
        _log_transition(new, reason)
        try:
            await self._on_bridge_status(new)
        except Exception:
            log.exception("on_bridge_status callback failed")

    def next_interval(self) -> float:
        if self.bridge_status in ("klafs_login_failed", "klafs_account_locked"):
            return self._settings.poll_off_seconds
        if self._backoff_index >= 0:
            return _BACKOFF[self._backoff_index]
        latest = self.latest
        if latest is not None and (latest.is_active or latest.state is SaunaState.SCHEDULED):
            return self._settings.poll_active_seconds
        return self._settings.poll_off_seconds

    def poke(self) -> None:
        self._wake.set()

    async def run_forever(self) -> None:
        while True:
            try:
                await self.poll_once()
                interval = self.next_interval()
            except Exception:
                log.exception("unexpected error in poll loop")
                interval = self._settings.poll_off_seconds
            try:
                await asyncio.wait_for(self._wake.wait(), timeout=interval)
            except TimeoutError:
                pass
            self._wake.clear()
