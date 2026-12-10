"""Turns sauna status, tracker events and bridge status into APNs pushes.

Live Activity (push-to-start, update, end), widget refresh (background push) and alerts.
"""

from __future__ import annotations

import asyncio
import logging
from collections.abc import Awaitable, Coroutine, Iterable
from dataclasses import dataclass
from datetime import datetime, timedelta
from enum import StrEnum
from typing import Any

from sauna_bridge.clock import Clock
from sauna_bridge.config import Settings
from sauna_bridge.klafs.models import SaunaState, SaunaStatus
from sauna_bridge.notify.apns import ApnsClient, ApnsResult, PushType
from sauna_bridge.poller import BridgeStatus
from sauna_bridge.store import DEFAULT_PREFS, DeviceRow, SessionRow, Store
from sauna_bridge.tracker import Event, EventKind

log = logging.getLogger("sauna_bridge.notify")

ATTRIBUTES_TYPE = "SaunaActivityAttributes"
ATTRIBUTES = {"name": "Sauna"}
RECENT_MAX = 30
UPDATE_MIN_DELTA = 1
UPDATE_MAX_AGE = timedelta(seconds=60)
STALE_AFTER = timedelta(seconds=180)
DISMISS_AFTER = timedelta(seconds=300)
WIDGET_MIN_INTERVAL = timedelta(minutes=5)
BAD_TOKEN_REASONS = frozenset({"BadDeviceToken", "Unregistered", "ExpiredToken"})
# results after which a token is useless and has been cleared from the store
_DEAD_TOKEN_REASONS = BAD_TOKEN_REASONS | {"invalid_token"}
_LOGIN_FAILED_STATES = frozenset({"klafs_login_failed", "klafs_account_locked"})


class AlertKind(StrEnum):
    READY = "ready"
    START_FAILED = "start_failed"
    NOT_RISING = "not_rising"
    MODULE_OFFLINE = "module_offline"
    KLAFS_LOGIN_FAILED = "klafs_login_failed"
    SESSION_STARTED = "session_started"
    SESSION_ENDED = "session_ended"
    SAUNA_OFFLINE = "sauna_offline"


ALERT_TEXTS: dict[AlertKind, tuple[str, str]] = {
    AlertKind.READY: (
        "Sauna ist bereit 🔥",
        "{target} °C erreicht · nach {minutes} min aufgeheizt",
    ),
    AlertKind.START_FAILED: (
        "Start nicht angekommen",
        "Die Sauna heizt nicht. Bitte am Bedienteil die Kabinenkontrolle prüfen.",
    ),
    AlertKind.NOT_RISING: (
        "Temperatur steigt nicht",
        "Seit 15 min kein Anstieg – bitte Sauna prüfen.",
    ),
    AlertKind.MODULE_OFFLINE: (
        "WLAN-Modul offline",
        "Die Sauna läuft, sendet aber keine Werte mehr.",
    ),
    AlertKind.KLAFS_LOGIN_FAILED: (
        "Klafs-Anmeldung fehlgeschlagen",
        "Bitte Zugangsdaten des Dienstes prüfen.",
    ),
    AlertKind.SESSION_STARTED: ("Saunagang gestartet", "{mode} · Ziel {target} °C"),
    AlertKind.SESSION_ENDED: ("Saunagang beendet", "Nach {minutes} min ausgeschaltet."),
    AlertKind.SAUNA_OFFLINE: (
        "Sauna offline",
        "Seit {minutes} min keine Verbindung zur Sauna – bitte WLAN-Modul prüfen.",
    ),
}

MODE_LABELS = {"sauna": "Sauna", "sanarium": "Sanarium", "infrared": "Infrarot"}


@dataclass
class _Sent:
    """What was last delivered to one activity token / to the widgets."""

    state: SaunaState
    temperature: int | None
    at: datetime


TEST_ALERT = ("Test vom Saunameister", "Mitteilungen kommen an. 👍")


def _unix(dt: datetime | None) -> int | None:
    return int(dt.timestamp()) if dt is not None else None


def _thin(values: list[int], limit: int = RECENT_MAX) -> list[int]:
    n = len(values)
    if n <= limit:
        return values
    return [values[round(i * (n - 1) / (limit - 1))] for i in range(limit)]


def _temp_changed(a: int | None, b: int | None) -> bool:
    if a is None or b is None:
        return a is not b
    return abs(a - b) >= UPDATE_MIN_DELTA


class Dispatcher:
    def __init__(self, store: Store, apns: ApnsClient, settings: Settings, clock: Clock) -> None:
        self._store = store
        self._apns = apns
        self._settings = settings
        self._clock = clock
        self._last: tuple[SaunaStatus, datetime | None] | None = None
        self._activity_sent: dict[str, _Sent] = {}
        self._widget_sent: _Sent | None = None
        # activity token -> "end" payload, kept until APNs accepts it or the token is dead
        self._pending_end: dict[str, dict[str, Any]] = {}
        self._login_failed = False

    # --- public API --------------------------------------------------------------------

    async def on_status(
        self, status: SaunaStatus, events: list[Event], forecast: datetime | None
    ) -> None:
        self._last = (status, forecast)
        now = self._clock.now()
        kinds = {e.kind: e for e in events}
        devices = self._devices()

        session = self._store.open_session_row()
        ended = kinds.get(EventKind.SESSION_ENDED)
        if session is None and ended is not None and ended.session_id is not None:
            session = self._store.session(ended.session_id)
        content = self._content_state(status, forecast, session)

        sends: list[Coroutine[Any, Any, None]] = []

        started = kinds.get(EventKind.SESSION_STARTED)
        if started is not None:
            target = started.detail.get("target", status.target_temperature)
            payload = {
                "aps": {
                    "timestamp": _unix(now),
                    "event": "start",
                    "content-state": content,
                    "stale-date": _unix(now + STALE_AFTER),
                    "attributes-type": ATTRIBUTES_TYPE,
                    "attributes": ATTRIBUTES,
                    "alert": {"title": "Sauna heizt auf", "body": f"Ziel {target} °C"},
                }
            }
            for d in devices:
                if d.push_to_start_token:
                    sends.append(self._send(d.push_to_start_token, payload, "liveactivity", 10))

        if ended is not None:
            payload = {
                "aps": {
                    "timestamp": _unix(now),
                    "event": "end",
                    "content-state": content,
                    "dismissal-date": _unix(now + DISMISS_AFTER),
                }
            }
            for d in devices:
                if d.activity_token:
                    self._pending_end[d.activity_token] = payload
        elif session is not None or status.is_active:
            for d in devices:
                if d.activity_token and d.activity_token not in self._pending_end:
                    priority = self._update_priority(d.activity_token, status, now)
                    if priority is not None:
                        sends.append(self._send_update(d.activity_token, status, content, priority))

        # (re)send every end that has not been accepted yet
        for token, end_payload in list(self._pending_end.items()):
            sends.append(self._send_end(token, end_payload))

        if self._widget_due(status, now):
            self._widget_sent = _Sent(status.state, status.current_temperature, now)
            payload = {"aps": {"content-available": 1}}
            for d in devices:
                if d.apns_token:
                    sends.append(self._send(d.apns_token, payload, "background", 5))

        if (ready := kinds.get(EventKind.BECAME_READY)) is not None:
            sends.append(
                self._alert(
                    AlertKind.READY,
                    devices,
                    target=ready.detail.get("target", status.target_temperature),
                    minutes=ready.detail.get("heatup_minutes"),
                )
            )
        if EventKind.NOT_RISING in kinds:
            sends.append(self._alert(AlertKind.NOT_RISING, devices))
        if EventKind.MODULE_OFFLINE in kinds:
            sends.append(self._alert(AlertKind.MODULE_OFFLINE, devices))
        if started is not None:
            mode = started.detail.get("mode", status.mode.api_name)
            sends.append(
                self._alert(
                    AlertKind.SESSION_STARTED,
                    devices,
                    mode=MODE_LABELS.get(mode, mode),
                    target=started.detail.get("target", status.target_temperature),
                )
            )
        if ended is not None:
            sends.append(
                self._alert(
                    AlertKind.SESSION_ENDED, devices, minutes=ended.detail.get("duration_minutes")
                )
            )
        if (offline := kinds.get(EventKind.SAUNA_OFFLINE)) is not None:
            sends.append(
                self._alert(AlertKind.SAUNA_OFFLINE, devices, minutes=offline.detail.get("minutes"))
            )

        await self._gather(sends)

    async def on_bridge_status(self, bs: BridgeStatus) -> None:
        if bs in _LOGIN_FAILED_STATES:
            if not self._login_failed:
                self._login_failed = True
                await self.alert(AlertKind.KLAFS_LOGIN_FAILED)
        elif bs == "ok":
            self._login_failed = False

    async def alert(self, kind: str, **fmt: Any) -> None:
        await self._alert(kind, self._devices(), **fmt)

    async def send_test(self) -> list[tuple[DeviceRow, ApnsResult | None]]:
        """A test alert to every active device, one result per device (None: no push token).

        Leaves the store alone: it runs from the CLI beside the server, which clears dead
        tokens itself on its next push.
        """
        title, body = TEST_ALERT
        payload = {"aps": {"alert": {"title": title, "body": body}, "sound": "default"}}
        results: list[tuple[DeviceRow, ApnsResult | None]] = []
        for d in self._devices():
            result = None
            if d.apns_token:
                result = await self._apns.send(d.apns_token, payload, push_type="alert", priority=10)
            results.append((d, result))
        return results

    async def refresh_device_push(self, device_id: int) -> None:
        if self._last is None:
            return
        session = self._store.open_session_row()
        if session is None:
            return
        device = next((d for d in self._devices() if d.id == device_id), None)
        if (
            device is None
            or not device.activity_token
            or device.activity_token in self._pending_end
        ):
            return
        status, forecast = self._last
        content = self._content_state(status, forecast, session)
        await self._send_update(device.activity_token, status, content, 10)

    # --- helpers -----------------------------------------------------------------------

    def _devices(self) -> list[DeviceRow]:
        return [d for d in self._store.list_devices() if not d.revoked]

    def _content_state(
        self, status: SaunaStatus, forecast: datetime | None, session: SessionRow | None
    ) -> dict[str, Any]:
        recent: list[int] = []
        if session is not None:
            recent = _thin(
                [
                    p.temperature
                    for p in self._store.session_points(session.id)
                    if p.temperature is not None
                ]
            )
        return {
            "mode": status.mode.api_name,
            "state": status.state.value,
            "current_temperature": status.current_temperature,
            "target_temperature": status.target_temperature,
            "humidity": status.current_humidity,
            "remaining_minutes": status.remaining_minutes,
            "forecast_ready_at": _unix(forecast),
            "ready_since": _unix(session.ready_at) if session is not None else None,
            "recent": recent,
        }

    def _update_priority(self, token: str, status: SaunaStatus, now: datetime) -> int | None:
        last = self._activity_sent.get(token)
        if last is None or last.state is not status.state:
            return 10
        if _temp_changed(status.current_temperature, last.temperature):
            return 5
        if now - last.at >= UPDATE_MAX_AGE:
            return 5
        return None

    def _widget_due(self, status: SaunaStatus, now: datetime) -> bool:
        last = self._widget_sent
        if last is None or last.state is not status.state:
            return True
        return now - last.at >= WIDGET_MIN_INTERVAL and _temp_changed(
            status.current_temperature, last.temperature
        )

    async def _send_update(
        self, token: str, status: SaunaStatus, content: dict[str, Any], priority: int
    ) -> None:
        now = self._clock.now()
        payload = {
            "aps": {
                "timestamp": _unix(now),
                "event": "update",
                "content-state": content,
                "stale-date": _unix(now + STALE_AFTER),
            }
        }
        result = await self._deliver(token, payload, "liveactivity", priority)
        if result is not None and result.status == 200:
            self._activity_sent[token] = _Sent(status.state, status.current_temperature, now)

    async def _send_end(self, token: str, payload: dict[str, Any]) -> None:
        result = await self._deliver(token, payload, "liveactivity", 10)
        if result is None:
            return  # unexpected error: keep it pending, retry on the next poll
        if result.status == 200:
            # clear_token only matches this exact token, so a token the app registered
            # meanwhile (new activity) survives
            self._store.clear_token(token)
        elif not self._is_dead(result):
            return  # network error, 429, 5xx, ...: keep it pending
        self._pending_end.pop(token, None)
        self._activity_sent.pop(token, None)

    async def _alert(self, kind: str, devices: list[DeviceRow], **fmt: Any) -> None:
        try:
            k = AlertKind(kind)
            title, body = ALERT_TEXTS[k]
            body = body.format(**fmt)
        except (ValueError, KeyError, IndexError):
            log.exception("cannot build alert %r with %r", kind, fmt)
            return
        payload = {"aps": {"alert": {"title": title, "body": body}, "sound": "default"}}
        await self._gather(
            self._send(d.apns_token, payload, "alert", 10)
            for d in devices
            if d.apns_token and d.prefs.get(k.value, DEFAULT_PREFS[k.value])
        )

    async def _send(self, token: str, payload: dict, push_type: PushType, priority: int) -> None:
        await self._deliver(token, payload, push_type, priority)

    async def _deliver(
        self, token: str, payload: dict, push_type: PushType, priority: int
    ) -> ApnsResult | None:
        """Send one push; clears dead tokens. Never raises."""
        try:
            result = await self._apns.send(token, payload, push_type=push_type, priority=priority)
            if self._is_dead(result):
                log.info("APNs token %r… is no longer valid, clearing it", token[:8])
                self._activity_sent.pop(token, None)
                self._store.clear_token(token)
            return result
        except Exception:
            log.exception("APNs %s push failed", push_type)
            return None

    @staticmethod
    def _is_dead(result: ApnsResult) -> bool:
        return result.status == 410 or result.reason in _DEAD_TOKEN_REASONS

    @staticmethod
    async def _gather(coros: Iterable[Awaitable[None]]) -> None:
        results = await asyncio.gather(*coros, return_exceptions=True)
        for r in results:
            if isinstance(r, BaseException):
                log.error("push task failed", exc_info=r)
