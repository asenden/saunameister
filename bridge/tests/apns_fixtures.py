"""Shared fixtures and helpers for APNs / Dispatcher tests.

Test keys are generated per test with `cryptography`; no real key ever touches the repo.
"""

import dataclasses
import json
import secrets
from dataclasses import dataclass
from datetime import UTC, datetime

import httpx
import pytest
import respx
from cryptography.hazmat.primitives import serialization
from cryptography.hazmat.primitives.asymmetric import ec

from sauna_bridge.clock import FakeClock
from sauna_bridge.notify.apns import ApnsClient
from sauna_bridge.notify.dispatcher import Dispatcher
from sauna_bridge.store import Store
from sauna_bridge.tracker import Event, EventKind

APNS_KEY_ID = "TESTKEY123"
APNS_PATTERN = r"https://api(\.sandbox)?\.push\.apple\.com/3/device/.*"


@pytest.fixture
def clock() -> FakeClock:
    # fixed point in the past, so JWT `iat` is never "in the future" for PyJWT
    return FakeClock(datetime(2026, 1, 15, 18, 0, 0, tzinfo=UTC))


@pytest.fixture
def ec_private_key() -> ec.EllipticCurvePrivateKey:
    return ec.generate_private_key(ec.SECP256R1())


@pytest.fixture
def ec_public_key(ec_private_key) -> ec.EllipticCurvePublicKey:
    return ec_private_key.public_key()


@pytest.fixture
def apns_key_file(tmp_path, ec_private_key):
    path = tmp_path / "AuthKey_TEST.p8"
    path.write_bytes(
        ec_private_key.private_bytes(
            serialization.Encoding.PEM,
            serialization.PrivateFormat.PKCS8,
            serialization.NoEncryption(),
        )
    )
    return path


@pytest.fixture
def apns_settings(settings, apns_key_file):
    return dataclasses.replace(
        settings, apns_key_path=str(apns_key_file), apns_key_id=APNS_KEY_ID
    )


@pytest.fixture
def mock_apns():
    with respx.mock(assert_all_called=False) as router:
        router.post(url__regex=APNS_PATTERN, name="apns").mock(
            return_value=httpx.Response(200)
        )
        yield router


@pytest.fixture
def mock_apns_410(mock_apns):
    mock_apns.routes["apns"].mock(
        return_value=httpx.Response(410, json={"reason": "Unregistered"})
    )
    return mock_apns


@pytest.fixture
async def apns(apns_settings, clock):
    client = ApnsClient(apns_settings, clock)
    yield client
    await client.aclose()


@pytest.fixture
def store(tmp_path) -> Store:
    s = Store(str(tmp_path / "notify.db"))
    yield s
    s.close()


@pytest.fixture
async def dispatcher(store, apns, apns_settings, clock) -> Dispatcher:
    return Dispatcher(store, apns, apns_settings, clock)


@pytest.fixture
async def dispatcher_no_key(store, settings, clock):
    client = ApnsClient(settings, clock)
    yield Dispatcher(store, client, settings, clock)
    await client.aclose()


@dataclass
class SentPush:
    token: str
    payload: dict
    push_type: str
    priority: int
    topic: str


class Sent:
    """View on the pushes that reached the mocked APNs."""

    def __init__(self, router: respx.MockRouter) -> None:
        self._router = router

    def all(self) -> list[SentPush]:
        result = []
        for call in self._router.calls:
            req = call.request
            result.append(
                SentPush(
                    token=req.url.path.rsplit("/", 1)[-1],
                    payload=json.loads(req.content),
                    push_type=req.headers["apns-push-type"],
                    priority=int(req.headers["apns-priority"]),
                    topic=req.headers["apns-topic"],
                )
            )
        return result

    def to(self, token: str) -> list[SentPush]:
        return [p for p in self.all() if p.token == token]

    def count(self, token: str) -> int:
        return len(self.to(token))

    def last(self, token: str) -> SentPush:
        return self.to(token)[-1]

    def only(self, token: str) -> SentPush:
        pushes = self.to(token)
        assert len(pushes) == 1, pushes
        return pushes[0]

    def alerts(self) -> list[SentPush]:
        return [p for p in self.all() if p.push_type == "alert"]

    def background(self) -> list[SentPush]:
        return [p for p in self.all() if p.push_type == "background"]


@pytest.fixture
def sent(mock_apns) -> Sent:
    return Sent(mock_apns)


def tok(label: str) -> str:
    """A valid (hex, 64 chars) push token that still reads like its label: tok("ACT")."""
    return label.encode().hex().ljust(64, "0")


def paired(store: Store, **push) -> int:
    """Create a paired device and set its push tokens / prefs."""
    device_id = store.create_device(
        "iPhone", "Jan", secrets.token_hex(8), datetime(2026, 1, 1, tzinfo=UTC)
    )
    if push:
        store.update_device_push(device_id, **push)
    return device_id


def ev(kind: EventKind, session_id: int = 1, **detail) -> Event:
    return Event(kind, session_id, datetime(2026, 1, 15, 18, 0, 0, tzinfo=UTC), detail)
