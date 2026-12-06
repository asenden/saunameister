"""Passkeys (WebAuthn): registration with PIN, start verification, AASA.

Every WebAuthn challenge is the nonce of a one-time StartGuard challenge, so
each ceremony is single-use and bound to the requesting device.
"""

import json
import sqlite3

from webauthn import (
    generate_authentication_options,
    generate_registration_options,
    options_to_json,
    verify_authentication_response,
    verify_registration_response,
)
from webauthn.helpers import parse_authentication_credential_json
from webauthn.helpers.exceptions import WebAuthnException
from webauthn.helpers.structs import (
    AuthenticatorSelectionCriteria,
    PublicKeyCredentialDescriptor,
    ResidentKeyRequirement,
    UserVerificationRequirement,
)

from sauna_bridge.auth.start_guard import Challenge, StartDenied, StartGuard
from sauna_bridge.config import Settings
from sauna_bridge.store import Store

RP_NAME = "Sauna"


class PasskeyInvalid(StartDenied):
    pass


class PasskeyService:
    def __init__(self, store: Store, guard: StartGuard, settings: Settings) -> None:
        self._store = store
        self._guard = guard
        self._rp_id = settings.public_domain
        self._origin = f"https://{settings.public_domain}"

    def registration_options(
        self, device_id: int, user_name: str, challenge_id: str, pin: str
    ) -> str:
        self._guard.check_pin(device_id, challenge_id, pin, purpose="register_pin")
        challenge = self._guard.new_challenge(device_id, "register_webauthn")
        options = generate_registration_options(
            rp_id=self._rp_id,
            rp_name=RP_NAME,
            user_id=str(device_id).encode(),
            user_name=user_name,
            user_display_name=user_name,
            challenge=challenge.nonce,
            authenticator_selection=AuthenticatorSelectionCriteria(
                resident_key=ResidentKeyRequirement.REQUIRED,
                user_verification=UserVerificationRequirement.REQUIRED,
            ),
            exclude_credentials=[
                PublicKeyCredentialDescriptor(id=p.credential_id)
                for p in self._store.passkeys_for_device(device_id)
            ],
        )
        data = json.loads(options_to_json(options))
        data["challenge_id"] = challenge.id
        return json.dumps(data)

    def verify_registration(self, device_id: int, challenge_id: str, credential_json: str) -> int:
        expected_challenge = self._guard.consume(device_id, challenge_id, "register_webauthn")
        try:
            verified = verify_registration_response(
                credential=credential_json,
                expected_challenge=expected_challenge,
                expected_rp_id=self._rp_id,
                expected_origin=self._origin,
                require_user_verification=True,
            )
        except WebAuthnException as e:
            raise PasskeyInvalid(str(e)) from e
        # primary guard: a credential id copied from another (even revoked) device is refused
        if self._store.credential_id_registered(verified.credential_id):
            raise PasskeyInvalid("credential id already registered")
        try:
            return self._store.add_passkey(
                device_id,
                verified.credential_id,
                verified.credential_public_key,
                verified.sign_count,
            )
        except sqlite3.IntegrityError as e:
            # backstop for a concurrent duplicate: the unique index refuses it
            raise PasskeyInvalid("credential id already registered") from e

    def authentication_options(self, device_id: int) -> tuple[Challenge, str]:
        challenge = self._guard.new_challenge(device_id, "start")
        options = generate_authentication_options(
            rp_id=self._rp_id,
            challenge=challenge.nonce,
            user_verification=UserVerificationRequirement.REQUIRED,
        )
        return challenge, options_to_json(options)

    def verify_start(self, device_id: int, challenge_id: str, credential_json: str) -> int:
        # consume first, so a failed assertion still burns the challenge
        expected_challenge = self._guard.consume(device_id, challenge_id, "start")
        try:
            credential = parse_authentication_credential_json(credential_json)
            passkey = self._store.passkey_by_credential_id(credential.raw_id)
            if passkey is None:
                raise PasskeyInvalid("unknown or revoked passkey")
            verified = verify_authentication_response(
                credential=credential,
                expected_challenge=expected_challenge,
                expected_rp_id=self._rp_id,
                expected_origin=self._origin,
                credential_public_key=passkey.public_key,
                credential_current_sign_count=passkey.sign_count,
                require_user_verification=True,
            )
        except WebAuthnException as e:
            raise PasskeyInvalid(str(e)) from e
        self._store.update_sign_count(passkey.id, verified.new_sign_count)
        return passkey.id


def apple_app_site_association(settings: Settings) -> dict:
    return {"webcredentials": {"apps": [f"{settings.apple_team_id}.{settings.app_bundle_id}"]}}
