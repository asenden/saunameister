import json

import pytest

from sauna_bridge.klafs.models import Light, Mode, SaunaState, SaunaStatus


def load(fixtures_dir, **override):
    d = json.loads((fixtures_dir / "getdata_off.json").read_text())
    d.update(override)
    return d


def test_parses_off_fixture(fixtures_dir):
    s = SaunaStatus.from_klafs(load(fixtures_dir))
    assert s.mode is Mode.SAUNA and s.state is SaunaState.OFF and s.connected
    assert s.current_temperature == 46 and s.target_temperature == 80
    assert s.targets == {Mode.SAUNA: 80, Mode.SANARIUM: 60, Mode.INFRARED: 45}
    assert s.current_humidity is None and s.scheduled_start is None and s.remaining_minutes is None
    assert s.light == Light(False, 10) and s.sunset == Light(False, 3)


@pytest.mark.parametrize(
    "op,ready,powered,expected",
    [
        (2, False, True, SaunaState.HEATING),
        (3, False, True, SaunaState.READY),
        (0, True, True, SaunaState.READY),
        (1, False, False, SaunaState.SCHEDULED),
        (0, False, True, SaunaState.HEATING),
    ],
)
def test_state_mapping(fixtures_dir, op, ready, powered, expected):
    s = SaunaStatus.from_klafs(load(fixtures_dir, opStatus=op, isReadyForUse=ready, isPoweredOn=powered))
    assert s.state is expected


def test_offline_when_not_connected(fixtures_dir):
    assert SaunaStatus.from_klafs(load(fixtures_dir, isConnected=False, opStatus=2)).state is SaunaState.OFFLINE


def test_sentinel_temperature_is_none(fixtures_dir):
    assert SaunaStatus.from_klafs(load(fixtures_dir, currentTemperature=141)).current_temperature is None


def test_sanarium_humidity_and_target(fixtures_dir):
    s = SaunaStatus.from_klafs(
        load(fixtures_dir, selectedMode=2, saunaSelected=False, sanariumSelected=True, currentHumidity=38)
    )
    assert s.mode is Mode.SANARIUM and s.target_temperature == 60 and s.current_humidity == 38


def test_schedule_and_remaining(fixtures_dir):
    s = SaunaStatus.from_klafs(
        load(
            fixtures_dir,
            timeSelected=True,
            selectedHour=18,
            selectedMinute=30,
            showRemainingBathingTime=True,
            remainingBathingHours=2,
            remainingBathingMinutes=15,
        )
    )
    assert s.scheduled_start == (18, 30) and s.remaining_minutes == 135


@pytest.mark.parametrize(("code", "expired"), [(0, False), (1, True), (2, False), (None, False)])
def test_cabin_check_expired_from_status_code(fixtures_dir, code, expired):
    # Klafs web app: statusCode 1 = "Standby-Zeit abgelaufen – Bitte Kontrolle vor Ort vornehmen"
    status = SaunaStatus.from_klafs(load(fixtures_dir, statusCode=code))
    assert status.cabin_check_expired is expired
