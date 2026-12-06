"""Guards starting the sauna: one-time challenges, local PIN check, lockout.

The guard never talks to Klafs; a wrong PIN therefore can never reach it.
"""

import hmac
import secrets
import threading
from dataclasses import dataclass
from datetime import datetime, timedelta
from typing import Literal

from sauna_bridge.clock import Clock
from sauna_bridge.config import Settings
from sauna_bridge.store import Store

PIN_MAX_FAILURES = 5
PIN_LOCK_MINUTES = 15
CHALLENGE_TTL_SECONDS = 60

Purpose = Literal["start", "register_pin", "register_webauthn"]


@dataclass
class Challenge:
    id: str
    nonce: bytes
    expires_at: datetime


class StartDenied(Exception):
    pass


class StartLocked(StartDenied):
    def __init__(self, until: datetime) -> None:
        super().__init__(f"start locked until {until.isoformat()}")
        self.until = until


class WrongPin(StartDenied):
    def __init__(self, remaining_attempts: int) -> None:
        super().__init__(f"wrong PIN, {remaining_attempts} attempts remaining")
        self.remaining_attempts = remaining_attempts


class InvalidChallenge(StartDenied):
    pass


class StartGuard:
    def __init__(self, store: Store, settings: Settings, clock: Clock) -> None:
        self._store = store
        self._settings = settings
        self._clock = clock
        self._lock = threading.Lock()

    def new_challenge(self, device_id: int, purpose: Purpose = "start") -> Challenge:
        challenge = Challenge(
            id=secrets.token_urlsafe(16),
            nonce=secrets.token_bytes(32),
            expires_at=self._clock.now() + timedelta(seconds=CHALLENGE_TTL_SECONDS),
        )
        self._store.add_challenge(
            challenge.id, device_id, purpose, challenge.nonce, challenge.expires_at
        )
        return challenge

    def consume(self, device_id: int, challenge_id: str, purpose: Purpose) -> bytes:
        nonce = self._store.consume_challenge(challenge_id, device_id, purpose, self._clock.now())
        if nonce is None:
            raise InvalidChallenge("unknown, expired or already used challenge")
        return nonce

    def locked_until(self) -> datetime | None:
        """Start is locked for 15 min from the failure that completes 5 within 15 min."""
        window = timedelta(minutes=PIN_LOCK_MINUTES)
        now = self._clock.now()
        times = self._store.pin_failure_times_since(now - 2 * window)
        locking = [
            f
            for f in times
            if f > now - window
            and sum(1 for g in times if f - window <= g <= f) >= PIN_MAX_FAILURES
        ]
        return max(locking) + window if locking else None

    def check_pin(
        self, device_id: int, challenge_id: str, pin: str | None, purpose: Purpose = "start"
    ) -> None:
        # One lock around the whole check-then-record sequence, so concurrent
        # attempts cannot all pass the lockout check before a failure is recorded.
        with self._lock:
            until = self.locked_until()
            if until is not None:
                # every attempt burns the challenge, locked or not
                self._store.consume_challenge(challenge_id, device_id, purpose, self._clock.now())
                raise StartLocked(until)
            self.consume(device_id, challenge_id, purpose)
            expected = self._settings.klafs_pin.encode("utf-8")
            if pin and hmac.compare_digest(pin.encode("utf-8"), expected):
                self._store.clear_pin_failures()
                return
            self._store.add_pin_failure(self._clock.now())
            until = self.locked_until()
            if until is not None:
                raise StartLocked(until)
            failures = self._store.pin_failures_since(
                self._clock.now() - timedelta(minutes=PIN_LOCK_MINUTES)
            )
            raise WrongPin(PIN_MAX_FAILURES - failures)
