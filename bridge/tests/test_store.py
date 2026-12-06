import json
import logging
import sqlite3
from datetime import UTC, datetime, timedelta

import pytest

from sauna_bridge.klafs.models import Mode, SaunaStatus
from sauna_bridge.store import DEFAULT_PREFS, UNSET, Store


@pytest.fixture
def store(tmp_path):
    s = Store(str(tmp_path / "t.db"))
    yield s
    s.close()


@pytest.fixture
def t0():
    return datetime(2026, 12, 6, 16, 0, 0, tzinfo=UTC)


@pytest.fixture
def status_heating(fixtures_dir):
    data = json.loads((fixtures_dir / "getdata_off.json").read_text())
    data.update(opStatus=2, isPoweredOn=True, currentTemperature=40)
    return SaunaStatus.from_klafs(data)


def test_session_lifecycle(store, t0, status_heating):
    sid = store.open_session(t0, Mode.SAUNA, 80, started_by=None)
    assert store.open_session_row().id == sid
    store.add_measurement(t0, status_heating, sid)
    store.bump_session_max(sid, 62)
    store.bump_session_max(sid, 50)
    store.set_session_ready(sid, t0 + timedelta(minutes=50))
    store.close_session(sid, t0 + timedelta(hours=2))
    row = store.list_sessions()[0]
    assert row.max_temperature == 62 and row.ready_at and row.ended_at
    assert row.started_at == t0 and row.started_at.tzinfo is not None
    assert store.open_session_row() is None


def test_points_and_completed_heatups(store, t0, status_heating):
    sid = store.open_session(t0, Mode.SAUNA, 80, started_by=None)
    for m in (0, 10, 60):
        store.add_measurement(t0 + timedelta(minutes=m), status_heating, sid)
    store.set_session_ready(sid, t0 + timedelta(minutes=30))
    other = store.open_session(t0 + timedelta(hours=3), Mode.SANARIUM, 60, started_by=None)
    store.set_session_ready(other, t0 + timedelta(hours=4))

    pts = store.session_points(sid)
    assert len(pts) == 3 and pts[0].temperature == 40 and pts[0].target == status_heating.target_temperature
    assert len(store.recent_points(t0 + timedelta(minutes=5))) == 2

    ((row, points),) = store.completed_heatups(Mode.SAUNA)
    assert row.id == sid and [p.at for p in points] == [t0, t0 + timedelta(minutes=10)]
    assert store.completed_heatups(Mode.INFRARED) == []
    assert [s.id for s in store.list_sessions()] == [other, sid]


def test_device_lifecycle_and_prefs(store, t0):
    d = store.create_device("iPhone", "Albrecht", "hash", t0)
    row = store.device_by_token_hash("hash")
    assert row.id == d and row.prefs == DEFAULT_PREFS and row.last_seen is None
    store.touch_device(d, t0)
    store.update_device_push(d, apns_token="A", push_to_start_token="P", prefs={"ready": False})
    row = store.list_devices()[0]
    assert row.last_seen == t0 and row.apns_token == "A" and row.push_to_start_token == "P"
    assert row.prefs["ready"] is False and row.prefs["start_failed"] is True


def test_update_device_push_unset_keeps_and_none_clears(store, t0):
    d = store.create_device("a", "p", "h", t0)
    store.update_device_push(d, apns_token="A", activity_token="L")
    store.update_device_push(d, activity_token=None)
    store.update_device_push(d)
    row = store.list_devices()[0]
    assert row.apns_token == "A" and row.activity_token is None
    assert UNSET is not None


def test_revoked_device_not_found_by_token(store, t0):
    d = store.create_device("iPhone Albrecht", "Albrecht", "hash", t0)
    store.revoke_device(d)
    assert store.device_by_token_hash("hash") is None and store.list_devices() == []


def test_clear_token_removes_everywhere(store, t0):
    d = store.create_device("a", "p", "h", t0)
    store.update_device_push(d, apns_token="X", activity_token="X")
    store.clear_token("X")
    row = store.list_devices()[0]
    assert row.apns_token is None and row.activity_token is None


def test_pairing_code_single_use(store, t0):
    store.add_pairing_code("h", t0 + timedelta(minutes=10))
    assert store.consume_pairing_code("h", t0) is True
    assert store.consume_pairing_code("h", t0) is False


def test_expired_pairing_code(store, t0):
    store.add_pairing_code("h", t0)
    assert store.consume_pairing_code("h", t0 + timedelta(seconds=1)) is False


def test_pair_failures_counted_since(store, t0):
    store.add_pair_failure(t0 - timedelta(hours=2))
    store.add_pair_failure(t0)
    assert store.pair_failures_since(t0 - timedelta(hours=1)) == 1


def test_challenge_single_use_and_bound_to_device(store, t0):
    store.add_challenge("c1", 1, "start", b"n", t0 + timedelta(seconds=60))
    assert store.consume_challenge("c1", 2, "start", t0) is None
    assert store.consume_challenge("c1", 1, "register_pin", t0) is None
    assert store.consume_challenge("c1", 1, "start", t0) == b"n"
    assert store.consume_challenge("c1", 1, "start", t0) is None


def test_challenge_expires(store, t0):
    store.add_challenge("c1", 1, "start", b"n", t0)
    assert store.consume_challenge("c1", 1, "start", t0 + timedelta(seconds=1)) is None


def test_pin_failures(store, t0):
    store.add_pin_failure(t0 - timedelta(hours=1))
    store.add_pin_failure(t0)
    assert store.pin_failures_since(t0 - timedelta(minutes=15)) == 1
    assert store.pin_failures_since(t0 - timedelta(hours=2)) == 2
    store.clear_pin_failures()
    assert store.pin_failures_since(t0 - timedelta(hours=2)) == 0


def test_passkeys(store, t0):
    d = store.create_device("a", "p", "h", t0)
    pid = store.add_passkey(d, b"cid", b"pub", 0)
    row = store.passkey_by_credential_id(b"cid")
    assert row.id == pid and row.public_key == b"pub" and row.sign_count == 0
    store.update_sign_count(pid, 7)
    assert store.passkeys_for_device(d)[0].sign_count == 7
    assert store.passkey_by_credential_id(b"nope") is None


def test_passkey_of_revoked_device_hidden(store, t0):
    d = store.create_device("a", "p", "h", t0)
    store.add_passkey(d, b"cid", b"pub", 0)
    store.revoke_device(d)
    assert store.passkey_by_credential_id(b"cid") is None


def test_credential_id_is_unique_even_across_revoked_devices(store, t0):
    d1 = store.create_device("a", "p", "h1", t0)
    d2 = store.create_device("b", "q", "h2", t0)
    store.add_passkey(d1, b"cid", b"pub", 0)
    store.revoke_device(d1)
    with pytest.raises(sqlite3.IntegrityError):
        store.add_passkey(d2, b"cid", b"other", 0)
    # the failed insert leaves no open transaction behind: later writes still work
    assert store.add_passkey(d2, b"cid2", b"pub2", 0) > 0
    assert [p.credential_id for p in store.passkeys_for_device(d2)] == [b"cid2"]


_OLD_PASSKEYS_SCHEMA = """
CREATE TABLE passkeys (
    id INTEGER PRIMARY KEY AUTOINCREMENT,
    device_id INTEGER NOT NULL,
    credential_id BLOB NOT NULL,
    public_key BLOB NOT NULL,
    sign_count INTEGER NOT NULL
);
CREATE INDEX idx_passkeys_cid ON passkeys(credential_id);
"""


def _old_db(path, rows=()):
    db = sqlite3.connect(path)
    db.executescript(_OLD_PASSKEYS_SCHEMA)
    db.executemany(
        "INSERT INTO passkeys (device_id, credential_id, public_key, sign_count)"
        " VALUES (?, ?, ?, 0)",
        rows,
    )
    db.commit()
    db.close()


def _passkey_indexes(path):
    db = sqlite3.connect(path)
    try:
        rows = db.execute("PRAGMA index_list(passkeys)")
        return {name: unique for _, name, unique, *_ in rows}
    finally:
        db.close()


def test_old_non_unique_index_is_replaced_by_unique_one(tmp_path):
    path = str(tmp_path / "old.db")
    _old_db(path)
    Store(path).close()
    indexes = _passkey_indexes(path)
    assert indexes.get("idx_passkeys_cid_unique") == 1
    assert "idx_passkeys_cid" not in indexes


def test_old_db_with_duplicates_still_starts(tmp_path, caplog):
    path = str(tmp_path / "dup.db")
    _old_db(path, [(1, b"cid", b"a"), (2, b"cid", b"b")])
    with caplog.at_level(logging.WARNING, logger="sauna_bridge.store"):
        s = Store(path)  # must not crash
    try:
        assert any("idx_passkeys_cid_unique" in r.getMessage() for r in caplog.records)
        assert s.credential_id_registered(b"cid") is True
    finally:
        s.close()
    assert "idx_passkeys_cid_unique" not in _passkey_indexes(path)


def test_credential_id_registered_includes_revoked_devices(store, t0):
    d = store.create_device("a", "p", "h", t0)
    assert store.credential_id_registered(b"cid") is False
    store.add_passkey(d, b"cid", b"pub", 0)
    store.revoke_device(d)
    assert store.credential_id_registered(b"cid") is True


def test_has_passkeys_ignores_revoked_devices(store, t0):
    assert store.has_passkeys() is False
    d = store.create_device("a", "p", "h", t0)
    store.add_passkey(d, b"cid", b"pub", 0)
    assert store.has_passkeys() is True
    store.revoke_device(d)
    assert store.has_passkeys() is False


def test_session_by_id(store, t0):
    sid = store.open_session(t0, Mode.SAUNA, 80, started_by=2)
    row = store.session(sid)
    assert (row.id, row.mode, row.target, row.started_by) == (sid, Mode.SAUNA, 80, 2)
    assert store.session(sid + 1) is None


def test_events(store, t0):
    assert store.last_event() is None
    store.log_event(t0, None, "start", "sauna 80")
    store.log_event(t0 + timedelta(seconds=1), 3, "stop")
    e = store.last_event()
    assert (e.device_id, e.action, e.detail, e.at) == (3, "stop", "", t0 + timedelta(seconds=1))


def test_pin_failure_times_since(store, t0):
    store.add_pin_failure(t0)
    store.add_pin_failure(t0 - timedelta(hours=1))
    store.add_pin_failure(t0 - timedelta(minutes=5))
    assert store.pin_failure_times_since(t0 - timedelta(minutes=15)) == [
        t0 - timedelta(minutes=5),
        t0,
    ]
