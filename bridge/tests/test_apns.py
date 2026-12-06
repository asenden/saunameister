import dataclasses
import logging

import httpx
import jwt

from sauna_bridge.notify.apns import ApnsClient, ApnsResult
from tests.apns_fixtures import (  # noqa: F401
    APNS_KEY_ID,
    apns,
    apns_key_file,
    apns_settings,
    clock,
    ec_private_key,
    ec_public_key,
    mock_apns,
)


async def test_apns_headers_and_jwt(apns, mock_apns, ec_public_key):
    await apns.send("tok", {"aps": {}}, push_type="liveactivity", priority=5)
    req = mock_apns.calls.last.request
    assert req.url.host == "api.sandbox.push.apple.com" and req.url.path == "/3/device/tok"
    assert req.headers["apns-topic"] == "de.jb23.sauna.push-type.liveactivity" and req.headers["apns-priority"] == "5"
    claims = jwt.decode(req.headers["authorization"].split()[1], ec_public_key, algorithms=["ES256"])
    assert claims["iss"] == "QTL44NY26P"


async def test_jwt_header_kid_and_iat(apns, mock_apns, clock):
    await apns.send("tok", {"aps": {}}, push_type="alert", priority=10)
    token = mock_apns.calls.last.request.headers["authorization"].split()[1]
    header = jwt.get_unverified_header(token)
    assert header["alg"] == "ES256" and header["kid"] == APNS_KEY_ID
    claims = jwt.decode(token, options={"verify_signature": False})
    assert claims["iat"] == int(clock.now().timestamp())


async def test_alert_and_background_use_bundle_topic(apns, mock_apns):
    res = await apns.send("tok", {"aps": {}}, push_type="alert", priority=10)
    assert res == ApnsResult(200, None)
    req = mock_apns.calls.last.request
    assert req.headers["apns-topic"] == "de.jb23.sauna"
    assert req.headers["apns-push-type"] == "alert" and req.headers["apns-priority"] == "10"
    await apns.send("tok", {"aps": {"content-available": 1}}, push_type="background", priority=5)
    req = mock_apns.calls.last.request
    assert req.headers["apns-topic"] == "de.jb23.sauna"
    assert req.headers["apns-push-type"] == "background"


async def test_production_host(apns_settings, clock, mock_apns):
    client = ApnsClient(dataclasses.replace(apns_settings, apns_env="production"), clock)
    try:
        await client.send("tok", {"aps": {}}, push_type="alert", priority=10)
    finally:
        await client.aclose()
    assert mock_apns.calls.last.request.url.host == "api.push.apple.com"


async def test_jwt_reused_for_50_minutes(apns, mock_apns, clock, apns_key_file):
    def bearer():
        return mock_apns.calls.last.request.headers["authorization"]

    await apns.send("tok", {"aps": {}}, push_type="alert", priority=10)
    first = bearer()
    apns_key_file.unlink()  # key is loaded once; later signing must not need the file
    clock.advance(49 * 60)
    await apns.send("tok", {"aps": {}}, push_type="alert", priority=10)
    assert bearer() == first
    clock.advance(2 * 60)
    await apns.send("tok", {"aps": {}}, push_type="alert", priority=10)
    assert bearer() != first
    claims = jwt.decode(bearer().split()[1], options={"verify_signature": False})
    assert claims["iat"] == int(clock.now().timestamp())


async def test_disabled_without_key_makes_no_http_call(settings, clock, mock_apns):
    for s in (
        settings,
        dataclasses.replace(settings, apns_key_path="/nonexistent.p8"),
        dataclasses.replace(settings, apns_key_id="KEY"),
    ):
        client = ApnsClient(s, clock)
        try:
            res = await client.send("tok", {"aps": {}}, push_type="alert", priority=10)
        finally:
            await client.aclose()
        assert res == ApnsResult(0, "disabled")
    assert not mock_apns.calls


async def test_non_200_returns_reason_and_logs(apns, mock_apns, caplog):
    mock_apns.routes["apns"].mock(
        return_value=httpx.Response(400, json={"reason": "BadDeviceToken"})
    )
    with caplog.at_level(logging.WARNING, logger="sauna_bridge.notify"):
        res = await apns.send("tok", {"aps": {}}, push_type="alert", priority=10)
    assert res == ApnsResult(400, "BadDeviceToken")
    assert any(r.name == "sauna_bridge.notify" for r in caplog.records)


async def test_non_json_error_body_does_not_raise(apns, mock_apns):
    mock_apns.routes["apns"].mock(return_value=httpx.Response(500, text="oops"))
    res = await apns.send("tok", {"aps": {}}, push_type="alert", priority=10)
    assert res.status == 500


async def test_network_error_does_not_raise(apns, mock_apns, caplog):
    mock_apns.routes["apns"].mock(side_effect=httpx.ConnectError("boom"))
    with caplog.at_level(logging.WARNING, logger="sauna_bridge.notify"):
        res = await apns.send("tok", {"aps": {}}, push_type="alert", priority=10)
    assert res.status == 0 and res.reason != "disabled"
    assert any(r.name == "sauna_bridge.notify" for r in caplog.records)


async def test_timeout_does_not_raise(apns, mock_apns):
    mock_apns.routes["apns"].mock(side_effect=httpx.ReadTimeout("slow"))
    res = await apns.send("tok", {"aps": {}}, push_type="alert", priority=10)
    assert res.status == 0


async def test_owned_client_uses_10s_timeout(apns_settings, clock):
    client = ApnsClient(apns_settings, clock)
    try:
        assert client._http.timeout == httpx.Timeout(10.0)
    finally:
        await client.aclose()
