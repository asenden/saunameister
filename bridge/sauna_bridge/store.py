from __future__ import annotations

import json
import logging
import sqlite3
import threading
from dataclasses import dataclass
from datetime import UTC, datetime
from typing import Any, Literal

from sauna_bridge.klafs.models import Mode, SaunaStatus


log = logging.getLogger("sauna_bridge.store")


class _Unset:
    def __repr__(self) -> str:
        return "UNSET"


UNSET: Any = _Unset()

DEFAULT_PREFS: dict[str, bool] = {
    "ready": True,
    "start_failed": True,
    "not_rising": True,
    "module_offline": True,
    "klafs_login_failed": True,
    "session_started": True,
    "session_ended": True,
    "sauna_offline": True,
}

_SCHEMA = """
CREATE TABLE IF NOT EXISTS sessions (
    id INTEGER PRIMARY KEY AUTOINCREMENT,
    started_at TEXT NOT NULL,
    ended_at TEXT,
    mode INTEGER NOT NULL,
    target INTEGER NOT NULL,
    ready_at TEXT,
    max_temperature INTEGER,
    started_by INTEGER
);
CREATE TABLE IF NOT EXISTS measurements (
    id INTEGER PRIMARY KEY AUTOINCREMENT,
    at TEXT NOT NULL,
    temperature INTEGER,
    target INTEGER NOT NULL,
    humidity INTEGER,
    state TEXT NOT NULL,
    session_id INTEGER
);
CREATE INDEX IF NOT EXISTS idx_measurements_at ON measurements(at);
CREATE INDEX IF NOT EXISTS idx_measurements_session ON measurements(session_id);
CREATE TABLE IF NOT EXISTS devices (
    id INTEGER PRIMARY KEY AUTOINCREMENT,
    name TEXT NOT NULL,
    person TEXT NOT NULL,
    token_hash TEXT NOT NULL,
    created_at TEXT NOT NULL,
    last_seen TEXT,
    apns_token TEXT,
    push_to_start_token TEXT,
    activity_token TEXT,
    prefs TEXT NOT NULL DEFAULT '{}',
    revoked INTEGER NOT NULL DEFAULT 0
);
CREATE INDEX IF NOT EXISTS idx_devices_token_hash ON devices(token_hash);
CREATE TABLE IF NOT EXISTS pairing_codes (
    code_hash TEXT PRIMARY KEY,
    expires_at TEXT NOT NULL
);
CREATE TABLE IF NOT EXISTS pair_failures (at TEXT NOT NULL);
CREATE TABLE IF NOT EXISTS pin_failures (at TEXT NOT NULL);
CREATE TABLE IF NOT EXISTS challenges (
    id TEXT PRIMARY KEY,
    device_id INTEGER NOT NULL,
    purpose TEXT NOT NULL,
    challenge BLOB NOT NULL,
    expires_at TEXT NOT NULL
);
CREATE TABLE IF NOT EXISTS passkeys (
    id INTEGER PRIMARY KEY AUTOINCREMENT,
    device_id INTEGER NOT NULL,
    credential_id BLOB NOT NULL,
    public_key BLOB NOT NULL,
    sign_count INTEGER NOT NULL
);
CREATE TABLE IF NOT EXISTS events (
    id INTEGER PRIMARY KEY AUTOINCREMENT,
    at TEXT NOT NULL,
    device_id INTEGER,
    action TEXT NOT NULL,
    detail TEXT NOT NULL DEFAULT ''
);
"""

_PASSKEY_CID_UNIQUE = (
    "CREATE UNIQUE INDEX IF NOT EXISTS idx_passkeys_cid_unique ON passkeys(credential_id)"
)

_PUSH_COLUMNS = ("apns_token", "push_to_start_token", "activity_token")


def _ts(dt: datetime) -> str:
    """Fixed-width ISO-8601 UTC, so string comparison equals time comparison."""
    if dt.tzinfo is None:
        raise ValueError("naive datetime not allowed")
    return dt.astimezone(UTC).strftime("%Y-%m-%dT%H:%M:%S.%fZ")


def _dt(s: str | None) -> datetime | None:
    if s is None:
        return None
    return datetime.strptime(s, "%Y-%m-%dT%H:%M:%S.%fZ").replace(tzinfo=UTC)


@dataclass
class Point:
    at: datetime
    temperature: int | None
    target: int
    humidity: int | None


@dataclass
class SessionRow:
    id: int
    started_at: datetime
    ended_at: datetime | None
    mode: Mode
    target: int
    ready_at: datetime | None
    max_temperature: int | None
    started_by: int | None


@dataclass
class DeviceRow:
    id: int
    name: str
    person: str
    created_at: datetime
    last_seen: datetime | None
    apns_token: str | None
    push_to_start_token: str | None
    activity_token: str | None
    prefs: dict[str, bool]
    revoked: bool


@dataclass
class PasskeyRow:
    id: int
    device_id: int
    credential_id: bytes
    public_key: bytes
    sign_count: int


@dataclass
class EventRow:
    id: int
    at: datetime
    device_id: int | None
    action: str
    detail: str


def _session(r: sqlite3.Row) -> SessionRow:
    return SessionRow(
        id=r["id"],
        started_at=_dt(r["started_at"]),  # type: ignore[arg-type]
        ended_at=_dt(r["ended_at"]),
        mode=Mode(r["mode"]),
        target=r["target"],
        ready_at=_dt(r["ready_at"]),
        max_temperature=r["max_temperature"],
        started_by=r["started_by"],
    )


def _point(r: sqlite3.Row) -> Point:
    return Point(
        at=_dt(r["at"]),  # type: ignore[arg-type]
        temperature=r["temperature"],
        target=r["target"],
        humidity=r["humidity"],
    )


def _device(r: sqlite3.Row) -> DeviceRow:
    return DeviceRow(
        id=r["id"],
        name=r["name"],
        person=r["person"],
        created_at=_dt(r["created_at"]),  # type: ignore[arg-type]
        last_seen=_dt(r["last_seen"]),
        apns_token=r["apns_token"],
        push_to_start_token=r["push_to_start_token"],
        activity_token=r["activity_token"],
        prefs={**DEFAULT_PREFS, **json.loads(r["prefs"])},
        revoked=bool(r["revoked"]),
    )


def _passkey(r: sqlite3.Row) -> PasskeyRow:
    return PasskeyRow(
        id=r["id"],
        device_id=r["device_id"],
        credential_id=bytes(r["credential_id"]),
        public_key=bytes(r["public_key"]),
        sign_count=r["sign_count"],
    )


class Store:
    def __init__(self, path: str) -> None:
        self._db = sqlite3.connect(path, check_same_thread=False)
        self._db.row_factory = sqlite3.Row
        self._lock = threading.Lock()
        self._db.execute("PRAGMA journal_mode=WAL")
        with self._lock:
            self._db.executescript(_SCHEMA)
            self._db.commit()
            self._ensure_unique_credential_ids()

    def _ensure_unique_credential_ids(self) -> None:
        """Replaces the old non-unique credential_id index by a unique one.

        A database that already holds duplicates keeps its old index and only logs a
        warning: PasskeyService checks for duplicates itself before every insert.
        """
        try:
            self._db.execute(_PASSKEY_CID_UNIQUE)
        except sqlite3.IntegrityError as e:
            self._db.rollback()
            log.warning("could not create idx_passkeys_cid_unique (duplicate passkeys?): %s", e)
            return
        self._db.execute("DROP INDEX IF EXISTS idx_passkeys_cid")
        self._db.commit()

    def close(self) -> None:
        self._db.close()

    def _write(self, sql: str, params: tuple = ()) -> sqlite3.Cursor:
        with self._lock:
            try:
                cur = self._db.execute(sql, params)
                self._db.commit()
            except sqlite3.Error:
                self._db.rollback()  # never leave a failed write's transaction open
                raise
            return cur

    def _all(self, sql: str, params: tuple = ()) -> list[sqlite3.Row]:
        with self._lock:
            return self._db.execute(sql, params).fetchall()

    def _one(self, sql: str, params: tuple = ()) -> sqlite3.Row | None:
        with self._lock:
            return self._db.execute(sql, params).fetchone()

    # --- measurements / sessions -------------------------------------------------

    def add_measurement(self, at: datetime, status: SaunaStatus, session_id: int | None) -> None:
        self._write(
            "INSERT INTO measurements (at, temperature, target, humidity, state, session_id)"
            " VALUES (?, ?, ?, ?, ?, ?)",
            (
                _ts(at),
                status.current_temperature,
                status.target_temperature,
                status.current_humidity,
                status.state.value,
                session_id,
            ),
        )

    def open_session(self, at: datetime, mode: Mode, target: int, started_by: int | None) -> int:
        cur = self._write(
            "INSERT INTO sessions (started_at, mode, target, started_by) VALUES (?, ?, ?, ?)",
            (_ts(at), int(mode), target, started_by),
        )
        assert cur.lastrowid is not None
        return cur.lastrowid

    def set_session_ready(self, id: int, at: datetime) -> None:
        self._write("UPDATE sessions SET ready_at = ? WHERE id = ?", (_ts(at), id))

    def bump_session_max(self, id: int, temperature: int) -> None:
        self._write(
            "UPDATE sessions SET max_temperature = ? WHERE id = ?"
            " AND (max_temperature IS NULL OR max_temperature < ?)",
            (temperature, id, temperature),
        )

    def close_session(self, id: int, at: datetime) -> None:
        self._write("UPDATE sessions SET ended_at = ? WHERE id = ?", (_ts(at), id))

    def open_session_row(self) -> SessionRow | None:
        r = self._one(
            "SELECT * FROM sessions WHERE ended_at IS NULL ORDER BY id DESC LIMIT 1"
        )
        return _session(r) if r else None

    def session(self, id: int) -> SessionRow | None:
        r = self._one("SELECT * FROM sessions WHERE id = ?", (id,))
        return _session(r) if r else None

    def list_sessions(self, limit: int = 50) -> list[SessionRow]:
        rows = self._all("SELECT * FROM sessions ORDER BY started_at DESC, id DESC LIMIT ?", (limit,))
        return [_session(r) for r in rows]

    def session_points(self, id: int) -> list[Point]:
        rows = self._all(
            "SELECT * FROM measurements WHERE session_id = ? ORDER BY at, id", (id,)
        )
        return [_point(r) for r in rows]

    def recent_points(self, since: datetime) -> list[Point]:
        rows = self._all("SELECT * FROM measurements WHERE at >= ? ORDER BY at, id", (_ts(since),))
        return [_point(r) for r in rows]

    def completed_heatups(
        self, mode: Mode, limit: int = 10
    ) -> list[tuple[SessionRow, list[Point]]]:
        rows = self._all(
            "SELECT * FROM sessions WHERE mode = ? AND ready_at IS NOT NULL"
            " ORDER BY started_at DESC, id DESC LIMIT ?",
            (int(mode), limit),
        )
        result = []
        for r in rows:
            s = _session(r)
            pts = self._all(
                "SELECT * FROM measurements WHERE session_id = ? AND at <= ? ORDER BY at, id",
                (s.id, r["ready_at"]),
            )
            result.append((s, [_point(p) for p in pts]))
        return result

    # --- devices -----------------------------------------------------------------

    def create_device(self, name: str, person: str, token_hash: str, at: datetime) -> int:
        cur = self._write(
            "INSERT INTO devices (name, person, token_hash, created_at) VALUES (?, ?, ?, ?)",
            (name, person, token_hash, _ts(at)),
        )
        assert cur.lastrowid is not None
        return cur.lastrowid

    def device_by_token_hash(self, h: str) -> DeviceRow | None:
        r = self._one("SELECT * FROM devices WHERE token_hash = ? AND revoked = 0", (h,))
        return _device(r) if r else None

    def list_devices(self) -> list[DeviceRow]:
        return [_device(r) for r in self._all("SELECT * FROM devices WHERE revoked = 0 ORDER BY id")]

    def revoke_device(self, id: int) -> None:
        self._write("UPDATE devices SET revoked = 1 WHERE id = ?", (id,))

    def touch_device(self, id: int, at: datetime) -> None:
        self._write("UPDATE devices SET last_seen = ? WHERE id = ?", (_ts(at), id))

    def update_device_push(
        self,
        id: int,
        *,
        apns_token: str | None = UNSET,
        push_to_start_token: str | None = UNSET,
        activity_token: str | None = UNSET,
        prefs: dict[str, bool] = UNSET,
    ) -> None:
        values = {
            "apns_token": apns_token,
            "push_to_start_token": push_to_start_token,
            "activity_token": activity_token,
        }
        sets = [f"{k} = ?" for k, v in values.items() if v is not UNSET]
        params: list[Any] = [v for v in values.values() if v is not UNSET]
        if prefs is not UNSET:
            sets.append("prefs = ?")
            params.append(json.dumps(prefs))
        if not sets:
            return
        self._write(f"UPDATE devices SET {', '.join(sets)} WHERE id = ?", (*params, id))

    def clear_token(self, token: str) -> None:
        with self._lock:
            for col in _PUSH_COLUMNS:
                self._db.execute(f"UPDATE devices SET {col} = NULL WHERE {col} = ?", (token,))
            self._db.commit()

    # --- pairing codes -----------------------------------------------------------

    def add_pairing_code(self, code_hash: str, expires_at: datetime) -> None:
        self._write(
            "INSERT OR REPLACE INTO pairing_codes (code_hash, expires_at) VALUES (?, ?)",
            (code_hash, _ts(expires_at)),
        )

    def consume_pairing_code(self, code_hash: str, now: datetime) -> bool:
        cur = self._write(
            "DELETE FROM pairing_codes WHERE code_hash = ? AND expires_at > ?",
            (code_hash, _ts(now)),
        )
        return cur.rowcount == 1

    def add_pair_failure(self, at: datetime) -> None:
        self._write("INSERT INTO pair_failures (at) VALUES (?)", (_ts(at),))

    def pair_failures_since(self, at: datetime) -> int:
        r = self._one("SELECT COUNT(*) AS n FROM pair_failures WHERE at >= ?", (_ts(at),))
        return r["n"]  # type: ignore[index]

    # --- challenges --------------------------------------------------------------

    def add_challenge(
        self,
        id: str,
        device_id: int,
        purpose: Literal["start", "register_pin", "register_webauthn"],
        challenge: bytes,
        expires_at: datetime,
    ) -> None:
        self._write(
            "INSERT OR REPLACE INTO challenges (id, device_id, purpose, challenge, expires_at)"
            " VALUES (?, ?, ?, ?, ?)",
            (id, device_id, purpose, challenge, _ts(expires_at)),
        )

    def consume_challenge(
        self,
        id: str,
        device_id: int,
        purpose: Literal["start", "register_pin", "register_webauthn"],
        now: datetime,
    ) -> bytes | None:
        with self._lock:
            r = self._db.execute(
                "SELECT challenge FROM challenges"
                " WHERE id = ? AND device_id = ? AND purpose = ? AND expires_at > ?",
                (id, device_id, purpose, _ts(now)),
            ).fetchone()
            if r is None:
                return None
            self._db.execute("DELETE FROM challenges WHERE id = ?", (id,))
            self._db.commit()
            return bytes(r["challenge"])

    # --- PIN failures ------------------------------------------------------------

    def add_pin_failure(self, at: datetime) -> None:
        self._write("INSERT INTO pin_failures (at) VALUES (?)", (_ts(at),))

    def pin_failures_since(self, at: datetime) -> int:
        r = self._one("SELECT COUNT(*) AS n FROM pin_failures WHERE at >= ?", (_ts(at),))
        return r["n"]  # type: ignore[index]

    def pin_failure_times_since(self, at: datetime) -> list[datetime]:
        rows = self._all("SELECT at FROM pin_failures WHERE at >= ? ORDER BY at", (_ts(at),))
        return [_dt(r["at"]) for r in rows]  # type: ignore[misc]

    def clear_pin_failures(self) -> None:
        self._write("DELETE FROM pin_failures")

    # --- passkeys ----------------------------------------------------------------

    def add_passkey(
        self, device_id: int, credential_id: bytes, public_key: bytes, sign_count: int
    ) -> int:
        cur = self._write(
            "INSERT INTO passkeys (device_id, credential_id, public_key, sign_count)"
            " VALUES (?, ?, ?, ?)",
            (device_id, credential_id, public_key, sign_count),
        )
        assert cur.lastrowid is not None
        return cur.lastrowid

    def passkey_by_credential_id(self, cid: bytes) -> PasskeyRow | None:
        r = self._one(
            "SELECT p.* FROM passkeys p JOIN devices d ON d.id = p.device_id"
            " WHERE p.credential_id = ? AND d.revoked = 0",
            (cid,),
        )
        return _passkey(r) if r else None

    def credential_id_registered(self, cid: bytes) -> bool:
        """True if any device, revoked ones included, ever registered this credential id."""
        r = self._one("SELECT 1 FROM passkeys WHERE credential_id = ? LIMIT 1", (cid,))
        return r is not None

    def passkeys_for_device(self, device_id: int) -> list[PasskeyRow]:
        rows = self._all("SELECT * FROM passkeys WHERE device_id = ? ORDER BY id", (device_id,))
        return [_passkey(r) for r in rows]

    def has_passkeys(self) -> bool:
        r = self._one(
            "SELECT 1 FROM passkeys p JOIN devices d ON d.id = p.device_id"
            " WHERE d.revoked = 0 LIMIT 1"
        )
        return r is not None

    def update_sign_count(self, id: int, n: int) -> None:
        self._write("UPDATE passkeys SET sign_count = ? WHERE id = ?", (n, id))

    # --- event log ---------------------------------------------------------------

    def log_event(
        self, at: datetime, device_id: int | None, action: str, detail: str = ""
    ) -> None:
        self._write(
            "INSERT INTO events (at, device_id, action, detail) VALUES (?, ?, ?, ?)",
            (_ts(at), device_id, action, detail),
        )

    def last_event(self) -> EventRow | None:
        r = self._one("SELECT * FROM events ORDER BY id DESC LIMIT 1")
        if r is None:
            return None
        return EventRow(
            id=r["id"],
            at=_dt(r["at"]),  # type: ignore[arg-type]
            device_id=r["device_id"],
            action=r["action"],
            detail=r["detail"],
        )
