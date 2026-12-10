import asyncio
import dataclasses
import logging

import pytest

from sauna_bridge.klafs.client import KlafsAuthError, KlafsUnavailable
from sauna_bridge.poller import Poller
from sauna_bridge.store import Store
from sauna_bridge.tracker import EventKind, SessionTracker
from tests.status_factory import st


class FakeKlafsClient:
    def __init__(self):
        self.statuses = []
        self.error: Exception | None = None
        self.calls = 0

    def raise_auth(self, kind):
        self.error = KlafsAuthError(kind)

    def raise_unavailable(self):
        self.error = KlafsUnavailable("down")

    async def get_status(self):
        self.calls += 1
        if self.error is not None:
            raise self.error
        return self.statuses.pop(0)


@pytest.fixture
def fake_client():
    return FakeKlafsClient()


@pytest.fixture
def calls():
    return []


@pytest.fixture
def bridge_calls():
    return []


def make_poller(fake_client, tmp_path, fake_clock, settings, on_status, bridge_calls):
    store = Store(str(tmp_path / "p.db"))

    async def on_bridge(s):
        bridge_calls.append(s)

    return Poller(
        fake_client,
        SessionTracker(store, fake_clock),
        store,
        settings,
        fake_clock,
        on_status,
        on_bridge,
    )


@pytest.fixture
def poller(fake_client, tmp_path, fake_clock, settings, calls, bridge_calls):
    async def on_status(status, events, forecast):
        calls.append((status, events, forecast))

    return make_poller(fake_client, tmp_path, fake_clock, settings, on_status, bridge_calls)


@pytest.fixture
def poller_with_failing_callback(fake_client, tmp_path, fake_clock, settings, bridge_calls):
    async def on_status(status, events, forecast):
        raise RuntimeError("boom")

    return make_poller(fake_client, tmp_path, fake_clock, settings, on_status, bridge_calls)


async def test_poll_once_feeds_tracker_and_callback(poller, fake_client, calls, fake_clock):
    fake_client.statuses = [st("heating", 40)]
    result = await poller.poll_once()
    assert calls[0][1][0].kind is EventKind.SESSION_STARTED and poller.bridge_status == "ok"
    assert result is poller.latest and poller.latest_at == fake_clock.now()


async def test_forecast_while_heating(poller, fake_client, calls, fake_clock):
    fake_client.statuses = [st("heating", 40), st("heating", 50)]
    await poller.poll_once()
    fake_clock.advance(6 * 60)
    await poller.poll_once()
    assert calls[1][2] is not None and calls[1][2] > fake_clock.now()
    assert poller.forecast == calls[1][2]


async def test_no_forecast_when_not_heating(poller, fake_client, calls):
    fake_client.statuses = [st("off", 20)]
    await poller.poll_once()
    assert calls[0][2] is None and poller.forecast is None


def test_intervals(poller):
    poller.latest = st("off", 20)
    assert poller.next_interval() == 150
    poller.latest = st("heating", 40)
    assert poller.next_interval() == 30
    poller.latest = st("scheduled", 20)
    assert poller.next_interval() == 30


async def test_login_failure_sets_bridge_status_and_stops_polling_logins(
    poller, fake_client, bridge_calls
):
    fake_client.raise_auth("bad_credentials")
    assert await poller.poll_once() is None
    await poller.poll_once()
    assert poller.bridge_status == "klafs_login_failed" and bridge_calls == ["klafs_login_failed"]
    assert poller.next_interval() == 150


async def test_account_locked_mapping(poller, fake_client, bridge_calls):
    fake_client.raise_auth("account_locked")
    await poller.poll_once()
    assert poller.bridge_status == "klafs_account_locked"
    assert bridge_calls == ["klafs_account_locked"]


async def test_unreachable_backoff_and_reset(poller, fake_client, bridge_calls):
    fake_client.raise_unavailable()
    for expected in (10, 30, 60, 120, 300, 300):
        await poller.poll_once()
        assert poller.next_interval() == expected
    assert poller.bridge_status == "klafs_unreachable" and bridge_calls == ["klafs_unreachable"]
    fake_client.error = None
    fake_client.statuses = [st("off", 20)]
    await poller.poll_once()
    assert poller.bridge_status == "ok" and poller.next_interval() == 150
    assert bridge_calls == ["klafs_unreachable", "ok"]


async def test_callback_exception_does_not_kill_poller(poller_with_failing_callback, fake_client):
    fake_client.statuses = [st("off", 20)]
    assert await poller_with_failing_callback.poll_once() is not None


async def test_run_forever_polls_pokes_and_cancels(fake_client, tmp_path, fake_clock, settings):
    settings = dataclasses.replace(settings, poll_off_seconds=3600, poll_active_seconds=3600)
    seen = []

    async def on_status(status, events, forecast):
        seen.append(status)

    async def on_bridge(s):
        pass

    store = Store(str(tmp_path / "r.db"))
    p = Poller(
        fake_client, SessionTracker(store, fake_clock), store, settings, fake_clock,
        on_status, on_bridge,
    )
    fake_client.statuses = [st("off", 20), st("off", 21)]
    task = asyncio.create_task(p.run_forever())
    for _ in range(100):
        if len(seen) == 1:
            break
        await asyncio.sleep(0.01)
    assert len(seen) == 1
    p.poke()
    for _ in range(100):
        if len(seen) == 2:
            break
        await asyncio.sleep(0.01)
    assert len(seen) == 2
    task.cancel()
    with pytest.raises(asyncio.CancelledError):
        await task


async def test_concurrent_poll_once_calls_do_not_overlap(poller, fake_client):
    in_flight = 0
    max_in_flight = 0

    async def slow_get_status():
        nonlocal in_flight, max_in_flight
        in_flight += 1
        max_in_flight = max(max_in_flight, in_flight)
        await asyncio.sleep(0.01)
        in_flight -= 1
        return st("off", 20)

    fake_client.get_status = slow_get_status
    results = await asyncio.gather(poller.poll_once(), poller.poll_once())
    assert all(r is not None for r in results) and max_in_flight == 1


async def test_poller_remembers_when_it_last_saw_active_and_scheduled(
    poller, fake_client, fake_clock
):
    assert poller.active_seen_at is None and poller.scheduled_seen_at is None
    fake_client.statuses = [st("heating", 30), st("off", 30), st("scheduled", 20, powered_on=False)]
    await poller.poll_once()
    seen = fake_clock.now()
    fake_clock.advance(30)
    await poller.poll_once()
    assert poller.active_seen_at == seen  # an off poll does not erase it
    fake_clock.advance(30)
    await poller.poll_once()
    assert poller.scheduled_seen_at == fake_clock.now() and poller.active_seen_at == seen


def _poller_logs(caplog):
    return [(r.levelno, r.getMessage()) for r in caplog.records if r.name == "sauna_bridge.poller"]


async def test_bad_credentials_logged_once_in_german(poller, fake_client, caplog):
    fake_client.raise_auth("bad_credentials")
    with caplog.at_level(logging.INFO, logger="sauna_bridge.poller"):
        await poller.poll_once()
        await poller.poll_once()
    assert _poller_logs(caplog) == [
        (
            logging.WARNING,
            "Klafs-Anmeldung abgelehnt (bad_credentials) – keine weiteren Anmeldeversuche bis"
            " zum Neustart. Zugangsdaten in .env prüfen, erst dann neu starten.",
        )
    ]


async def test_account_locked_logged_once_in_german(poller, fake_client, caplog):
    fake_client.raise_auth("account_locked")
    with caplog.at_level(logging.INFO, logger="sauna_bridge.poller"):
        await poller.poll_once()
        await poller.poll_once()
    assert _poller_logs(caplog) == [
        (
            logging.WARNING,
            "Klafs-Konto gesperrt (account_locked, Sicherheitskontrolle) – keine weiteren"
            " Anmeldeversuche bis zum Neustart. Konto in der Klafs-App entsperren, erst dann"
            " neu starten.",
        )
    ]


async def test_unreachable_and_recovery_logged_on_transition_only(poller, fake_client, caplog):
    with caplog.at_level(logging.INFO, logger="sauna_bridge.poller"):
        fake_client.statuses = [st("off", 20)]
        await poller.poll_once()  # ok -> ok: nothing
        fake_client.raise_unavailable()
        for _ in range(3):
            await poller.poll_once()
        fake_client.error = None
        fake_client.statuses = [st("off", 20), st("off", 20)]
        await poller.poll_once()
        await poller.poll_once()
    assert _poller_logs(caplog) == [
        (logging.INFO, "Sauna ist mit Klafs verbunden."),
        (logging.WARNING, "Klafs-Server nicht erreichbar (down) – neuer Versuch mit Wartezeit."),
        (logging.INFO, "Verbindung zu Klafs wieder in Ordnung."),
    ]


async def test_cabin_connection_logged_at_start_and_on_change(poller, fake_client, fake_clock, caplog):
    with caplog.at_level(logging.INFO, logger="sauna_bridge.poller"):
        fake_client.statuses = [st("off", 20), st("offline", None), st("offline", None), st("off", 20)]
        await poller.poll_once()
        await poller.poll_once()
        fake_clock.advance(2 * 3600 + 5 * 60 + 30)
        await poller.poll_once()
        await poller.poll_once()
    assert _poller_logs(caplog) == [
        (logging.INFO, "Sauna ist mit Klafs verbunden."),
        (logging.WARNING, "Sauna ist offline: nicht mehr mit Klafs verbunden."),
        (logging.INFO, "Sauna ist wieder mit Klafs verbunden (war 2 h 05 min offline)."),
    ]


async def test_offline_at_start_is_logged_and_its_end_timed(poller, fake_client, fake_clock, caplog):
    with caplog.at_level(logging.INFO, logger="sauna_bridge.poller"):
        fake_client.statuses = [st("offline", None), st("off", 20)]
        await poller.poll_once()
        fake_clock.advance(7 * 60)
        await poller.poll_once()
    assert _poller_logs(caplog) == [
        (logging.INFO, "Sauna ist offline (nicht mit Klafs verbunden)."),
        (logging.INFO, "Sauna ist wieder mit Klafs verbunden (war 7 min offline)."),
    ]


async def test_cabin_check_expiry_and_renewal_logged_once(poller, fake_client, caplog):
    with caplog.at_level(logging.INFO, logger="sauna_bridge.poller"):
        fake_client.statuses = [
            st("off", 20), st("off", 20, cabin_check_expired=True),
            st("off", 20, cabin_check_expired=True), st("off", 20),
        ]
        for _ in range(4):
            await poller.poll_once()
    assert _poller_logs(caplog)[1:] == [
        (logging.WARNING, "Kabinenkontrolle abgelaufen: Fernstart gesperrt, bis sie am Bedienteil"
                          " erneuert wird."),
        (logging.INFO, "Kabinenkontrolle erneuert: Fernstart wieder möglich."),
    ]
