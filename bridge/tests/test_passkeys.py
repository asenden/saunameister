import json
from datetime import UTC, datetime

import pytest
from soft_webauthn import SoftWebauthnDevice
from webauthn.helpers import base64url_to_bytes, bytes_to_base64url

from sauna_bridge.auth.passkeys import PasskeyInvalid, PasskeyService, apple_app_site_association
from sauna_bridge.auth.start_guard import InvalidChallenge, StartDenied, StartGuard, WrongPin
from sauna_bridge.clock import FakeClock
from sauna_bridge.store import Store
from tests.webauthn_helpers import (
    UVSoftWebauthnDevice,
    to_create_options,
    to_get_options,
    to_json_credential,
)

ORIGIN = "https://sauna.jb23.myds.me"


@pytest.fixture
def clock():
    return FakeClock(datetime(2026, 12, 6, 16, 0, 0, tzinfo=UTC))


@pytest.fixture
def store(tmp_path, clock):
    s = Store(str(tmp_path / "p.db"))
    s.create_device("iPhone", "Albrecht", "hash-1", clock.now())  # device id 1
    yield s
    s.close()


@pytest.fixture
def guard(store, settings, clock):
    return StartGuard(store, settings, clock)


@pytest.fixture
def passkeys(store, guard, settings):
    return PasskeyService(store, guard, settings)


@pytest.fixture
def soft_device():
    return UVSoftWebauthnDevice()


def register(passkeys, guard, device, device_id=1):
    c = guard.new_challenge(device_id, "register_pin")
    opts = json.loads(passkeys.registration_options(device_id, "Albrecht", c.id, "2468"))
    cred = device.create(to_create_options(opts), ORIGIN)
    return passkeys.verify_registration(device_id, opts["challenge_id"], to_json_credential(cred))


@pytest.fixture
def registered_soft_device(passkeys, guard, soft_device):
    register(passkeys, guard, soft_device)
    return soft_device


def test_register_then_start(passkeys, guard, soft_device):
    c = guard.new_challenge(1, "register_pin")
    opts = json.loads(passkeys.registration_options(1, "Albrecht", c.id, "2468"))
    cred = soft_device.create(to_create_options(opts), "https://sauna.jb23.myds.me")
    pk_id = passkeys.verify_registration(1, opts["challenge_id"], to_json_credential(cred))
    ch, aopts = passkeys.authentication_options(1)
    assertion = soft_device.get(to_get_options(json.loads(aopts)), "https://sauna.jb23.myds.me")
    assert passkeys.verify_start(1, ch.id, to_json_credential(assertion)) == pk_id


def test_registration_requires_correct_pin(passkeys, guard):
    c = guard.new_challenge(1, "register_pin")
    with pytest.raises(WrongPin):
        passkeys.registration_options(1, "x", c.id, "0000")


def test_wrong_origin_rejected(passkeys, guard, registered_soft_device):
    ch, aopts = passkeys.authentication_options(1)
    assertion = registered_soft_device.get(
        to_get_options(json.loads(aopts)), "https://evil.example"
    )
    with pytest.raises(PasskeyInvalid):
        passkeys.verify_start(1, ch.id, to_json_credential(assertion))


def test_assertion_cannot_be_replayed(passkeys, registered_soft_device):
    ch, aopts = passkeys.authentication_options(1)
    a = to_json_credential(
        registered_soft_device.get(to_get_options(json.loads(aopts)), "https://sauna.jb23.myds.me")
    )
    passkeys.verify_start(1, ch.id, a)
    with pytest.raises(InvalidChallenge):
        passkeys.verify_start(1, ch.id, a)


def test_aasa(settings):
    assert apple_app_site_association(settings) == {
        "webcredentials": {"apps": ["QTL44NY26P.de.jb23.sauna"]}
    }


def test_registration_options_shape(passkeys, guard, store):
    c = guard.new_challenge(1, "register_pin")
    opts = json.loads(passkeys.registration_options(1, "Albrecht", c.id, "2468"))
    assert opts["rp"] == {"id": "sauna.jb23.myds.me", "name": "Sauna"}
    assert base64url_to_bytes(opts["user"]["id"]) == b"1"
    assert opts["user"]["name"] == opts["user"]["displayName"] == "Albrecht"
    assert opts["authenticatorSelection"]["residentKey"] == "required"
    assert opts["authenticatorSelection"]["userVerification"] == "required"
    assert opts["excludeCredentials"] == []
    # the WebAuthn challenge is the nonce of the new one-time register challenge
    assert store.consume_challenge(
        opts["challenge_id"], 1, "register_webauthn", datetime(2026, 12, 6, 16, 0, 0, tzinfo=UTC)
    ) == base64url_to_bytes(opts["challenge"])


def test_registration_challenge_is_one_time(passkeys, guard):
    c = guard.new_challenge(1, "register_pin")
    passkeys.registration_options(1, "Albrecht", c.id, "2468")
    with pytest.raises(InvalidChallenge):
        passkeys.registration_options(1, "Albrecht", c.id, "2468")


def test_existing_passkeys_are_excluded(passkeys, guard, registered_soft_device):
    c = guard.new_challenge(1, "register_pin")
    opts = json.loads(passkeys.registration_options(1, "Albrecht", c.id, "2468"))
    assert [base64url_to_bytes(e["id"]) for e in opts["excludeCredentials"]] == [
        registered_soft_device.credential_id
    ]


def test_registration_with_wrong_origin_rejected(passkeys, guard, soft_device, store):
    c = guard.new_challenge(1, "register_pin")
    opts = json.loads(passkeys.registration_options(1, "Albrecht", c.id, "2468"))
    cred = soft_device.create(to_create_options(opts), "https://evil.example")
    with pytest.raises(PasskeyInvalid):
        passkeys.verify_registration(1, opts["challenge_id"], to_json_credential(cred))
    assert store.passkeys_for_device(1) == []


def test_registration_without_user_verification_rejected(passkeys, guard, store):
    c = guard.new_challenge(1, "register_pin")
    opts = json.loads(passkeys.registration_options(1, "Albrecht", c.id, "2468"))
    cred = SoftWebauthnDevice().create(to_create_options(opts), ORIGIN)  # user present only
    with pytest.raises(PasskeyInvalid):
        passkeys.verify_registration(1, opts["challenge_id"], to_json_credential(cred))


def test_registration_needs_register_challenge(passkeys, guard, soft_device):
    c = guard.new_challenge(1, "register_pin")
    opts = json.loads(passkeys.registration_options(1, "Albrecht", c.id, "2468"))
    cred = soft_device.create(to_create_options(opts), ORIGIN)
    with pytest.raises(InvalidChallenge):
        passkeys.verify_registration(1, "unknown", to_json_credential(cred))


def test_start_updates_sign_count(passkeys, store, registered_soft_device):
    for expected in (1, 2):
        ch, aopts = passkeys.authentication_options(1)
        a = registered_soft_device.get(to_get_options(json.loads(aopts)), ORIGIN)
        passkeys.verify_start(1, ch.id, to_json_credential(a))
        assert store.passkeys_for_device(1)[0].sign_count == expected


def test_authentication_options_allow_any_passkey(passkeys, store, clock):
    ch, aopts = passkeys.authentication_options(1)
    opts = json.loads(aopts)
    assert base64url_to_bytes(opts["challenge"]) == ch.nonce
    assert ch.expires_at == datetime(2026, 12, 6, 16, 1, 0, tzinfo=UTC)
    assert store.consume_challenge(ch.id, 1, "start", clock.now()) == ch.nonce
    assert opts["rpId"] == "sauna.jb23.myds.me"
    assert opts["allowCredentials"] == []
    assert opts["userVerification"] == "required"


def test_failed_assertion_burns_challenge(passkeys, registered_soft_device):
    ch, aopts = passkeys.authentication_options(1)
    bad = registered_soft_device.get(to_get_options(json.loads(aopts)), "https://evil.example")
    with pytest.raises(PasskeyInvalid):
        passkeys.verify_start(1, ch.id, to_json_credential(bad))
    good = registered_soft_device.get(to_get_options(json.loads(aopts)), ORIGIN)
    with pytest.raises(InvalidChallenge):
        passkeys.verify_start(1, ch.id, to_json_credential(good))


def test_unknown_passkey_rejected(passkeys, registered_soft_device):
    stranger = UVSoftWebauthnDevice()
    stranger.cred_init("sauna.jb23.myds.me", b"1")
    ch, aopts = passkeys.authentication_options(1)
    a = stranger.get(to_get_options(json.loads(aopts)), ORIGIN)
    with pytest.raises(PasskeyInvalid):
        passkeys.verify_start(1, ch.id, to_json_credential(a))


def test_passkey_of_revoked_device_rejected(passkeys, store, registered_soft_device):
    store.revoke_device(1)
    ch, aopts = passkeys.authentication_options(1)
    a = registered_soft_device.get(to_get_options(json.loads(aopts)), ORIGIN)
    with pytest.raises(PasskeyInvalid):
        passkeys.verify_start(1, ch.id, to_json_credential(a))


def test_malformed_credential_rejected(passkeys):
    ch, _ = passkeys.authentication_options(1)
    with pytest.raises(PasskeyInvalid):
        passkeys.verify_start(1, ch.id, "not json")


def test_passkey_invalid_is_start_denied():
    assert issubclass(PasskeyInvalid, StartDenied)


def test_pin_challenge_cannot_complete_registration(passkeys, guard, soft_device, store):
    # a register_pin challenge never went through the PIN check in registration_options
    c = guard.new_challenge(1, "register_pin")
    opts = {
        "rp": {"id": "sauna.jb23.myds.me", "name": "Sauna"},
        "user": {"id": "MQ", "name": "x", "displayName": "x"},
        "challenge": bytes_to_base64url(c.nonce),
        "pubKeyCredParams": [{"type": "public-key", "alg": -7}],
    }
    cred = soft_device.create(to_create_options(opts), ORIGIN)
    with pytest.raises(InvalidChallenge):
        passkeys.verify_registration(1, c.id, to_json_credential(cred))
    assert store.passkeys_for_device(1) == []


def test_webauthn_challenge_cannot_serve_as_pin_challenge(passkeys, guard):
    c = guard.new_challenge(1, "register_pin")
    opts = json.loads(passkeys.registration_options(1, "Albrecht", c.id, "2468"))
    with pytest.raises(InvalidChallenge):
        passkeys.registration_options(1, "Albrecht", opts["challenge_id"], "2468")


class CopiedCredentialDevice(UVSoftWebauthnDevice):
    """An authenticator that registers someone else's credential_id under its own key."""

    def __init__(self, credential_id: bytes):
        super().__init__()
        self._copied_id = credential_id

    def cred_init(self, rp_id, user_handle):
        super().cred_init(rp_id, user_handle)
        self.credential_id = self._copied_id


@pytest.mark.parametrize("revoke_victim", [False, True])
def test_duplicate_credential_id_rejected(
    passkeys, guard, store, clock, registered_soft_device, revoke_victim
):
    victim_id = registered_soft_device.credential_id
    attacker_device = store.create_device("iPad", "Fremd", "hash-2", clock.now())  # device 2
    if revoke_victim:
        store.revoke_device(1)
    attacker = CopiedCredentialDevice(victim_id)
    with pytest.raises(PasskeyInvalid):
        register(passkeys, guard, attacker, device_id=attacker_device)
    assert store.passkeys_for_device(attacker_device) == []
    assert [p.credential_id for p in store.passkeys_for_device(1)] == [victim_id]


def test_duplicate_check_happens_before_insert(
    passkeys, guard, store, clock, registered_soft_device, monkeypatch
):
    """The application-level check is the primary guard, independent of the unique index."""
    attacker_device = store.create_device("iPad", "Fremd", "hash-2", clock.now())

    def must_not_insert(*_):
        raise AssertionError("add_passkey called for a duplicate credential id")

    monkeypatch.setattr(store, "add_passkey", must_not_insert)
    with pytest.raises(PasskeyInvalid):
        register(
            passkeys, guard, CopiedCredentialDevice(registered_soft_device.credential_id),
            device_id=attacker_device,
        )
