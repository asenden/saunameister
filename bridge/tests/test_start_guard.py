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
    c = guard.new_challenge(1, "register_pin")
    with pytest.raises(InvalidChallenge):
        guard.check_pin(1, c.id, "2468")


def test_consume_returns_nonce_once(guard):
    c = guard.new_challenge(1, "register_webauthn")
    assert len(c.nonce) == 32
    assert guard.consume(1, c.id, "register_webauthn") == c.nonce
    with pytest.raises(InvalidChallenge):
        guard.consume(1, c.id, "register_webauthn")


def test_lock_lasts_15_min_from_fifth_failure_in_window(guard, clock):
    t0 = clock.now()

    def at(seconds, exc):
        clock.advance(seconds - (clock.now() - t0).total_seconds())
        c = guard.new_challenge(1)
        with pytest.raises(exc):
            guard.check_pin(1, c.id, "0000")

    for s in (0, 60, 120, 180):
        at(s, WrongPin)
    at(14 * 60 + 59, StartLocked)
    for s in (15 * 60 + 30, 29 * 60 + 58):
        clock.advance(s - (clock.now() - t0).total_seconds())
        assert guard.locked_until() == t0 + timedelta(minutes=29, seconds=59)
    clock.advance(2)
    assert guard.locked_until() is None


def test_locked_attempt_consumes_challenge(guard, store, clock):
    lock(guard)
    c = guard.new_challenge(1)
    with pytest.raises(StartLocked):
        guard.check_pin(1, c.id, "2468")
    assert store.consume_challenge(c.id, 1, "start", clock.now()) is None


def test_concurrent_guesses_limited_to_five(guard, store, clock):
    import threading

    n = 12
    challenges = [guard.new_challenge(1) for _ in range(n)]
    barrier = threading.Barrier(n)
    results = []

    def attempt(c):
        barrier.wait()
        try:
            guard.check_pin(1, c.id, "0000")
        except (WrongPin, StartLocked) as e:
            results.append(type(e))

    threads = [threading.Thread(target=attempt, args=(c,)) for c in challenges]
    for t in threads:
        t.start()
    for t in threads:
        t.join()
    assert len(results) == n
    assert results.count(WrongPin) <= 4
    assert store.pin_failures_since(clock.now() - timedelta(hours=1)) == 5
