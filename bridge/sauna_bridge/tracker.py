from __future__ import annotations

from dataclasses import dataclass, field
from datetime import datetime, timedelta
from enum import StrEnum

from sauna_bridge.clock import Clock
from sauna_bridge.klafs.models import SaunaState, SaunaStatus
from sauna_bridge.store import Store

NOT_RISING_WINDOW = timedelta(minutes=15)
NOT_RISING_MIN_RISE = 1
NOT_RISING_MAX_GAP = timedelta(seconds=60)  # 2 active poll intervals
# Offline with no session running: alert only after this long, so short WLAN drops stay quiet.
SAUNA_OFFLINE_AFTER = timedelta(minutes=15)


class EventKind(StrEnum):
    SESSION_STARTED = "session_started"
    BECAME_READY = "became_ready"
    SESSION_ENDED = "session_ended"
    NOT_RISING = "not_rising"
    MODULE_OFFLINE = "module_offline"
    SAUNA_OFFLINE = "sauna_offline"


@dataclass(frozen=True)
class Event:
    kind: EventKind
    session_id: int | None  # None: not tied to a session (SAUNA_OFFLINE)
    at: datetime
    detail: dict = field(default_factory=dict)


def _minutes(start: datetime, end: datetime) -> int:
    return round((end - start).total_seconds() / 60)


class SessionTracker:
    def __init__(self, store: Store, clock: Clock) -> None:
        self.store = store
        self._clock = clock
        self._offline_reported: set[int] = set()
        self._not_rising_reported: set[int] = set()
        # outage with no session running: since when, and whether it was reported
        self._idle_offline_since: datetime | None = None
        self._idle_offline_reported = False

    def ingest(self, status: SaunaStatus, started_by: int | None = None) -> list[Event]:
        now = self._clock.now()
        events: list[Event] = []
        session = self.store.open_session_row()

        if session is None and status.is_active:
            sid = self.store.open_session(now, status.mode, status.target_temperature, started_by)
            session = self.store.open_session_row()
            assert session is not None and session.id == sid
            events.append(
                Event(
                    EventKind.SESSION_STARTED,
                    sid,
                    now,
                    {"mode": status.mode.api_name, "target": status.target_temperature},
                )
            )

        self.store.add_measurement(now, status, session.id if session else None)
        if session is None:
            events.extend(self._idle_offline(status, now))
            return events
        # a running session reports its own outage (MODULE_OFFLINE)
        self._idle_offline_since, self._idle_offline_reported = None, False

        if status.current_temperature is not None:
            self.store.bump_session_max(session.id, status.current_temperature)

        if status.state is SaunaState.OFFLINE:
            if session.id not in self._offline_reported:
                self._offline_reported.add(session.id)
                events.append(Event(EventKind.MODULE_OFFLINE, session.id, now))
            return events

        if status.connected and not status.is_active:
            self.store.close_session(session.id, now)
            events.append(
                Event(
                    EventKind.SESSION_ENDED,
                    session.id,
                    now,
                    {"duration_minutes": _minutes(session.started_at, now)},
                )
            )
            return events

        if status.state is SaunaState.READY and session.ready_at is None:
            self.store.set_session_ready(session.id, now)
            events.append(
                Event(
                    EventKind.BECAME_READY,
                    session.id,
                    now,
                    {
                        "heatup_minutes": _minutes(session.started_at, now),
                        "target": status.target_temperature,
                    },
                )
            )

        if (
            status.state is SaunaState.HEATING
            and session.id not in self._not_rising_reported
            and self._is_flat(session.id, session.started_at, now)
        ):
            self._not_rising_reported.add(session.id)
            events.append(Event(EventKind.NOT_RISING, session.id, now))
        return events

    def _idle_offline(self, status: SaunaStatus, now: datetime) -> list[Event]:
        if status.state is not SaunaState.OFFLINE:
            self._idle_offline_since, self._idle_offline_reported = None, False
            return []
        if self._idle_offline_since is None:
            self._idle_offline_since = now
        if self._idle_offline_reported or now - self._idle_offline_since < SAUNA_OFFLINE_AFTER:
            return []
        self._idle_offline_reported = True
        minutes = _minutes(self._idle_offline_since, now)
        return [Event(EventKind.SAUNA_OFFLINE, None, now, {"minutes": minutes})]

    def _is_flat(self, session_id: int, started_at: datetime, now: datetime) -> bool:
        since = now - NOT_RISING_WINDOW
        if started_at >= since:
            return False
        valid = [
            p
            for p in self.store.session_points(session_id)
            if p.at >= since and p.temperature is not None
        ]
        if len(valid) < 2 or valid[0].at - since > NOT_RISING_MAX_GAP:
            return False
        temps = [p.temperature for p in valid]
        return max(temps) - min(temps) < NOT_RISING_MIN_RISE
