import asyncio
import logging
from collections.abc import Awaitable, Callable
from datetime import datetime

from sauna_bridge.clock import Clock
from sauna_bridge.klafs.client import KlafsClient, KlafsError
from sauna_bridge.klafs.models import SaunaState, SaunaStatus
from sauna_bridge.poller import Poller
from sauna_bridge.store import Store

log = logging.getLogger("sauna_bridge.supervisor")

RETRY_AFTER_SECONDS = 180
GIVE_UP_AFTER_SECONDS = 360

Alert = Callable[[str], Awaitable[None]]
Sleep = Callable[[float], Awaitable[None]]


class StartSupervisor:
    """Checks that a remote start really took effect; retries the start exactly once.

    Success means the sauna was seen active (or scheduled, for a scheduled start) at any
    poll since started(), not only at the check itself: if it heated and was then switched
    off at the panel or in the Klafs app, it must not be switched on again.
    """

    def __init__(
        self,
        client: KlafsClient,
        poller: Poller,
        store: Store,
        clock: Clock,
        alert: Alert,
        sleep: Sleep = asyncio.sleep,
    ) -> None:
        self._client = client
        self._poller = poller
        self._store = store
        self._clock = clock
        self._alert = alert
        self._sleep = sleep
        self._task: asyncio.Task[None] | None = None

    def started(self, scheduled: tuple[int, int] | None, device_id: int) -> None:
        self.stopped()
        since = self._clock.now()
        self._task = asyncio.get_running_loop().create_task(
            self._supervise(scheduled, device_id, since)
        )

    def stopped(self) -> None:
        if self._task is not None and not self._task.done():
            self._task.cancel()

    async def wait_idle(self) -> None:
        task = self._task
        if task is None:
            return
        try:
            await task
        except asyncio.CancelledError:
            pass

    async def _supervise(
        self, scheduled: tuple[int, int] | None, device_id: int, since: datetime
    ) -> None:
        try:
            await self._sleep(RETRY_AFTER_SECONDS)
            if await self._succeeded(scheduled, device_id, since):
                return
            self._store.log_event(self._clock.now(), device_id, "start_retry")
            try:
                await self._client.start(scheduled)
            except KlafsError as e:
                log.warning("start retry failed: %s", e)
                self._store.log_event(
                    self._clock.now(), device_id, "start_retry_failed", str(e)
                )
            await self._sleep(GIVE_UP_AFTER_SECONDS - RETRY_AFTER_SECONDS)
            if await self._succeeded(scheduled, device_id, since):
                return
            await self._alert("start_failed")
        except asyncio.CancelledError:
            raise
        except Exception:
            log.exception("start supervision crashed")

    async def _succeeded(
        self, scheduled: tuple[int, int] | None, device_id: int, since: datetime
    ) -> bool:
        status = await self._poller.poll_once(started_by=device_id)
        if status is not None and _is_success(status, scheduled):
            return True
        # Every poll (this one and the background loop's) updates the poller's markers; a
        # session row is only ever opened by a poll that saw the sauna active.
        seen = [self._poller.active_seen_at]
        if scheduled is not None:
            seen.append(self._poller.scheduled_seen_at)
        return any(at is not None and at >= since for at in seen)


def _is_success(status: SaunaStatus, scheduled: tuple[int, int] | None) -> bool:
    if status.state in (SaunaState.HEATING, SaunaState.READY) or status.powered_on:
        return True
    return scheduled is not None and status.state is SaunaState.SCHEDULED
