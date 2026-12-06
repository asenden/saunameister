"""Bridge between py_webauthn's JSON (base64url strings) and soft_webauthn (raw bytes)."""

import json
from typing import Any

from cryptography.hazmat.primitives import hashes
from cryptography.hazmat.primitives.asymmetric import ec
from fido2 import cbor
from fido2.utils import sha256
from soft_webauthn import SoftWebauthnDevice
from webauthn.helpers import base64url_to_bytes, bytes_to_base64url

_FLAGS_OFFSET = 32  # authenticator data: rpIdHash (32 bytes), then the flags byte
_FLAG_UV = 0x04


class UVSoftWebauthnDevice(SoftWebauthnDevice):
    """SoftWebauthnDevice that also reports user verification (like Face ID).

    soft_webauthn only sets the user-present flag; the bridge requires UV.
    """

    def create(self, options: dict[str, Any], origin: str) -> dict[str, Any]:
        cred = super().create(options, origin)
        att = cbor.decode(cred["response"]["attestationObject"])
        att["authData"] = _with_uv(att["authData"])
        cred["response"]["attestationObject"] = cbor.encode(att)
        return cred

    def get(self, options: dict[str, Any], origin: str) -> dict[str, Any]:
        assertion = super().get(options, origin)
        resp = assertion["response"]
        auth_data = _with_uv(resp["authenticatorData"])
        resp["authenticatorData"] = auth_data
        resp["signature"] = self.private_key.sign(
            auth_data + sha256(resp["clientDataJSON"]), ec.ECDSA(hashes.SHA256())
        )
        return assertion


def _with_uv(auth_data: bytes) -> bytes:
    data = bytearray(auth_data)
    data[_FLAGS_OFFSET] |= _FLAG_UV
    return bytes(data)


def to_create_options(opts: dict[str, Any]) -> dict[str, Any]:
    public_key = {k: v for k, v in opts.items() if k != "challenge_id"}
    public_key["challenge"] = base64url_to_bytes(opts["challenge"])
    public_key["user"] = {**opts["user"], "id": base64url_to_bytes(opts["user"]["id"])}
    return {"publicKey": public_key}


def to_get_options(opts: dict[str, Any]) -> dict[str, Any]:
    return {"publicKey": {**opts, "challenge": base64url_to_bytes(opts["challenge"])}}


def to_json_credential(cred: dict[str, Any]) -> str:
    raw_id = bytes_to_base64url(cred["rawId"])
    return json.dumps(
        {
            "id": raw_id,
            "rawId": raw_id,
            "response": {
                k: bytes_to_base64url(v) for k, v in cred["response"].items() if v is not None
            },
            "type": cred["type"],
            "clientExtensionResults": {},
        }
    )
