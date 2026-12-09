"""Per-address limit on failed requests without a valid device token.

A device token cannot be guessed, so this is not what keeps the bridge safe. It keeps one
address from flooding the log, and above all from using up the pairing lock (10 failures for
everyone) on its own. A valid token always passes, so a revoked device that keeps polling
cannot lock out the family's other phones behind the same address (hotspot, carrier NAT).
"""

import logging
from collections import deque
from datetime import timedelta

from sauna_bridge.clock import Clock

log = logging.getLogger("sauna_bridge.auth")

_MAX_ADDRESSES = 10_000


class TooManyFailures(Exception):
    pass


class FailureLimiter:
    def __init__(self, clock: Clock, *, limit: int, window: timedelta, what: str) -> None:
        self._clock, self._limit, self._window, self._what = clock, limit, window, what
        self._failures: dict[str, deque] = {}

    def _recent(self, address: str) -> deque:
        times = self._failures.get(address)
        if times is None:
            return deque()
        cutoff = self._clock.now() - self._window
        while times and times[0] <= cutoff:
            times.popleft()
        if not times:
            del self._failures[address]
        return times

    def check(self, address: str) -> None:
        """Raise TooManyFailures if this address failed too often within the window."""
        if len(self._recent(address)) >= self._limit:
            raise TooManyFailures(address)

    def record(self, address: str) -> None:
        if address not in self._failures and len(self._failures) >= _MAX_ADDRESSES:
            for other in list(self._failures):
                self._recent(other)
            if len(self._failures) >= _MAX_ADDRESSES:
                self._failures.pop(next(iter(self._failures)))
        times = self._failures.setdefault(address, deque())
        times.append(self._clock.now())
        if len(times) == self._limit:
            log.warning("%s: %d failures from %s, blocking it for %s",
                        self._what, self._limit, address, self._window)
