import pytest

from sauna_bridge.store import Store
from sauna_bridge.tracker import EventKind, SessionTracker
from tests.status_factory import st


@pytest.fixture
def clock(fake_clock):
    return fake_clock


@pytest.fixture
def tracker(tmp_path, clock):
    return SessionTracker(Store(str(tmp_path / "t.db")), clock)


def kinds(events):
    return [e.kind for e in events]


def test_start_ready_end_sequence(tracker, clock):
    assert kinds(tracker.ingest(st("off", 24))) == []
    assert kinds(tracker.ingest(st("heating", 25))) == [EventKind.SESSION_STARTED]
    clock.advance(50 * 60)
    ev = tracker.ingest(st("ready", 80))
    assert kinds(ev) == [EventKind.BECAME_READY] and ev[0].detail["heatup_minutes"] == 50
    clock.advance(60)
    ev = tracker.ingest(st("off", 79))
    assert kinds(ev) == [EventKind.SESSION_ENDED]
    assert ev[0].detail["duration_minutes"] == 51
    assert tracker.store.open_session_row() is None


def test_offline_keeps_session_open_and_reports_once(tracker, clock):
    tracker.ingest(st("heating", 30))
    assert kinds(tracker.ingest(st("offline", None))) == [EventKind.MODULE_OFFLINE]
    assert tracker.ingest(st("offline", None)) == []
    assert tracker.store.open_session_row() is not None


def test_not_rising_after_15_minutes_flat(tracker, clock):
    tracker.ingest(st("heating", 40))
    for _ in range(31):
        clock.advance(30)
        ev = tracker.ingest(st("heating", 40))
    assert EventKind.NOT_RISING in kinds(ev)


def test_not_rising_only_once(tracker, clock):
    tracker.ingest(st("heating", 40))
    seen = 0
    for _ in range(40):
        clock.advance(30)
        seen += kinds(tracker.ingest(st("heating", 40))).count(EventKind.NOT_RISING)
    assert seen == 1


def test_rising_temperature_no_alert(tracker, clock):
    for i in range(40):
        clock.advance(30)
        ev = tracker.ingest(st("heating", 30 + i))
    assert EventKind.NOT_RISING not in kinds(ev)


def test_sentinel_values_do_not_affect_max_or_not_rising(tracker, clock):
    tracker.ingest(st("heating", 50))
    tracker.ingest(st("heating", None))
    assert tracker.store.open_session_row().max_temperature == 50


def test_scheduled_does_not_open_session(tracker):
    assert tracker.ingest(st("scheduled", 22, powered_on=False)) == []


def test_measurements_carry_session_id(tracker):
    tracker.ingest(st("off", 24))
    ev = tracker.ingest(st("heating", 25))
    sid = ev[0].session_id
    assert len(tracker.store.session_points(sid)) == 1


def test_gap_then_single_reading_no_not_rising(tracker, clock):
    tracker.ingest(st("heating", 40))
    for _ in range(28):
        clock.advance(30)
        tracker.ingest(st("offline", None))
    clock.advance(30)
    ev = tracker.ingest(st("heating", 40))
    assert EventKind.NOT_RISING not in kinds(ev)
