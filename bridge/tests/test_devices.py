import logging
import sqlite3
from datetime import UTC, datetime

import pytest

from sauna_bridge.auth.devices import (
    DeviceAuth,
    PairingError,
    PairingLocked,
    Unauthorized,
    hash_secret,
    new_token,
)
from sauna_bridge.clock import FakeClock, SystemClock
from sauna_bridge.config import load_settings
from sauna_bridge.store import Store


@pytest.fixture
def clock():
    return FakeClock(datetime(2026, 12, 6, 16, 0, 0, tzinfo=UTC))


@pytest.fixture
def store(tmp_path):
    s = Store(str(tmp_path / "dev.db"))
    yield s
    s.close()


@pytest.fixture
def auth(store, settings, clock):
    return DeviceAuth(store, settings, clock)


def test_pair_and_authenticate(auth):
    pc = auth.create_pairing_code()
    dev_id, token = auth.pair(pc.code.lower().replace("-", ""), "iPad", "Mia")
    assert auth.authenticate(f"Bearer {token}").id == dev_id


def test_code_format_and_normalisation(auth):
    pc = auth.create_pairing_code()
    assert len(pc.code) == 9 and pc.code[4] == "-"
    dev_id, _ = auth.pair(f" {pc.code[:4].lower()} {pc.code[5:].lower()} ", "iPad", "Mia")
    assert dev_id > 0


def test_code_single_use(auth):
    pc = auth.create_pairing_code()
    auth.pair(pc.code, "a", "p")
    with pytest.raises(PairingError):
        auth.pair(pc.code, "b", "p")


def test_expired_code(auth, clock):
    pc = auth.create_pairing_code()
    clock.advance(601)
    with pytest.raises(PairingError):
        auth.pair(pc.code, "a", "p")


def test_bruteforce_lock(auth):
    for _ in range(10):
        with pytest.raises(PairingError):
            auth.pair("AAAA-AAAA", "x", "y")
    pc = auth.create_pairing_code()
    with pytest.raises(PairingLocked):
        auth.pair(pc.code, "a", "p")


def test_lock_does_not_consume_code_and_expires(auth, clock):
    for _ in range(10):
        with pytest.raises(PairingError):
            auth.pair("AAAA-AAAA", "x", "y")
    pc = auth.create_pairing_code()
    with pytest.raises(PairingLocked):
        auth.pair(pc.code, "a", "p")
    clock.advance(16 * 60)
    pc2 = auth.create_pairing_code()
    assert auth.pair(pc2.code, "a", "p")[0] > 0


def test_nine_failures_do_not_lock(auth):
    for _ in range(9):
        with pytest.raises(PairingError):
            auth.pair("AAAA-AAAA", "x", "y")
    pc = auth.create_pairing_code()
    assert auth.pair(pc.code, "a", "p")[0] > 0


@pytest.mark.parametrize(
    "header", [None, "", "Bearer", "Bearer ", "Bearer falsch", "Basic abc", "bearer abc", "Bearer  abc"]
)
def test_rejects_bad_headers(auth, header):
    with pytest.raises(Unauthorized):
        auth.authenticate(header)


def test_revoked_token_rejected(auth, store):
    pc = auth.create_pairing_code()
    dev_id, token = auth.pair(pc.code, "a", "p")
    store.revoke_device(dev_id)
    with pytest.raises(Unauthorized):
        auth.authenticate(f"Bearer {token}")


def test_authenticate_updates_last_seen(auth, clock):
    pc = auth.create_pairing_code()
    _, token = auth.pair(pc.code, "a", "p")
    clock.advance(30)
    auth.authenticate(f"Bearer {token}")
    assert auth.authenticate(f"Bearer {token}").last_seen == clock.now()


def test_only_hashes_are_stored(auth, store):
    pc = auth.create_pairing_code()
    _, token = auth.pair(pc.code, "a", "p")
    assert hash_secret(token) != token and len(hash_secret(token)) == 64
    assert store.device_by_token_hash(hash_secret(token)) is not None
    assert new_token() != new_token()


def test_qr_payload(auth):
    pc = auth.create_pairing_code()
    assert pc.qr_payload.startswith("saunabridge://pair?host=sauna.jb23.myds.me&code=")
    assert pc.qr_payload.endswith(pc.code)


def test_cli_pair(monkeypatch, capsys, tmp_path):
    from sauna_bridge.__main__ import main

    monkeypatch.setenv("KLAFS_USERNAME", "u")
    monkeypatch.setenv("KLAFS_PASSWORD", "p")
    monkeypatch.setenv("KLAFS_PIN", "1234")
    monkeypatch.setenv("DB_PATH", str(tmp_path / "cli.db"))
    assert main(["pair"]) == 0
    out = capsys.readouterr().out
    assert "Code: " in out and "Gültig bis" in out
    code = out.split("Code: ")[1].split()[0]
    store = Store(str(tmp_path / "cli.db"))
    auth = DeviceAuth(store, load_settings(), SystemClock())
    assert auth.pair(code, "x", "y")[0] > 0
    store.close()


def test_touch_device_failure_does_not_block_authentication(auth, store, monkeypatch, caplog):
    pc = auth.create_pairing_code()
    dev_id, token = auth.pair(pc.code, "iPhone", "Mia")

    def disk_full(*_):
        raise sqlite3.OperationalError("database or disk is full")

    monkeypatch.setattr(store, "touch_device", disk_full)
    with caplog.at_level(logging.WARNING, logger="sauna_bridge.auth"):
        assert auth.authenticate(f"Bearer {token}").id == dev_id
    assert any("disk is full" in r.getMessage() for r in caplog.records)
