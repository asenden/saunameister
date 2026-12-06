import pytest

from sauna_bridge.clock import FakeClock, SystemClock
from sauna_bridge.config import ConfigError, load_settings

BASE = {"KLAFS_USERNAME": "u", "KLAFS_PASSWORD": "p", "KLAFS_PIN": "1234"}


def test_load_settings_reads_env():
    s = load_settings({"KLAFS_USERNAME": "u", "KLAFS_PASSWORD": "p", "KLAFS_PIN": "1234"})
    assert s.klafs_username == "u" and s.poll_off_seconds == 150 and s.public_domain == "sauna.jb23.myds.me"


def test_missing_required_lists_all_keys():
    with pytest.raises(ConfigError) as e:
        load_settings({})
    assert "KLAFS_USERNAME" in str(e.value) and "KLAFS_PASSWORD" in str(e.value) and "KLAFS_PIN" in str(e.value)


def test_repr_masks_secrets():
    s = load_settings({"KLAFS_USERNAME": "u", "KLAFS_PASSWORD": "geheim", "KLAFS_PIN": "1234"})
    assert "geheim" not in repr(s) and "1234" not in repr(s)


def test_int_env_parsed():
    s = load_settings({"KLAFS_USERNAME": "u", "KLAFS_PASSWORD": "p", "KLAFS_PIN": "1", "POLL_ACTIVE_SECONDS": "20"})
    assert s.poll_active_seconds == 20


def test_invalid_int_raises_config_error():
    with pytest.raises(ConfigError, match="POLL_OFF_SECONDS"):
        load_settings({**BASE, "POLL_OFF_SECONDS": "abc"})


def test_invalid_apns_env_raises_config_error():
    with pytest.raises(ConfigError, match="APNS_ENV"):
        load_settings({**BASE, "APNS_ENV": "staging"})


def test_apns_env_and_optionals():
    s = load_settings({**BASE, "APNS_ENV": "production", "KLAFS_SAUNA_ID": "abc"})
    assert s.apns_env == "production" and s.klafs_sauna_id == "abc" and s.apns_key_path is None


def test_empty_string_counts_as_unset():
    s = load_settings({**BASE, "KLAFS_SAUNA_ID": "", "DB_PATH": ""})
    assert s.klafs_sauna_id is None and s.db_path == "/data/bridge.db"


def test_fake_clock_advances_and_is_utc(fake_clock):
    start = fake_clock.now()
    fake_clock.advance(90)
    assert (fake_clock.now() - start).total_seconds() == 90
    assert fake_clock.now().utcoffset().total_seconds() == 0


def test_fake_clock_rejects_naive_start():
    from datetime import datetime

    with pytest.raises(ValueError):
        FakeClock(datetime(2026, 1, 1))


def test_system_clock_is_tz_aware():
    assert SystemClock().now().utcoffset().total_seconds() == 0
