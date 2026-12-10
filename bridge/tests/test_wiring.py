"""Wiring of the real components (build_container) and the read-only `probe` CLI.

Klafs and APNs are both faked with respx; nothing leaves the process.
"""

import asyncio
import dataclasses
import json
import logging
import sqlite3

import pytest

from sauna_bridge.__main__ import build_container, configure_logging, main
from sauna_bridge.notify.dispatcher import Dispatcher
from sauna_bridge.supervisor import StartSupervisor
from tests.apns_fixtures import (  # noqa: F401
    apns_key_file,
    apns_settings,
    clock,
    ec_private_key,
    mock_apns,
    paired,
    sent,
    tok,
)
from tests.klafs_mock import SAUNA_ID

PTS, ACT, APNS = tok("PTS"), tok("ACT"), tok("APNS")


def klafs_data(fixtures_dir, temperature: int, *, heating: bool = False) -> dict:
    data = json.loads((fixtures_dir / "getdata_off.json").read_text())
    data["currentTemperature"] = temperature
    if heating:
        data["isPoweredOn"] = True
        data["opStatus"] = 2
    return data


@pytest.fixture
async def c(apns_settings, clock, mock_klafs, mock_apns):  # noqa: F811
    container = build_container(
        dataclasses.replace(apns_settings, klafs_sauna_id=SAUNA_ID), clock
    )
    yield container
    await container.aclose()


def test_components_are_wired(c):
    assert isinstance(c.notifier, Dispatcher)
    assert isinstance(c.supervisor, StartSupervisor)
    # exactly one StartGuard: the passkey service must share the API's guard
    # (private attribute: PasskeyService does not expose its guard)
    assert c.passkeys._guard is c.guard


async def test_wiring_end_to_end(c, mock_klafs, fixtures_dir, sent):  # noqa: F811
    paired(c.store, activity_token=ACT, push_to_start_token=PTS)
    mock_klafs.login_ok()
    mock_klafs.getdata_sequence(
        [klafs_data(fixtures_dir, 24), klafs_data(fixtures_dir, 30, heating=True)]
    )

    await c.poller.poll_once()
    await c.poller.poll_once()

    start = sent.to(PTS)[0]
    assert start.push_type == "liveactivity"
    assert start.payload["aps"]["event"] == "start"
    assert start.payload["aps"]["content-state"]["current_temperature"] == 30


async def test_bridge_status_reaches_dispatcher(c, mock_klafs, sent):  # noqa: F811
    paired(c.store, apns_token=APNS)
    mock_klafs.login_fails("<html>Benutzername oder Passwort falsch</html>")

    await c.poller.poll_once()

    alert = sent.only(APNS)
    assert alert.push_type == "alert"
    assert alert.payload["aps"]["alert"]["title"] == "Klafs-Anmeldung fehlgeschlagen"


async def test_supervisor_alert_reaches_dispatcher(c, mock_klafs, fixtures_dir, sent):  # noqa: F811
    device_id = paired(c.store, apns_token=APNS)
    mock_klafs.login_ok()
    mock_klafs.getdata_sequence([klafs_data(fixtures_dir, 20)] * 2)
    mock_klafs.command_ok("StartCabin")

    async def no_wait(_: float) -> None:
        await asyncio.sleep(0)

    c.supervisor._sleep = no_wait  # skip the 3 + 3 minutes of real waiting
    c.supervisor.started(None, device_id)
    await c.supervisor.wait_idle()

    assert mock_klafs.call_order() == ["GetData", "StartCabin", "GetData"]
    [alert] = sent.alerts()  # besides the widget background push
    assert alert.token == APNS
    assert alert.payload["aps"]["alert"]["title"] == "Start nicht angekommen"


async def test_aclose_releases_client_apns_and_store(c):
    await c.aclose()

    with pytest.raises(sqlite3.ProgrammingError):
        c.store.list_devices()
    with pytest.raises(RuntimeError, match="closed"):
        await c.client.get_status()
    result = await c.apns.send(APNS, {"aps": {}}, push_type="alert", priority=10)
    assert result.reason == "network_error"


def test_configure_logging_silences_httpx():
    httpx_logger = logging.getLogger("httpx")
    before = httpx_logger.level
    try:
        configure_logging()
        # httpx logs full request URLs at INFO, and APNs URLs contain device tokens
        assert httpx_logger.getEffectiveLevel() == logging.WARNING
    finally:
        httpx_logger.setLevel(before)


# --- probe ----------------------------------------------------------------------------


@pytest.fixture
def probe_env(monkeypatch, tmp_path):
    for name in (
        "KLAFS_SAUNA_ID", "KLAFS_BASE_URL", "APNS_KEY_PATH", "APNS_KEY_ID", "APNS_ENV",
        "POLL_OFF_SECONDS", "POLL_ACTIVE_SECONDS", "TIMEZONE",
    ):
        monkeypatch.delenv(name, raising=False)
    monkeypatch.setenv("KLAFS_USERNAME", "test-user")
    monkeypatch.setenv("KLAFS_PASSWORD", "test-password")
    monkeypatch.setenv("KLAFS_PIN", "2468")
    monkeypatch.setenv("DB_PATH", str(tmp_path / "probe.db"))


def _posted_paths(mock_klafs) -> list[str]:
    return [
        call.request.url.path
        for call in mock_klafs.router.calls
        if call.request.method != "GET"
    ]


def test_probe_reads_status_and_programs_only(probe_env, mock_klafs, fixtures_dir, capsys):
    mock_klafs.login_ok()
    mock_klafs.page("/SaunaApp/ChangeSettings", fixtures_dir / "change_settings.html")
    mock_klafs.getdata(fixtures_dir / "getdata_off.json")
    mock_klafs.page("/SaunaApp", fixtures_dir / "saunaapp.html")

    assert main(["probe"]) == 0

    out = capsys.readouterr().out
    assert "Modus: Sauna" in out
    assert "Zustand: aus (off)" in out
    assert "Ist/Soll: 46 °C / 80 °C" in out
    assert "21 Programme (8/8/5)" in out
    assert mock_klafs.login_posts == 1
    # read-only: the login form is the only non-GET request
    assert _posted_paths(mock_klafs) == ["/Account/Login"]


def test_probe_stops_after_failed_login(probe_env, mock_klafs, capsys):
    mock_klafs.login_fails("<html>Benutzername oder Passwort falsch</html>")

    assert main(["probe"]) == 1

    err = capsys.readouterr().err
    assert "Klafs-Anmeldung fehlgeschlagen" in err
    assert "kein weiterer" in err.lower()
    assert mock_klafs.login_posts == 1
    assert _posted_paths(mock_klafs) == ["/Account/Login"]
    assert mock_klafs.requests == []  # no GetData, no page, no command


# --- test-push ------------------------------------------------------------------------


def test_test_push_reports_each_device(probe_env, monkeypatch, apns_key_file, mock_apns, capsys):  # noqa: F811
    from sauna_bridge.store import Store
    from tests.apns_fixtures import paired

    monkeypatch.setenv("APNS_KEY_PATH", str(apns_key_file))
    monkeypatch.setenv("APNS_KEY_ID", "TESTKEY123")
    import os
    store = Store(os.environ["DB_PATH"])
    paired(store, apns_token="ab" * 32)
    paired(store)
    store.close()

    assert main(["test-push"]) == 0

    out = capsys.readouterr().out
    assert "zugestellt" in out and "kein Push-Token" in out
    assert len(mock_apns.calls) == 1


def test_test_push_without_key_says_so(probe_env, capsys):
    assert main(["test-push"]) == 1
    assert "APNS_KEY_ID" in capsys.readouterr().err
