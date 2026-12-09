import asyncio
import dataclasses
import json
import sqlite3
from datetime import timedelta

import httpx
import pytest

from sauna_bridge.__main__ import TRUSTED_PROXIES
from sauna_bridge.api.app import create_app
from sauna_bridge.api.container import Container
from sauna_bridge.auth.devices import DeviceAuth
from sauna_bridge.auth.passkeys import PasskeyService
from sauna_bridge.auth.start_guard import StartGuard
from sauna_bridge.klafs.client import KlafsAuthError, KlafsCommandRejected, KlafsUnavailable
from sauna_bridge.klafs.models import Light, Mode, Program
from sauna_bridge.poller import Poller
from sauna_bridge.store import Store
from sauna_bridge.tracker import SessionTracker
from tests.status_factory import st
from tests.webauthn_helpers import (
    UVSoftWebauthnDevice,
    to_create_options,
    to_get_options,
    to_json_credential,
)

ORIGIN = "https://sauna.jb23.myds.me"

PROGRAMS = [
    Program("fav-1", "Abendrunde", Mode.SAUNA, 85, 0, 0, False),
    Program("fav-2", "Sanft", Mode.SANARIUM, 55, 6, 0, True),
]


class FakeKlafsClient:
    """Records calls; commands change the simulated status like the real sauna would."""

    def __init__(self):
        self.status = st("off", 20)
        self.programs = list(PROGRAMS)
        self.calls: list[tuple] = []
        self._fail: dict[str, Exception] = {}

    def set_mode_now(self, mode: str) -> None:
        m = Mode.from_api(mode)
        self.status = dataclasses.replace(
            self.status, mode=m, target_temperature=self.status.targets[m]
        )

    def fail_next(self, name: str, exc: Exception) -> None:
        self._fail[name] = exc

    def _record(self, name: str, *args) -> None:
        self.calls.append((name, *args))
        if name in self._fail:
            raise self._fail.pop(name)

    async def get_status(self):
        self._record("get_status")
        return self.status

    async def get_programs(self):
        self._record("get_programs")
        return list(self.programs)

    async def start(self, scheduled):
        self._record("start", scheduled)
        state = "scheduled" if scheduled else "heating"
        self.status = dataclasses.replace(
            self.status, state=st(state, 20).state, powered_on=scheduled is None,
            scheduled_start=scheduled,
        )

    async def stop(self):
        self._record("stop")
        self.status = dataclasses.replace(
            self.status, state=st("off", 20).state, powered_on=False, scheduled_start=None
        )

    async def set_mode(self, mode):
        self._record("set_mode", mode)
        self.set_mode_now(mode.api_name)

    async def set_temperature(self, t):
        self._record("set_temperature", t)
        targets = {**self.status.targets, self.status.mode: t}
        self.status = dataclasses.replace(self.status, targets=targets, target_temperature=t)

    async def set_humidity_level(self, level):
        self._record("set_humidity_level", level)
        self.status = dataclasses.replace(self.status, hum_level=level)

    async def set_ir_level(self, level):
        self._record("set_ir_level", level)
        self.status = dataclasses.replace(self.status, ir_level=level)

    async def set_bathing_time(self, enabled, hours, minutes):
        self._record("set_bathing_time", enabled, hours, minutes)
        self.status = dataclasses.replace(
            self.status, bathing_time_set=enabled, bathing_hours=hours, bathing_minutes=minutes
        )

    async def switch_light(self, which, on):
        self._record("switch_light", which, on)
        field = "light" if which == "main" else "sunset"
        current = getattr(self.status, field)
        self.status = dataclasses.replace(self.status, **{field: Light(on, current.brightness)})

    async def set_light_brightness(self, which, on, brightness):
        self._record("set_light_brightness", which, on, brightness)
        field = "light" if which == "main" else "sunset"
        current = getattr(self.status, field)
        self.status = dataclasses.replace(self.status, **{field: Light(current.on, brightness)})

    async def select_program(self, p):
        self._record("select_program", p.id)

    async def add_program(self, name, s):
        self._record("add_program", name, s.mode)

    async def rename_program(self, program_id, name):
        self._record("rename_program", program_id, name)

    async def delete_program(self, program_id):
        self._record("delete_program", program_id)


class FakeSupervisor:
    def __init__(self):
        self.started_calls: list[tuple] = []
        self.stopped_calls = 0

    def started(self, scheduled, device_id):
        self.started_calls.append((scheduled, device_id))

    def stopped(self):
        self.stopped_calls += 1


class FakeNotifier:
    def __init__(self):
        self.refreshed: list[int] = []

    async def refresh_device_push(self, device_id):
        self.refreshed.append(device_id)


@pytest.fixture
def fake_client():
    return FakeKlafsClient()


@pytest.fixture
def supervisor():
    return FakeSupervisor()


@pytest.fixture
def notifier():
    return FakeNotifier()


@pytest.fixture
def container(settings, fake_clock, fake_client, supervisor, notifier):
    store = Store(settings.db_path)
    tracker = SessionTracker(store, fake_clock)

    async def noop(*_):
        pass

    poller = Poller(fake_client, tracker, store, settings, fake_clock, noop, noop)
    guard = StartGuard(store, settings, fake_clock)
    c = Container(
        settings=settings,
        clock=fake_clock,
        store=store,
        client=fake_client,
        tracker=tracker,
        poller=poller,
        devices=DeviceAuth(store, settings, fake_clock),
        guard=guard,
        passkeys=PasskeyService(store, guard, settings),
        supervisor=supervisor,
        notifier=notifier,
    )
    yield c
    store.close()


@pytest.fixture
async def api(container):
    app = create_app(container, run_background=False)
    transport = httpx.ASGITransport(app=app)
    async with httpx.AsyncClient(transport=transport, base_url="http://test") as client:
        yield client


def pair_device(container, name="iPhone", person="Albrecht"):
    code = container.devices.create_pairing_code().code
    return container.devices.pair(code, name, person)


@pytest.fixture
def me(container):
    return pair_device(container)


@pytest.fixture
def auth_headers(me):
    return {"Authorization": f"Bearer {me[1]}"}


@pytest.fixture
async def polled(container):
    await container.poller.poll_once()


@pytest.fixture
def lock_start(container, fake_clock):
    for _ in range(5):
        container.store.add_pin_failure(fake_clock.now())


async def challenge(api, headers):
    return (await api.post("/api/v1/start/challenge", headers=headers)).json()


async def start_with_pin(api, headers, pin="2468", **extra):
    ch = await challenge(api, headers)
    body = {"challenge_id": ch["challenge_id"], "method": "pin", "pin": pin, **extra}
    return await api.post("/api/v1/start", json=body, headers=headers)


# --- public endpoints ----------------------------------------------------------------


async def test_healthz(api):
    r = await api.get("/healthz")
    assert r.status_code == 200 and r.json() == {"ok": True}


async def test_aasa_public(api):
    r = await api.get("/.well-known/apple-app-site-association")
    assert r.json()["webcredentials"]["apps"] == ["QTL44NY26P.de.jb23.sauna"]
    assert r.headers["content-type"] == "application/json"


# --- auth -------------------------------------------------------------------------------


async def test_status_requires_token(api):
    r = await api.get("/api/v1/status")
    assert r.status_code == 401 and r.json()["error"] == "unauthorized"


async def test_wrong_token_rejected(api, me):
    r = await api.get("/api/v1/status", headers={"Authorization": "Bearer nope"})
    assert r.status_code == 401 and r.json()["error"] == "unauthorized"


@pytest.mark.parametrize(
    "method,path",
    [
        ("post", "/api/v1/control/stop"),
        ("post", "/api/v1/start/challenge"),
        ("post", "/api/v1/start"),
        ("post", "/api/v1/passkeys/challenge"),
        ("post", "/api/v1/passkeys/options"),
        ("post", "/api/v1/passkeys"),
        ("get", "/api/v1/programs"),
        ("get", "/api/v1/sessions"),
        ("post", "/api/v1/pairing-codes"),
        ("get", "/api/v1/devices"),
        ("put", "/api/v1/devices/me/push"),
    ],
)
async def test_device_endpoints_require_token(api, fake_client, method, path):
    r = await api.request(method.upper(), path, json={})
    assert r.status_code == 401 and r.json()["error"] == "unauthorized"
    assert fake_client.calls == []


# --- status -----------------------------------------------------------------------------


async def test_status_ok(api, auth_headers, polled):
    r = await api.get("/api/v1/status", headers=auth_headers)
    assert r.json()["state"] == "off" and r.json()["targets"]["infrared"] == 45


async def test_no_data_yet(api, auth_headers):
    r = await api.get("/api/v1/status", headers=auth_headers)
    assert r.status_code == 503
    assert r.json()["error"] == "no_data_yet" and r.json()["bridge_status"] == "ok"


async def test_status_dto_shape(api, auth_headers, polled):
    dto = (await api.get("/api/v1/status", headers=auth_headers)).json()
    assert dto == {
        "mode": "sauna",
        "state": "off",
        "connected": True,
        "current_temperature": 20,
        "current_humidity": None,
        "target_temperature": 80,
        "targets": {"sauna": 80, "sanarium": 60, "infrared": 45},
        "hum_level": 0,
        "ir_level": 0,
        "scheduled_start": None,
        "bathing_time": {"set": False, "hours": 2, "minutes": 15},
        "remaining_minutes": None,
        "light": {"on": False, "brightness": 10},
        "sunset": {"on": False, "brightness": 3},
        "session": None,
        "forecast_ready_at": None,
        "updated_at": "2026-12-06T17:00:00+01:00",
        "bridge_status": "ok",
        "cabin_check_required": False,
    }


async def test_status_with_session_and_forecast_in_berlin_time(
    api, auth_headers, container, fake_client, fake_clock
):
    fake_client.status = st("heating", 40)
    await container.poller.poll_once()
    fake_clock.advance(6 * 60)
    fake_client.status = st("heating", 50)
    await container.poller.poll_once()
    dto = (await api.get("/api/v1/status", headers=auth_headers)).json()
    assert dto["state"] == "heating"
    assert dto["session"] == {"id": 1, "started_at": "2026-12-06T17:00:00+01:00", "ready_at": None}
    assert dto["updated_at"] == "2026-12-06T17:06:00+01:00"
    assert dto["forecast_ready_at"].endswith("+01:00")


async def test_scheduled_start_shown_as_hh_mm(api, auth_headers, container, fake_client):
    fake_client.status = st("scheduled", 20, scheduled_start=(6, 5))
    await container.poller.poll_once()
    assert (await api.get("/api/v1/status", headers=auth_headers)).json()["scheduled_start"] == (
        "06:05"
    )


async def test_status_keeps_last_data_when_klafs_unreachable(
    api, auth_headers, container, fake_client, polled
):
    fake_client.fail_next("get_status", KlafsUnavailable("down"))
    await container.poller.poll_once()
    dto = (await api.get("/api/v1/status", headers=auth_headers)).json()
    assert dto["state"] == "off" and dto["bridge_status"] == "klafs_unreachable"


# --- control ----------------------------------------------------------------------------


@pytest.mark.parametrize(
    "mode,temp,ok",
    [
        ("sauna", 100, True),
        ("sauna", 101, False),
        ("sanarium", 39, False),
        ("infrared", 65, True),
        ("infrared", 66, False),
    ],
)
async def test_temperature_range_follows_current_mode(
    api, auth_headers, fake_client, mode, temp, ok
):
    fake_client.set_mode_now(mode)
    r = await api.post(
        "/api/v1/control/temperature", json={"temperature": temp}, headers=auth_headers
    )
    assert (r.status_code == 200) is ok and (ok or r.json()["error"] == "invalid_value")
    assert any(c[0] == "set_temperature" for c in fake_client.calls) is ok


async def test_temperature_error_text_is_german(api, auth_headers, fake_client):
    fake_client.set_mode_now("sanarium")
    r = await api.post("/api/v1/control/temperature", json={"temperature": 80}, headers=auth_headers)
    assert r.status_code == 422 and r.json()["detail"] == "Temperatur für Sanarium: 40–75 °C"


async def test_mode_change_then_range_of_new_mode(api, auth_headers, fake_client, polled):
    r = await api.post("/api/v1/control/mode", json={"mode": "sanarium"}, headers=auth_headers)
    assert r.status_code == 200 and r.json()["mode"] == "sanarium"
    assert ("set_mode", Mode.SANARIUM) in fake_client.calls
    r = await api.post("/api/v1/control/temperature", json={"temperature": 80}, headers=auth_headers)
    assert r.status_code == 422


async def test_unknown_mode_rejected(api, auth_headers, fake_client):
    r = await api.post("/api/v1/control/mode", json={"mode": "dampf"}, headers=auth_headers)
    assert r.status_code == 422 and r.json()["error"] == "invalid_value"
    assert fake_client.calls == []


async def test_control_command_refreshes_status(api, auth_headers, fake_client, polled):
    r = await api.post("/api/v1/control/temperature", json={"temperature": 90}, headers=auth_headers)
    assert r.json()["target_temperature"] == 90 and r.json()["targets"]["sauna"] == 90
    assert fake_client.calls[-2:] == [("set_temperature", 90), ("get_status",)]


@pytest.mark.parametrize(
    "path,body,call",
    [
        ("humidity", {"level": 7}, ("set_humidity_level", 7)),
        ("ir-level", {"level": 3}, ("set_ir_level", 3)),
        (
            "bathing-time",
            {"set": True, "hours": 1, "minutes": 30},
            ("set_bathing_time", True, 1, 30),
        ),
    ],
)
async def test_control_commands(api, auth_headers, fake_client, container, me, path, body, call):
    r = await api.post(f"/api/v1/control/{path}", json=body, headers=auth_headers)
    assert r.status_code == 200 and call in fake_client.calls
    assert container.store.last_event().device_id == me[0]


async def test_light_toggle_sends_only_the_switch(api, auth_headers, fake_client):
    was = fake_client.status.sunset
    body = {"light": "sunset", "on": not was.on, "brightness": was.brightness}
    r = await api.post("/api/v1/control/light", json=body, headers=auth_headers)
    assert r.status_code == 200
    assert ("switch_light", "sunset", not was.on) in fake_client.calls
    assert not [c for c in fake_client.calls if c[0] == "set_light_brightness"]
    assert r.json()["sunset"] == {"on": not was.on, "brightness": was.brightness}


async def test_light_brightness_sends_only_the_brightness(api, auth_headers, fake_client):
    was = fake_client.status.light
    new = 7 if was.brightness != 7 else 6
    body = {"light": "main", "on": was.on, "brightness": new}
    r = await api.post("/api/v1/control/light", json=body, headers=auth_headers)
    assert r.status_code == 200
    assert ("set_light_brightness", "main", was.on, new) in fake_client.calls
    assert not [c for c in fake_client.calls if c[0] == "switch_light"]
    assert r.json()["light"] == {"on": was.on, "brightness": new}


async def test_control_results_visible_in_dto(api, auth_headers):
    await api.post("/api/v1/control/humidity", json={"level": 7}, headers=auth_headers)
    await api.post(
        "/api/v1/control/bathing-time",
        json={"set": True, "hours": 1, "minutes": 30},
        headers=auth_headers,
    )
    r = await api.post(
        "/api/v1/control/light",
        json={"light": "main", "on": True, "brightness": 4},
        headers=auth_headers,
    )
    dto = r.json()
    assert dto["hum_level"] == 7 and dto["light"] == {"on": True, "brightness": 4}
    assert dto["bathing_time"] == {"set": True, "hours": 1, "minutes": 30}


@pytest.mark.parametrize(
    "path,body",
    [
        ("humidity", {"level": 0}),
        ("humidity", {"level": 11}),
        ("ir-level", {"level": 0}),
        ("ir-level", {"level": 11}),
        ("bathing-time", {"set": True, "hours": 13, "minutes": 0}),
        ("bathing-time", {"set": True, "hours": 1, "minutes": 60}),
        ("bathing-time", {"set": True, "hours": -1, "minutes": 0}),
        ("light", {"light": "main", "on": True, "brightness": 0}),
        ("light", {"light": "main", "on": True, "brightness": 11}),
        ("light", {"light": "color", "on": True, "brightness": 5}),
        ("temperature", {"temperature": "heiß"}),
        ("humidity", {}),
    ],
)
async def test_out_of_range_values_rejected(api, auth_headers, fake_client, path, body):
    r = await api.post(f"/api/v1/control/{path}", json=body, headers=auth_headers)
    assert r.status_code == 422 and r.json()["error"] == "invalid_value"
    assert isinstance(r.json()["detail"], str) and r.json()["detail"]
    assert not any(c[0].startswith("set_") for c in fake_client.calls)


@pytest.mark.parametrize(
    "exc,status,code",
    [
        (KlafsUnavailable(), 503, "klafs_unreachable"),
        (KlafsCommandRejected("x"), 502, "klafs_rejected"),
        (KlafsAuthError("bad_credentials"), 503, "klafs_login_failed"),
        (KlafsAuthError("account_locked"), 503, "klafs_account_locked"),
    ],
)
async def test_klafs_errors_map_to_json(api, auth_headers, fake_client, exc, status, code):
    fake_client.fail_next("set_ir_level", exc)
    r = await api.post("/api/v1/control/ir-level", json={"level": 3}, headers=auth_headers)
    assert r.status_code == status and r.json()["error"] == code


async def test_klafs_rejection_carries_message(api, auth_headers, fake_client):
    fake_client.fail_next("set_ir_level", KlafsCommandRejected("Kabine nicht bereit"))
    r = await api.post("/api/v1/control/ir-level", json={"level": 3}, headers=auth_headers)
    assert r.json()["message"] == "Kabine nicht bereit"


# --- stop -------------------------------------------------------------------------------


async def test_stop_works_while_start_locked(api, auth_headers, fake_client, lock_start, supervisor):
    r = await api.post("/api/v1/control/stop", headers=auth_headers)
    assert r.status_code == 200 and ("stop",) in fake_client.calls and supervisor.stopped_calls == 1


async def test_stop_works_when_last_seen_cannot_be_written(
    api, auth_headers, fake_client, container, monkeypatch
):
    def io_error(*_):
        raise sqlite3.OperationalError("disk I/O error")

    monkeypatch.setattr(container.store, "touch_device", io_error)
    r = await api.post("/api/v1/control/stop", headers=auth_headers)
    assert r.status_code == 200 and ("stop",) in fake_client.calls


async def test_stop_tells_supervisor_before_klafs(api, auth_headers, fake_client, supervisor):
    seen = []
    orig = fake_client.stop

    async def stop():
        seen.append(supervisor.stopped_calls)
        await orig()

    fake_client.stop = stop
    await api.post("/api/v1/control/stop", headers=auth_headers)
    assert seen == [1]


async def test_stop_reports_klafs_failure(api, auth_headers, fake_client, supervisor):
    fake_client.fail_next("stop", KlafsUnavailable("down"))
    r = await api.post("/api/v1/control/stop", headers=auth_headers)
    assert r.status_code == 503 and r.json()["error"] == "klafs_unreachable"
    assert supervisor.stopped_calls == 1


@pytest.fixture
def pokes(container, monkeypatch):
    calls = []
    monkeypatch.setattr(container.poller, "poke", lambda: calls.append(True))
    return calls


@pytest.mark.parametrize(
    "path,body",
    [
        ("/api/v1/control/stop", None),
        ("/api/v1/control/temperature", {"temperature": 85}),
        ("/api/v1/control/light", {"light": "main", "on": True, "brightness": 5}),
    ],
)
async def test_successful_command_pokes_poll_loop(api, auth_headers, polled, pokes, path, body):
    r = await api.post(path, headers=auth_headers, json=body)
    assert r.status_code == 200 and pokes == [True]


async def test_failed_command_does_not_poke(api, auth_headers, fake_client, pokes):
    fake_client.fail_next("stop", KlafsUnavailable("down"))
    r = await api.post("/api/v1/control/stop", headers=auth_headers)
    assert r.status_code == 503 and pokes == []


async def test_no_poke_when_status_read_after_command_fails(
    api, auth_headers, fake_client, polled, pokes
):
    # the loop keeps its backoff: no extra early poll (and so no extra login) after a failure
    fake_client.fail_next("get_status", KlafsUnavailable("down"))
    r = await api.post("/api/v1/control/stop", headers=auth_headers)
    assert r.status_code == 200 and ("stop",) in fake_client.calls and pokes == []


async def test_stop_works_with_open_challenge(api, auth_headers, fake_client):
    await challenge(api, auth_headers)
    r = await api.post("/api/v1/control/stop", headers=auth_headers)
    assert r.status_code == 200 and r.json()["state"] == "off"


async def test_events_logged_with_device(api, auth_headers, container):
    await api.post("/api/v1/control/stop", headers=auth_headers)
    assert container.store.last_event().action == "stop"
    assert container.store.last_event().device_id is not None


# --- start ------------------------------------------------------------------------------


async def test_start_challenge_without_passkeys(api, auth_headers):
    ch = await challenge(api, auth_headers)
    assert ch["challenge_id"] and ch["passkey_options"] is None
    assert ch["expires_at"] == "2026-12-06T17:01:00+01:00"


async def test_start_with_pin(api, auth_headers, fake_client, supervisor, me, container):
    r = await start_with_pin(api, auth_headers)
    assert r.status_code == 200 and fake_client.calls[-2:] == [("start", None), ("get_status",)]
    assert supervisor.started_calls == [(None, me[0])]
    assert r.json()["state"] == "heating" and r.json()["session"]["id"] == 1
    assert container.store.open_session_row().started_by == me[0]
    ev = container.store.last_event()
    assert ev.action == "start" and ev.device_id == me[0]


async def test_wrong_pin_never_reaches_klafs(api, auth_headers, fake_client, supervisor):
    r = await start_with_pin(api, auth_headers, pin="0000")
    assert r.status_code == 403 and r.json()["error"] == "wrong_pin"
    assert r.json()["remaining_attempts"] == 4
    assert not any(c[0] == "start" for c in fake_client.calls) and not supervisor.started_calls


async def test_start_locked(api, auth_headers, fake_client, lock_start):
    r = await start_with_pin(api, auth_headers)
    assert r.status_code == 423 and r.json()["error"] == "start_locked"
    assert r.json()["until"] == "2026-12-06T17:15:00+01:00"
    assert not any(c[0] == "start" for c in fake_client.calls)


async def test_start_needs_valid_challenge(api, auth_headers, fake_client):
    r = await api.post(
        "/api/v1/start",
        json={"challenge_id": "bogus", "method": "pin", "pin": "2468"},
        headers=auth_headers,
    )
    assert r.status_code == 409 and r.json()["error"] == "invalid_challenge"
    assert not any(c[0] == "start" for c in fake_client.calls)


async def test_challenge_of_other_device_rejected(api, auth_headers, container, fake_client):
    other = pair_device(container, "iPad", "Mia")
    ch = await challenge(api, {"Authorization": f"Bearer {other[1]}"})
    r = await api.post(
        "/api/v1/start",
        json={"challenge_id": ch["challenge_id"], "method": "pin", "pin": "2468"},
        headers=auth_headers,
    )
    assert r.status_code == 409 and not any(c[0] == "start" for c in fake_client.calls)


async def test_scheduled_start(api, auth_headers, fake_client, supervisor):
    r = await start_with_pin(api, auth_headers, at="18:30")
    assert ("start", (18, 30)) in fake_client.calls
    assert supervisor.started_calls[0][0] == (18, 30)
    assert r.json()["state"] == "scheduled" and r.json()["scheduled_start"] == "18:30"


@pytest.mark.parametrize("at", ["24:00", "18:60", "6:30", "abc", "18.30"])
async def test_bad_start_time_rejected_without_burning_challenge(api, auth_headers, fake_client, at):
    ch = await challenge(api, auth_headers)
    body = {"challenge_id": ch["challenge_id"], "method": "pin", "pin": "2468"}
    r = await api.post("/api/v1/start", json={**body, "at": at}, headers=auth_headers)
    assert r.status_code == 422 and r.json()["error"] == "invalid_value"
    r = await api.post("/api/v1/start", json=body, headers=auth_headers)
    assert r.status_code == 200


async def test_start_klafs_failure_does_not_start_supervisor(
    api, auth_headers, fake_client, supervisor
):
    fake_client.fail_next("start", KlafsCommandRejected("PIN falsch"))
    r = await start_with_pin(api, auth_headers)
    assert r.status_code == 502 and r.json()["message"] == "PIN falsch"
    assert supervisor.started_calls == []


async def test_unknown_start_method_rejected(api, auth_headers, fake_client):
    ch = await challenge(api, auth_headers)
    r = await api.post(
        "/api/v1/start",
        json={"challenge_id": ch["challenge_id"], "method": "face"},
        headers=auth_headers,
    )
    assert r.status_code == 422 and not any(c[0] == "start" for c in fake_client.calls)


# --- passkeys ---------------------------------------------------------------------------


async def register_passkey(api, headers, device):
    ch = (await api.post("/api/v1/passkeys/challenge", headers=headers)).json()
    r = await api.post(
        "/api/v1/passkeys/options",
        json={"challenge_id": ch["challenge_id"], "pin": "2468", "user_name": "Albrecht"},
        headers=headers,
    )
    opts = r.json()
    cred = device.create(to_create_options(opts), ORIGIN)
    return await api.post(
        "/api/v1/passkeys",
        json={"challenge_id": opts["challenge_id"], "credential": to_json_credential(cred)},
        headers=headers,
    )


async def test_passkey_challenge(api, auth_headers):
    ch = (await api.post("/api/v1/passkeys/challenge", headers=auth_headers)).json()
    assert set(ch) == {"challenge_id", "expires_at"}
    assert ch["expires_at"] == "2026-12-06T17:01:00+01:00"


async def test_passkey_options_need_correct_pin(api, auth_headers):
    ch = (await api.post("/api/v1/passkeys/challenge", headers=auth_headers)).json()
    r = await api.post(
        "/api/v1/passkeys/options",
        json={"challenge_id": ch["challenge_id"], "pin": "0000", "user_name": "Albrecht"},
        headers=auth_headers,
    )
    assert r.status_code == 403 and r.json()["error"] == "wrong_pin"


async def test_register_passkey_then_start_with_it(
    api, auth_headers, fake_client, supervisor, container, me
):
    device = UVSoftWebauthnDevice()
    r = await register_passkey(api, auth_headers, device)
    assert r.status_code == 200 and r.json()["passkey_id"] == 1

    ch = await challenge(api, auth_headers)
    opts = json.loads(ch["passkey_options"])
    assertion = device.get(to_get_options(opts), ORIGIN)
    r = await api.post(
        "/api/v1/start",
        json={
            "challenge_id": ch["challenge_id"],
            "method": "passkey",
            "credential": to_json_credential(assertion),
        },
        headers=auth_headers,
    )
    assert r.status_code == 200 and ("start", None) in fake_client.calls
    assert supervisor.started_calls == [(None, me[0])]


async def test_passkey_options_offered_to_other_devices(api, auth_headers, container):
    await register_passkey(api, auth_headers, UVSoftWebauthnDevice())
    other = pair_device(container, "iPad", "Mia")
    ch = await challenge(api, {"Authorization": f"Bearer {other[1]}"})
    assert ch["passkey_options"] is not None


async def test_invalid_passkey_never_reaches_klafs(api, auth_headers, fake_client):
    device = UVSoftWebauthnDevice()
    await register_passkey(api, auth_headers, device)
    ch = await challenge(api, auth_headers)
    bad = device.get(to_get_options(json.loads(ch["passkey_options"])), "https://evil.example")
    r = await api.post(
        "/api/v1/start",
        json={
            "challenge_id": ch["challenge_id"],
            "method": "passkey",
            "credential": to_json_credential(bad),
        },
        headers=auth_headers,
    )
    assert r.status_code == 403 and r.json()["error"] == "passkey_invalid"
    assert not any(c[0] == "start" for c in fake_client.calls)


async def test_pin_still_works_when_passkeys_exist(api, auth_headers, fake_client):
    await register_passkey(api, auth_headers, UVSoftWebauthnDevice())
    r = await start_with_pin(api, auth_headers)
    assert r.status_code == 200 and ("start", None) in fake_client.calls


# --- programs ---------------------------------------------------------------------------


async def test_list_programs(api, auth_headers):
    r = await api.get("/api/v1/programs", headers=auth_headers)
    assert r.json() == [
        {"id": "fav-1", "name": "Abendrunde", "mode": "sauna", "temperature": 85,
         "hum_level": 0, "ir_level": 0, "is_default": False},
        {"id": "fav-2", "name": "Sanft", "mode": "sanarium", "temperature": 55,
         "hum_level": 6, "ir_level": 0, "is_default": True},
    ]


async def test_add_program_from_current_settings(api, auth_headers, fake_client, container):
    fake_client.set_mode_now("infrared")
    r = await api.post("/api/v1/programs", json={"name": "Wärme"}, headers=auth_headers)
    assert r.status_code == 200 and len(r.json()) == 2
    assert ("add_program", "Wärme", Mode.INFRARED) in fake_client.calls
    assert container.store.last_event().action == "program_add"


async def test_add_program_needs_name(api, auth_headers, fake_client):
    r = await api.post("/api/v1/programs", json={"name": "  "}, headers=auth_headers)
    assert r.status_code == 422 and not any(c[0] == "add_program" for c in fake_client.calls)


async def test_select_program(api, auth_headers, fake_client, container):
    r = await api.post("/api/v1/programs/fav-2/select", headers=auth_headers)
    assert r.status_code == 200 and "mode" in r.json()
    assert ("select_program", "fav-2") in fake_client.calls
    assert container.store.last_event().action == "program_select"


async def test_select_unknown_program(api, auth_headers, fake_client):
    r = await api.post("/api/v1/programs/nope/select", headers=auth_headers)
    assert r.status_code == 404 and r.json()["error"] == "not_found"
    assert not any(c[0] == "select_program" for c in fake_client.calls)


async def test_rename_and_delete_program(api, auth_headers, fake_client, container):
    r = await api.patch("/api/v1/programs/fav-1", json={"name": "Spät"}, headers=auth_headers)
    assert r.status_code == 200 and isinstance(r.json(), list)
    assert ("rename_program", "fav-1", "Spät") in fake_client.calls
    assert container.store.last_event().action == "program_rename"
    r = await api.delete("/api/v1/programs/fav-1", headers=auth_headers)
    assert r.status_code == 200 and ("delete_program", "fav-1") in fake_client.calls
    assert container.store.last_event().action == "program_delete"


# --- sessions ---------------------------------------------------------------------------


@pytest.fixture
def finished_session(container, fake_clock):
    s = container.store
    t0 = fake_clock.now()
    sid = s.open_session(t0, Mode.SAUNA, 80, started_by=None)
    s.add_measurement(t0, st("heating", 40), sid)
    s.add_measurement(t0 + timedelta(minutes=50), st("ready", 78), sid)
    s.bump_session_max(sid, 78)
    s.set_session_ready(sid, t0 + timedelta(minutes=50))
    s.close_session(sid, t0 + timedelta(hours=2))
    return sid


async def test_sessions_list(api, auth_headers, finished_session):
    r = await api.get("/api/v1/sessions", headers=auth_headers)
    assert r.json() == [
        {
            "id": finished_session,
            "started_at": "2026-12-06T17:00:00+01:00",
            "ended_at": "2026-12-06T19:00:00+01:00",
            "mode": "sauna",
            "target": 80,
            "ready_at": "2026-12-06T17:50:00+01:00",
            "heatup_minutes": 50,
            "max_temperature": 78,
        }
    ]


async def test_sessions_limit(api, auth_headers, container, fake_clock):
    for i in range(3):
        container.store.open_session(fake_clock.now() + timedelta(hours=i), Mode.SAUNA, 80, None)
    r = await api.get("/api/v1/sessions?limit=2", headers=auth_headers)
    assert [s["id"] for s in r.json()] == [3, 2]
    r = await api.get("/api/v1/sessions?limit=0", headers=auth_headers)
    assert r.status_code == 422 and r.json()["error"] == "invalid_value"


async def test_session_detail_with_points(api, auth_headers, finished_session):
    r = await api.get(f"/api/v1/sessions/{finished_session}", headers=auth_headers)
    body = r.json()
    assert body["id"] == finished_session and body["heatup_minutes"] == 50
    assert body["points"] == [
        {"at": "2026-12-06T17:00:00+01:00", "temperature": 40, "target": 80, "humidity": None},
        {"at": "2026-12-06T17:50:00+01:00", "temperature": 78, "target": 80, "humidity": None},
    ]


async def test_session_not_found(api, auth_headers):
    r = await api.get("/api/v1/sessions/99", headers=auth_headers)
    assert r.status_code == 404 and r.json()["error"] == "not_found"


# --- pairing & devices ------------------------------------------------------------------


async def test_pair_flow_and_revoke(api, auth_headers, container):
    code = (await api.post("/api/v1/pairing-codes", headers=auth_headers)).json()["code"]
    new = (
        await api.post(
            "/api/v1/pair", json={"code": code, "device_name": "iPad", "person": "Mia"}
        )
    ).json()
    devs = (await api.get("/api/v1/devices", headers=auth_headers)).json()
    assert len(devs) == 2
    r = await api.delete(f"/api/v1/devices/{new['device_id']}", headers=auth_headers)
    assert r.status_code == 204
    r = await api.get("/api/v1/status", headers={"Authorization": f"Bearer {new['token']}"})
    assert r.status_code == 401
    ev = container.store.last_event()
    assert ev.action == "device_revoke" and ev.detail == str(new["device_id"])


async def test_pairing_code_shape(api, auth_headers):
    pc = (await api.post("/api/v1/pairing-codes", headers=auth_headers)).json()
    assert pc["expires_at"] == "2026-12-06T17:10:00+01:00"
    assert pc["qr_payload"] == f"saunabridge://pair?host=sauna.jb23.myds.me&code={pc['code']}"


async def test_pair_with_bad_code(api, me):
    r = await api.post("/api/v1/pair", json={"code": "XXXX-XXXX", "device_name": "a", "person": "b"})
    assert r.status_code == 400 and r.json()["error"] == "pairing_failed"


async def test_pairing_locked(api, container, fake_clock):
    for _ in range(10):
        container.store.add_pair_failure(fake_clock.now())
    r = await api.post("/api/v1/pair", json={"code": "XXXX-XXXX", "device_name": "a", "person": "b"})
    assert r.status_code == 429 and r.json()["error"] == "pairing_locked"


async def test_devices_list(api, auth_headers, container, me, fake_clock):
    pair_device(container, "iPad", "Mia")
    devs = (await api.get("/api/v1/devices", headers=auth_headers)).json()
    assert devs == [
        {"id": me[0], "name": "iPhone", "person": "Albrecht",
         "last_seen": "2026-12-06T17:00:00+01:00", "is_me": True},
        {"id": me[0] + 1, "name": "iPad", "person": "Mia", "last_seen": None, "is_me": False},
    ]


async def test_revoke_unknown_device(api, auth_headers):
    r = await api.delete("/api/v1/devices/99", headers=auth_headers)
    assert r.status_code == 404 and r.json()["error"] == "not_found"


APNS_1, ACT_1, PTS_1 = "a1" * 32, "ac" * 32, "b5" * 32


async def test_push_registration(api, auth_headers, container, me, notifier):
    r = await api.put(
        "/api/v1/devices/me/push",
        json={"apns_token": APNS_1, "activity_token": ACT_1, "prefs": {"ready": False}},
        headers=auth_headers,
    )
    assert r.status_code == 204 and notifier.refreshed == [me[0]]
    dev = container.store.list_devices()[0]
    assert dev.apns_token == APNS_1 and dev.activity_token == ACT_1
    assert dev.push_to_start_token is None
    assert dev.prefs["ready"] is False and dev.prefs["start_failed"] is True


async def test_push_registration_partial_update_keeps_other_fields(
    api, auth_headers, container
):
    await api.put("/api/v1/devices/me/push", json={"apns_token": APNS_1,
                  "prefs": {"ready": False}}, headers=auth_headers)
    await api.put("/api/v1/devices/me/push", json={"push_to_start_token": PTS_1,
                  "prefs": {"not_rising": False}}, headers=auth_headers)
    dev = container.store.list_devices()[0]
    assert dev.apns_token == APNS_1 and dev.push_to_start_token == PTS_1
    assert dev.prefs["ready"] is False and dev.prefs["not_rising"] is False


@pytest.mark.parametrize("field", ["apns_token", "push_to_start_token", "activity_token"])
@pytest.mark.parametrize(
    "value",
    ["../../evil?x=", "ab" * 15, "a" * 201, "zz" * 32, "ab" * 32 + "\n", "ab" * 16 + "/x"],
)
async def test_push_registration_rejects_malformed_token(
    api, auth_headers, container, notifier, field, value
):
    r = await api.put("/api/v1/devices/me/push", json={field: value}, headers=auth_headers)
    assert r.status_code == 422 and r.json()["error"] == "invalid_value"
    assert r.json()["detail"] == f"Ungültiges Push-Token für „{field}“."
    assert getattr(container.store.list_devices()[0], field) is None
    assert notifier.refreshed == []


async def test_push_registration_accepts_token_bounds_and_null(api, auth_headers, container):
    for value in ("aB" * 16, "f" * 200):
        r = await api.put(
            "/api/v1/devices/me/push", json={"apns_token": value}, headers=auth_headers
        )
        assert r.status_code == 204
        assert container.store.list_devices()[0].apns_token == value
    r = await api.put("/api/v1/devices/me/push", json={"apns_token": None}, headers=auth_headers)
    assert r.status_code == 204 and container.store.list_devices()[0].apns_token is None


async def test_push_registration_rejects_unknown_pref(api, auth_headers, notifier):
    r = await api.put(
        "/api/v1/devices/me/push", json={"prefs": {"spam": True}}, headers=auth_headers
    )
    assert r.status_code == 422 and r.json()["error"] == "invalid_value"
    assert notifier.refreshed == []


# --- errors & lifespan ------------------------------------------------------------------


async def test_wrong_pin_text_is_german(api, auth_headers):
    r = await start_with_pin(api, auth_headers, pin="0000")
    assert r.json()["detail"] == "Falsche PIN. Noch 4 Versuche."


async def test_unexpected_error_is_json_500(container, fake_client, auth_headers):
    fake_client.fail_next("set_ir_level", RuntimeError("boom"))
    app = create_app(container, run_background=False)
    transport = httpx.ASGITransport(app=app, raise_app_exceptions=False)
    async with httpx.AsyncClient(transport=transport, base_url="http://test") as client:
        r = await client.post("/api/v1/control/ir-level", json={"level": 3}, headers=auth_headers)
    assert r.status_code == 500 and r.json()["error"] == "internal_error"


async def test_unknown_route_is_json_error(api):
    r = await api.get("/api/v1/nope")
    assert r.status_code == 404 and r.json()["error"] == "not_found"


async def test_lifespan_runs_poller_in_background(container, fake_client):
    app = create_app(container, run_background=True)
    async with app.router.lifespan_context(app):
        for _ in range(100):
            if container.poller.latest is not None:
                break
            await asyncio.sleep(0.01)
        assert container.poller.latest is not None


async def test_no_background_polling_when_disabled(container, fake_client):
    app = create_app(container, run_background=False)
    async with app.router.lifespan_context(app):
        await asyncio.sleep(0.02)
    assert fake_client.calls == []


# --- CLI --------------------------------------------------------------------------------


def test_cli_serve_runs_uvicorn(monkeypatch, tmp_path):
    import uvicorn

    from sauna_bridge.__main__ import main

    monkeypatch.setenv("KLAFS_USERNAME", "u")
    monkeypatch.setenv("KLAFS_PASSWORD", "p")
    monkeypatch.setenv("KLAFS_PIN", "1234")
    monkeypatch.setenv("DB_PATH", str(tmp_path / "serve.db"))
    monkeypatch.delenv("KLAFS_SAUNA_ID", raising=False)
    seen = {"closed": 0}

    async def fake_serve(self, sockets=None):
        seen["config"] = self.config
        transport = httpx.ASGITransport(app=self.config.app)
        async with httpx.AsyncClient(transport=transport, base_url="http://test") as client:
            seen["healthz"] = (await client.get("/healthz")).json()
            seen["status"] = (await client.get("/api/v1/status")).status_code

    original_aclose = Container.aclose

    async def recording_aclose(self):
        seen["closed"] += 1
        await original_aclose(self)

    monkeypatch.setattr(uvicorn.Server, "serve", fake_serve)
    monkeypatch.setattr(Container, "aclose", recording_aclose)
    assert main(["serve"]) == 0
    cfg = seen["config"]
    assert (cfg.host, cfg.port, cfg.proxy_headers, cfg.forwarded_allow_ips) == (
        "0.0.0.0", 8080, True, TRUSTED_PROXIES
    )
    assert seen["healthz"] == {"ok": True}
    assert seen["status"] == 401
    assert seen["closed"] == 1


# --- unauthenticated traffic --------------------------------------------------------------


@pytest.fixture
def from_address(container):
    """Clients for the same app as seen from different client addresses."""
    app = create_app(container, run_background=False)

    def make(address: str) -> httpx.AsyncClient:
        transport = httpx.ASGITransport(app=app, client=(address, 4711))
        return httpx.AsyncClient(transport=transport, base_url="http://test")

    return make


BAD = {"Authorization": "Bearer not-a-real-token"}


async def test_api_description_is_not_public(api):
    assert (await api.get("/openapi.json")).status_code == 404


async def test_bad_tokens_from_one_address_are_cut_off(from_address, auth_headers):
    attacker, other = from_address("203.0.113.7"), from_address("198.51.100.2")
    for _ in range(20):
        assert (await attacker.get("/api/v1/devices", headers=BAD)).status_code == 401
    r = await attacker.get("/api/v1/devices", headers=BAD)
    assert r.status_code == 429 and r.json()["error"] == "too_many_failures"
    # nobody else is affected, and a valid device behind the same address still works
    assert (await other.get("/api/v1/devices", headers=BAD)).status_code == 401
    assert (await attacker.get("/api/v1/devices", headers=auth_headers)).status_code == 200


async def test_cut_off_ends_after_the_window(from_address, fake_clock):
    attacker = from_address("203.0.113.7")
    for _ in range(21):
        await attacker.get("/api/v1/devices", headers=BAD)
    fake_clock.advance(11 * 60)
    assert (await attacker.get("/api/v1/devices", headers=BAD)).status_code == 401


async def test_one_address_cannot_lock_pairing_for_everyone(from_address, container):
    attacker, family = from_address("203.0.113.7"), from_address("198.51.100.2")
    body = {"code": "WRONG-CODE", "device_name": "x", "person": "x"}
    for _ in range(5):
        assert (await attacker.post("/api/v1/pair", json=body)).status_code == 400
    r = await attacker.post("/api/v1/pair", json=body)
    assert r.status_code == 429 and r.json()["error"] == "too_many_failures"
    code = container.devices.create_pairing_code().code
    r = await family.post(
        "/api/v1/pair", json={"code": code, "device_name": "iPad", "person": "Donata"}
    )
    assert r.status_code == 200


async def test_a_client_cannot_pick_its_own_address():
    """DSM's nginx appends the real address to whatever X-Forwarded-For the client sent."""
    from uvicorn.middleware.proxy_headers import ProxyHeadersMiddleware

    seen = []

    async def app(scope, receive, send):
        seen.append(scope["client"][0])
        await send({"type": "http.response.start", "status": 204, "headers": []})
        await send({"type": "http.response.body", "body": b""})

    proxied = ProxyHeadersMiddleware(app, trusted_hosts=TRUSTED_PROXIES)
    transport = httpx.ASGITransport(app=proxied, client=("172.18.0.1", 51000))
    async with httpx.AsyncClient(transport=transport, base_url="http://test") as client:
        await client.get("/", headers={"X-Forwarded-For": "1.2.3.4, 203.0.113.7"})
    assert seen == ["203.0.113.7"]


# --- cabin check (Klafs "Kabinenkontrolle") -------------------------------------------------


async def test_status_says_whether_the_cabin_check_expired(
    api, auth_headers, fake_client, container
):
    fake_client.status = dataclasses.replace(fake_client.status, cabin_check_expired=True)
    await container.poller.poll_once()
    r = await api.get("/api/v1/status", headers=auth_headers)
    assert r.json()["cabin_check_required"] is True


async def test_status_without_expired_cabin_check(api, auth_headers, polled):
    r = await api.get("/api/v1/status", headers=auth_headers)
    assert r.json()["cabin_check_required"] is False


async def test_start_rejected_for_an_expired_cabin_check_says_what_to_do(
    api, auth_headers, fake_client, container, supervisor
):
    fake_client.status = dataclasses.replace(fake_client.status, cabin_check_expired=True)
    await container.poller.poll_once()
    fake_client.fail_next("start", KlafsCommandRejected("Fehler"))
    r = await start_with_pin(api, auth_headers)
    assert r.status_code == 409 and r.json()["error"] == "cabin_check_required"
    assert "Kabinenkontrolle" in r.json()["detail"]
    assert supervisor.started_calls == []
