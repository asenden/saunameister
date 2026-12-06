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

    async def poll_once(self, started_by: int | None = None) -> SaunaStatus | None:
        async with self._poll_lock:
            return await self._poll_locked(started_by)

    async def _poll_locked(self, started_by: int | None) -> SaunaStatus | None:
        try:
            status = await self._client.get_status()
        except KlafsAuthError as e:
            await self._set_bridge_status(_AUTH_STATUS[e.kind])
            return None
        except KlafsUnavailable:
            self._backoff_index = min(self._backoff_index + 1, len(_BACKOFF) - 1)
            await self._set_bridge_status("klafs_unreachable")
            return None

        self._backoff_index = -1
        now = self._clock.now()
        self.latest, self.latest_at = status, now
        events = self._tracker.ingest(status, started_by)
        self.forecast = self._compute_forecast(status, now)
        await self._set_bridge_status("ok")
        try:
            await self._on_status(status, events, self.forecast)
        except Exception:
            log.exception("on_status callback failed")
        return status

    def _compute_forecast(self, status: SaunaStatus, now: datetime) -> datetime | None:
        if status.state is not SaunaState.HEATING:
            return None
        history = [pts for _, pts in self._store.completed_heatups(status.mode)]
        recent = self._store.recent_points(now - _RECENT_WINDOW)
        return forecast_ready_at(
            now, status.current_temperature, status.target_temperature, history, recent
        )

    async def _set_bridge_status(self, new: BridgeStatus) -> None:
        if new == self.bridge_status:
            return
        self.bridge_status = new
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
