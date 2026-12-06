import asyncio
import logging
from datetime import UTC, datetime, timedelta

import pytest

from sauna_bridge.clock import FakeClock
from sauna_bridge.klafs.client import KlafsUnavailable
from sauna_bridge.klafs.models import SaunaState
from sauna_bridge.supervisor import GIVE_UP_AFTER_SECONDS, RETRY_AFTER_SECONDS, StartSupervisor
from tests.status_factory import st


class FakeClient:
    def __init__(self):
        self.start_calls = []
        self.start_error = None

    async def start(self, scheduled):
        self.start_calls.append(scheduled)
        if self.start_error:
            raise self.start_error


class FakePoller:
    """Mimics the real Poller's "seen" markers for every status it returns."""

    def __init__(self, clock):
        self.clock = clock
        self.next = []
        self.started_by = []
        self.active_seen_at = None
        self.scheduled_seen_at = None

    async def poll_once(self, started_by=None):
        self.started_by.append(started_by)
        status = self.next.pop(0) if self.next else None
        if status is not None and status.is_active:
            self.active_seen_at = self.clock.now()
        if status is not None and status.state is SaunaState.SCHEDULED:
            self.scheduled_seen_at = self.clock.now()
        return status


class FakeStore:
    def __init__(self):
        self.events = []

    def log_event(self, at, device_id, action, detail=""):
        self.events.append((device_id, action, detail))


class Env:
    def __init__(self):
        self.clock = FakeClock(datetime(2026, 1, 1, tzinfo=UTC))
        self.client = FakeClient()
        self.poller = FakePoller(self.clock)
        self.store = FakeStore()
        self.alerts = []
        self.sleeps = []
        self.gates = {}  # sleep call index -> Event to wait on

        async def alert(kind):
            self.alerts.append(kind)

        async def sleep(seconds):
            i = len(self.sleeps)
            self.sleeps.append(seconds)
            if i in self.gates:
                await self.gates[i].wait()
            else:
                await asyncio.sleep(0)

        self.sup = StartSupervisor(
            self.client,
            self.poller,
            self.store,
            self.clock,
            alert,
            sleep=sleep,
        )


@pytest.fixture
def env():
    return Env()


def test_constants():
    assert RETRY_AFTER_SECONDS == 180
    assert GIVE_UP_AFTER_SECONDS == 360


async def test_success_no_retry(env):
    env.poller.next = [st("heating", 30)]
    env.sup.started(None, 1)
    await env.sup.wait_idle()
    assert env.client.start_calls == [] and env.alerts == []
    assert env.sleeps == [180]
    assert env.poller.started_by == [1]


async def test_retry_once_then_alert(env):
    env.poller.next = [st("off", 20), st("off", 20)]
    env.sup.started(None, 1)
    await env.sup.wait_idle()
    assert env.client.start_calls == [None] and env.alerts == ["start_failed"]
    assert env.sleeps == [180, 180]
    assert (1, "start_retry", "") in env.store.events


async def test_retry_succeeds(env):
    env.poller.next = [st("off", 20), st("heating", 25)]
    env.sup.started(None, 1)
    await env.sup.wait_idle()
    assert env.client.start_calls == [None] and env.alerts == []


async def test_scheduled_counts_as_success(env):
    env.poller.next = [st("scheduled", 20, powered_on=False)]
    env.sup.started((18, 30), 1)
    await env.sup.wait_idle()
    assert env.client.start_calls == []


async def test_scheduled_state_without_scheduling_is_no_success(env):
    env.poller.next = [st("scheduled", 20, powered_on=False), st("off", 20)]
    env.sup.started(None, 1)
    await env.sup.wait_idle()
    assert env.client.start_calls == [None] and env.alerts == ["start_failed"]


async def test_stop_cancels_supervision(env):
    env.poller.next = [st("off", 20)] * 2
    env.sup.started(None, 1)
    env.sup.stopped()
    await env.sup.wait_idle()
    assert env.client.start_calls == [] and env.alerts == []


async def test_stop_during_second_wait(env):
    env.gates[1] = asyncio.Event()
    env.poller.next = [st("off", 20), st("off", 20)]
    env.sup.started(None, 1)
    for _ in range(10):
        await asyncio.sleep(0)
    assert env.client.start_calls == [None]  # retry happened, now in second wait
    env.sup.stopped()
    await env.sup.wait_idle()
    assert env.alerts == [] and env.poller.started_by == [1]


async def test_stop_during_first_wait_prevents_retry(env):
    env.gates[0] = asyncio.Event()
    env.poller.next = [st("off", 20)]
    env.sup.started(None, 1)
    await asyncio.sleep(0)
    env.sup.stopped()
    await env.sup.wait_idle()
    assert env.client.start_calls == [] and env.poller.started_by == []


async def test_poll_none_counts_as_no_success(env):
    env.poller.next = [None, None]
    env.sup.started(None, 1)
    await env.sup.wait_idle()
    assert env.client.start_calls == [None] and env.alerts == ["start_failed"]


async def test_retry_klafs_error_goes_to_second_check(env):
    env.client.start_error = KlafsUnavailable("down")
    env.poller.next = [st("off", 20), st("off", 20)]
    env.sup.started((18, 30), 2)
    await env.sup.wait_idle()
    assert env.client.start_calls == [(18, 30)]
    assert env.alerts == ["start_failed"]
    actions = [e[1] for e in env.store.events]
    assert actions == ["start_retry", "start_retry_failed"]
    assert env.poller.started_by == [2, 2]


async def test_started_replaces_running_supervision(env):
    env.gates[0] = asyncio.Event()
    env.poller.next = [st("heating", 30)]
    env.sup.started(None, 1)
    await asyncio.sleep(0)
    env.gates.clear()
    env.sup.started(None, 2)
    await env.sup.wait_idle()
    assert env.poller.started_by == [2]
    assert env.client.start_calls == [] and env.alerts == []


async def test_unexpected_exception_is_logged(env, caplog):
    async def boom(started_by=None):
        raise RuntimeError("kaputt")

    env.poller.poll_once = boom
    with caplog.at_level(logging.ERROR, logger="sauna_bridge.supervisor"):
        env.sup.started(None, 1)
        await env.sup.wait_idle()
    assert any("kaputt" in (r.exc_text or "") for r in caplog.records)


async def _background_poll_during_first_wait(env, *statuses):
    """Lets the background loop poll (statuses) while the supervisor waits for 180 s."""
    env.gates[0] = asyncio.Event()
    env.poller.next = list(statuses)
    env.sup.started(None, 1)
    await asyncio.sleep(0)
    for _ in statuses:
        env.clock.advance(30)
        await env.poller.poll_once()
    env.clock.advance(120)
    env.gates[0].set()


async def test_heating_then_stopped_locally_is_not_restarted(env):
    # remote start worked, then someone switched the sauna off at the panel / Klafs app
    await _background_poll_during_first_wait(env, st("heating", 30))
    env.poller.next = [st("off", 30)]
    await env.sup.wait_idle()
    assert env.client.start_calls == [] and env.alerts == []
    assert env.store.events == []


async def test_active_and_stopped_between_checks_is_not_restarted(env):
    # active at one background poll, already off again at the next one
    await _background_poll_during_first_wait(env, st("heating", 25), st("off", 25))
    env.poller.next = [st("off", 25)]
    await env.sup.wait_idle()
    assert env.client.start_calls == [] and env.alerts == []


async def test_activity_before_start_does_not_count(env):
    env.poller.active_seen_at = env.clock.now() - timedelta(minutes=1)
    env.poller.next = [st("off", 20), st("off", 20)]
    env.sup.started(None, 1)
    await env.sup.wait_idle()
    assert env.client.start_calls == [None] and env.alerts == ["start_failed"]


async def test_scheduled_seen_then_cancelled_is_not_rescheduled(env):
    env.gates[0] = asyncio.Event()
    env.poller.next = [st("scheduled", 20, powered_on=False)]
    env.sup.started((18, 30), 1)
    await asyncio.sleep(0)
    await env.poller.poll_once()
    env.poller.next = [st("off", 20)]
    env.gates[0].set()
    await env.sup.wait_idle()
    assert env.client.start_calls == [] and env.alerts == []


async def test_retry_worked_then_stopped_locally_no_alert(env):
    env.gates[1] = asyncio.Event()
    env.poller.next = [st("off", 20)]
    env.sup.started(None, 1)
    for _ in range(10):
        await asyncio.sleep(0)
    assert env.client.start_calls == [None]  # retried, now in second wait
    env.poller.next = [st("heating", 22)]
    await env.poller.poll_once()  # background loop sees the retry working
    env.poller.next = [st("off", 22)]
    env.gates[1].set()
    await env.sup.wait_idle()
    assert env.alerts == []


async def test_never_active_with_real_poller_retries_and_session_counts(tmp_path, settings):
    """End to end with the real Poller/Store: a session opened since start() counts as seen."""
    from sauna_bridge.poller import Poller
    from sauna_bridge.store import Store
    from sauna_bridge.tracker import SessionTracker

    clock = FakeClock(datetime(2026, 1, 1, tzinfo=UTC))
    store = Store(str(tmp_path / "s.db"))

    class Klafs(FakeClient):
        def __init__(self):
            super().__init__()
            self.statuses = []

        async def get_status(self):
            return self.statuses.pop(0)

    async def noop(*_):
        pass

    klafs = Klafs()
    poller = Poller(klafs, SessionTracker(store, clock), store, settings, clock, noop, noop)
    alerts = []

    async def alert(kind):
        alerts.append(kind)

    gate = asyncio.Event()

    async def sleep(_):
        await gate.wait()

    sup = StartSupervisor(klafs, poller, store, clock, alert, sleep=sleep)

    # 1) sauna becomes active and is switched off again between supervisor checks
    sup.started(None, 1)
    await asyncio.sleep(0)
    klafs.statuses = [st("heating", 30), st("off", 30), st("off", 30)]
    clock.advance(30)
    await poller.poll_once()
    assert store.open_session_row() is not None  # session row opened
    clock.advance(30)
    await poller.poll_once()
    assert store.open_session_row() is None  # ... and closed again
    gate.set()
    await sup.wait_idle()
    assert klafs.start_calls == [] and alerts == []

    # 2) a later start where the sauna never becomes active: retry as before
    gate.clear()
    klafs.statuses = [st("off", 20), st("off", 20)]
    clock.advance(600)
    sup.started(None, 1)
    await asyncio.sleep(0)
    gate.set()
    await sup.wait_idle()
    assert klafs.start_calls == [None] and alerts == ["start_failed"]
    store.close()
