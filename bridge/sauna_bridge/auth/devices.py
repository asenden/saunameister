import hashlib
import logging
import secrets
import sqlite3
from dataclasses import dataclass
from datetime import datetime, timedelta

from sauna_bridge.clock import Clock
from sauna_bridge.config import Settings
from sauna_bridge.store import DeviceRow, Store

log = logging.getLogger("sauna_bridge.auth")

CODE_ALPHABET = "ABCDEFGHJKMNPQRSTUVWXYZ23456789"
CODE_LENGTH = 8
CODE_TTL = timedelta(minutes=10)
LOCK_WINDOW = timedelta(minutes=15)
LOCK_THRESHOLD = 10


class PairingError(Exception):
    pass


class PairingLocked(PairingError):
    pass


class Unauthorized(Exception):
    pass


def new_token() -> str:
    return secrets.token_urlsafe(32)


def hash_secret(s: str) -> str:
    return hashlib.sha256(s.encode()).hexdigest()


def _normalize(code: str) -> str:
    return code.strip().replace("-", "").replace(" ", "").upper()


@dataclass
class PairingCode:
    code: str
    expires_at: datetime
    qr_payload: str


class DeviceAuth:
    def __init__(self, store: Store, settings: Settings, clock: Clock) -> None:
        self._store = store
        self._settings = settings
        self._clock = clock

    def create_pairing_code(self) -> PairingCode:
        raw = "".join(secrets.choice(CODE_ALPHABET) for _ in range(CODE_LENGTH))
        expires_at = self._clock.now() + CODE_TTL
        self._store.add_pairing_code(hash_secret(raw), expires_at)
        code = f"{raw[:4]}-{raw[4:]}"
        return PairingCode(
            code=code,
            expires_at=expires_at,
            qr_payload=f"saunabridge://pair?host={self._settings.public_domain}&code={code}",
        )

    def pair(self, code: str, name: str, person: str) -> tuple[int, str]:
        now = self._clock.now()
        if self._store.pair_failures_since(now - LOCK_WINDOW) >= LOCK_THRESHOLD:
            raise PairingLocked("Too many failed pairing attempts")
        if not self._store.consume_pairing_code(hash_secret(_normalize(code)), now):
            self._store.add_pair_failure(now)
            raise PairingError("Invalid or expired pairing code")
        token = new_token()
        device_id = self._store.create_device(name, person, hash_secret(token), now)
        return device_id, token

    def authenticate(self, authorization_header: str | None) -> DeviceRow:
        prefix = "Bearer "
        if not authorization_header or not authorization_header.startswith(prefix):
            raise Unauthorized("Missing or malformed Authorization header")
        token = authorization_header[len(prefix) :]
        if not token or token != token.strip() or " " in token:
            raise Unauthorized("Missing or malformed Authorization header")
        device = self._store.device_by_token_hash(hash_secret(token))
        if device is None:
            raise Unauthorized("Unknown or revoked token")
        try:
            self._store.touch_device(device.id, self._clock.now())
        except sqlite3.Error as e:
            # last_seen is informational: a full disk must never block Stop
            log.warning("could not update last_seen of device %s: %s", device.id, e)
        return device
