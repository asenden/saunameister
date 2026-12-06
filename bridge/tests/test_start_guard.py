from datetime import UTC, datetime, timedelta

import pytest

from sauna_bridge.auth.start_guard import (
    InvalidChallenge,
    StartGuard,
    StartLocked,
    WrongPin,
)
from sauna_bridge.clock import FakeClock
from sauna_bridge.store import Store


@pytest.fixture
def clock():
    return FakeClock(datetime(2026, 12, 6, 16, 0, 0, tzinfo=UTC))


@pytest.fixture
def store(tmp_path):
    s = Store(str(tmp_path / "g.db"))
    yield s
    s.close()


@pytest.fixture
def guard(store, settings, clock):
    return StartGuard(store, settings, clock)


def lock(guard):
    for _ in range(5):
        c = guard.new_challenge(1)
        with pytest.raises((WrongPin, StartLocked)):
            guard.check_pin(1, c.id, "0000")


def test_correct_pin_passes(guard):
    c = guard.new_challenge(1)
    guard.check_pin(1, c.id, "2468")


def test_wrong_pin_counts_down_then_locks(guard):
    for remaining in (4, 3, 2, 1):
        c = guard.new_challenge(1)
        with pytest.raises(WrongPin) as e:
            guard.check_pin(1, c.id, "0000")
        assert e.value.remaining_attempts == remaining
    c = guard.new_challenge(1)
    with pytest.raises(StartLocked):
        guard.check_pin(1, c.id, "0000")
    c = guard.new_challenge(1)
    with pytest.raises(StartLocked):
        guard.check_pin(1, c.id, "2468")  # auch richtige PIN gesperrt


def test_lock_expires(guard, clock):
    lock(guard)
    clock.advance(15 * 60 + 1)
    c = guard.new_challenge(1)
    guard.check_pin(1, c.id, "2468")


def test_locked_until_is_fifth_failure_plus_15_min(guard, clock):
    assert guard.locked_until() is None
    start = clock.now()
    lock(guard)
    assert guard.locked_until() == start + timedelta(minutes=15)


def test_locked_attempt_records_no_extra_failure(guard, store, clock):
    lock(guard)
    c = guard.new_challenge(1)
    with pytest.raises(StartLocked):
        guard.check_pin(1, c.id, "0000")
    assert store.pin_failures_since(clock.now() - timedelta(hours=1)) == 5


def test_correct_pin_clears_failures(guard):
    for _ in range(2):
        c = guard.new_challenge(1)
        with pytest.raises(WrongPin):
            guard.check_pin(1, c.id, "0000")
    c = guard.new_challenge(1)
    guard.check_pin(1, c.id, "2468")
    c = guard.new_challenge(1)
    with pytest.raises(WrongPin) as e:
        guard.check_pin(1, c.id, "0000")
    assert e.value.remaining_attempts == 4


@pytest.mark.parametrize("pin", ["", None])
def test_empty_pin_is_wrong(guard, pin):
    c = guard.new_challenge(1)
    with pytest.raises(WrongPin):
        guard.check_pin(1, c.id, pin)


def test_wrong_attempt_consumes_challenge(guard):
    c = guard.new_challenge(1)
    with pytest.raises(WrongPin):
        guard.check_pin(1, c.id, "0000")
    with pytest.raises(InvalidChallenge):
        guard.check_pin(1, c.id, "2468")


def test_challenge_reuse_rejected(guard):
    c = guard.new_challenge(1)
    guard.check_pin(1, c.id, "2468")
    with pytest.raises(InvalidChallenge):
        guard.check_pin(1, c.id, "2468")


def test_challenge_expired(guard, clock):
    c = guard.new_challenge(1)
    clock.advance(61)
    with pytest.raises(InvalidChallenge):
        guard.check_pin(1, c.id, "2468")


def test_challenge_bound_to_device(guard):
    c = guard.new_challenge(1)
    with pytest.raises(InvalidChallenge):
        guard.check_pin(2, c.id, "2468")


def test_challenge_bound_to_purpose(guard):
    c = guard.new_challenge(1, "register")
    with pytest.raises(InvalidChallenge):
        guard.check_pin(1, c.id, "2468")


def test_consume_returns_nonce_once(guard):
    c = guard.new_challenge(1, "register")
    assert len(c.nonce) == 32
    assert guard.consume(1, c.id, "register") == c.nonce
    with pytest.raises(InvalidChallenge):
        guard.consume(1, c.id, "register")
