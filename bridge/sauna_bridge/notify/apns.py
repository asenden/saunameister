"""Minimal APNs HTTP/2 client with token-based (ES256 JWT) authentication."""

from __future__ import annotations

import asyncio
import logging
import re
from dataclasses import dataclass
from datetime import datetime, timedelta
from pathlib import Path
from typing import Literal

import httpx
import jwt
from cryptography.hazmat.primitives import serialization
from cryptography.hazmat.primitives.asymmetric import ec

from sauna_bridge.clock import Clock
from sauna_bridge.config import Settings

log = logging.getLogger("sauna_bridge.notify")

PushType = Literal["alert", "background", "liveactivity"]

_HOSTS = {
    "sandbox": "https://api.sandbox.push.apple.com",
    "production": "https://api.push.apple.com",
}
# APNs device / push-to-start / activity tokens are hex strings; anything else never
# reaches a URL path
PUSH_TOKEN_RE = re.compile(r"[0-9a-fA-F]{32,200}")
JWT_REUSE = timedelta(minutes=50)
TIMEOUT_SECONDS = 10.0
# Hard upper bound for one send. httpcore's HTTP/2 can wait forever without its own
# timeouts firing (concurrent requests on a fresh connection hung the NAS poller for
# hours), so the client's timeouts alone are not enough.
SEND_DEADLINE_SECONDS = 20.0


@dataclass
class ApnsResult:
    status: int
    reason: str | None


def is_valid_push_token(token: str) -> bool:
    return PUSH_TOKEN_RE.fullmatch(token) is not None


def _short(token: str) -> str:
    return repr(token[:8]) + "…"


class ApnsClient:
    def __init__(
        self, settings: Settings, clock: Clock, http: httpx.AsyncClient | None = None
    ) -> None:
        self._settings = settings
        self._clock = clock
        self._owns_http = http is None
        self._http = http or httpx.AsyncClient(http2=True, timeout=TIMEOUT_SECONDS)
        self._key: ec.EllipticCurvePrivateKey | None = None
        self._jwt: str | None = None
        self._jwt_at: datetime | None = None
        # one request at a time: concurrent HTTP/2 streams are what hangs (see above)
        self._send_lock = asyncio.Lock()

    @property
    def enabled(self) -> bool:
        return bool(self._settings.apns_key_path and self._settings.apns_key_id)

    async def aclose(self) -> None:
        if self._owns_http:
            await self._http.aclose()

    def _load_key(self) -> ec.EllipticCurvePrivateKey:
        if self._key is None:
            assert self._settings.apns_key_path is not None
            pem = Path(self._settings.apns_key_path).read_bytes()
            key = serialization.load_pem_private_key(pem, password=None)
            if not isinstance(key, ec.EllipticCurvePrivateKey):
                raise ValueError("APNs key is not an EC private key")
            self._key = key
        return self._key

    def _bearer(self) -> str:
        now = self._clock.now()
        if (
            self._jwt is None
            or self._jwt_at is None
            or not (self._jwt_at <= now < self._jwt_at + JWT_REUSE)
        ):
            self._jwt = jwt.encode(
                {"iss": self._settings.apple_team_id, "iat": int(now.timestamp())},
                self._load_key(),
                algorithm="ES256",
                headers={"kid": self._settings.apns_key_id},
            )
            self._jwt_at = now
        return self._jwt

    async def send(
        self, token: str, payload: dict, *, push_type: PushType, priority: int
    ) -> ApnsResult:
        """Send one push. Never raises: failures come back as an ApnsResult and are logged."""
        if not self.enabled:
            return ApnsResult(0, "disabled")
        if not is_valid_push_token(token):
            log.warning("refusing APNs %s push to malformed token %s", push_type, _short(token))
            return ApnsResult(0, "invalid_token")
        try:
            bearer = self._bearer()
        except Exception:
            log.exception("APNs key could not be loaded from %s", self._settings.apns_key_path)
            return ApnsResult(0, "key_error")

        topic = self._settings.app_bundle_id
        if push_type == "liveactivity":
            topic += ".push-type.liveactivity"
        url = f"{_HOSTS[self._settings.apns_env]}/3/device/{token}"
        headers = {
            "authorization": f"bearer {bearer}",
            "apns-push-type": push_type,
            "apns-priority": str(priority),
            "apns-topic": topic,
        }
        try:
            async with self._send_lock, asyncio.timeout(SEND_DEADLINE_SECONDS):
                resp = await self._http.post(url, json=payload, headers=headers)
        except TimeoutError:
            log.warning(
                "APNs %s push to %s gave up after %.0f s", push_type, _short(token),
                SEND_DEADLINE_SECONDS,
            )
            return ApnsResult(0, "network_error")
        except Exception as e:
            log.warning("APNs %s push to %s failed: %r", push_type, _short(token), e)
            return ApnsResult(0, "network_error")

        if resp.status_code == 200:
            return ApnsResult(200, None)
        reason: str | None
        try:
            reason = resp.json().get("reason")
        except Exception:
            reason = None
        log.warning(
            "APNs %s push to %s rejected: %s %s",
            push_type,
            _short(token),
            resp.status_code,
            reason,
        )
        return ApnsResult(resp.status_code, reason)
