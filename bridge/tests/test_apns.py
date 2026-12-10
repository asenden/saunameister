import asyncio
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
    tok,
)

TOK = tok("tok")


async def test_apns_headers_and_jwt(apns, mock_apns, ec_public_key):
    await apns.send(TOK, {"aps": {}}, push_type="liveactivity", priority=5)
    req = mock_apns.calls.last.request
    assert req.url.host == "api.sandbox.push.apple.com" and req.url.path == f"/3/device/{TOK}"
    assert req.headers["apns-topic"] == "de.jb23.sauna.push-type.liveactivity" and req.headers["apns-priority"] == "5"
    claims = jwt.decode(req.headers["authorization"].split()[1], ec_public_key, algorithms=["ES256"])
    assert claims["iss"] == "QTL44NY26P"


async def test_jwt_header_kid_and_iat(apns, mock_apns, clock):
    await apns.send(TOK, {"aps": {}}, push_type="alert", priority=10)
    token = mock_apns.calls.last.request.headers["authorization"].split()[1]
    header = jwt.get_unverified_header(token)
    assert header["alg"] == "ES256" and header["kid"] == APNS_KEY_ID
    claims = jwt.decode(token, options={"verify_signature": False})
    assert claims["iat"] == int(clock.now().timestamp())


async def test_alert_and_background_use_bundle_topic(apns, mock_apns):
    res = await apns.send(TOK, {"aps": {}}, push_type="alert", priority=10)
    assert res == ApnsResult(200, None)
    req = mock_apns.calls.last.request
    assert req.headers["apns-topic"] == "de.jb23.sauna"
    assert req.headers["apns-push-type"] == "alert" and req.headers["apns-priority"] == "10"
    await apns.send(TOK, {"aps": {"content-available": 1}}, push_type="background", priority=5)
    req = mock_apns.calls.last.request
    assert req.headers["apns-topic"] == "de.jb23.sauna"
    assert req.headers["apns-push-type"] == "background"


async def test_production_host(apns_settings, clock, mock_apns):
    client = ApnsClient(dataclasses.replace(apns_settings, apns_env="production"), clock)
    try:
        await client.send(TOK, {"aps": {}}, push_type="alert", priority=10)
    finally:
        await client.aclose()
    assert mock_apns.calls.last.request.url.host == "api.push.apple.com"


async def test_jwt_reused_for_50_minutes(apns, mock_apns, clock, apns_key_file):
    def bearer():
        return mock_apns.calls.last.request.headers["authorization"]

    await apns.send(TOK, {"aps": {}}, push_type="alert", priority=10)
    first = bearer()
    apns_key_file.unlink()  # key is loaded once; later signing must not need the file
    clock.advance(49 * 60)
    await apns.send(TOK, {"aps": {}}, push_type="alert", priority=10)
    assert bearer() == first
    clock.advance(2 * 60)
    await apns.send(TOK, {"aps": {}}, push_type="alert", priority=10)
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
            res = await client.send(TOK, {"aps": {}}, push_type="alert", priority=10)
        finally:
            await client.aclose()
        assert res == ApnsResult(0, "disabled")
    assert not mock_apns.calls


async def test_non_200_returns_reason_and_logs(apns, mock_apns, caplog):
    mock_apns.routes["apns"].mock(
        return_value=httpx.Response(400, json={"reason": "BadDeviceToken"})
    )
    with caplog.at_level(logging.WARNING, logger="sauna_bridge.notify"):
        res = await apns.send(TOK, {"aps": {}}, push_type="alert", priority=10)
    assert res == ApnsResult(400, "BadDeviceToken")
    assert any(r.name == "sauna_bridge.notify" for r in caplog.records)


async def test_non_json_error_body_does_not_raise(apns, mock_apns):
    mock_apns.routes["apns"].mock(return_value=httpx.Response(500, text="oops"))
    res = await apns.send(TOK, {"aps": {}}, push_type="alert", priority=10)
    assert res.status == 500


async def test_network_error_does_not_raise(apns, mock_apns, caplog):
    mock_apns.routes["apns"].mock(side_effect=httpx.ConnectError("boom"))
    with caplog.at_level(logging.WARNING, logger="sauna_bridge.notify"):
        res = await apns.send(TOK, {"aps": {}}, push_type="alert", priority=10)
    assert res.status == 0 and res.reason != "disabled"
    assert any(r.name == "sauna_bridge.notify" for r in caplog.records)


async def test_timeout_does_not_raise(apns, mock_apns):
    mock_apns.routes["apns"].mock(side_effect=httpx.ReadTimeout("slow"))
    res = await apns.send(TOK, {"aps": {}}, push_type="alert", priority=10)
    assert res.status == 0


async def test_owned_client_uses_10s_timeout(apns_settings, clock):
    client = ApnsClient(apns_settings, clock)
    try:
        assert client._http.timeout == httpx.Timeout(10.0)
    finally:
        await client.aclose()


async def test_malformed_token_is_refused_without_http_call(apns, mock_apns, caplog):
    bad = ["../../x", "tok", "ab" * 15, "a" * 201, "zz" * 32, "ab" * 32 + "\n", TOK + "/x"]
    with caplog.at_level(logging.WARNING, logger="sauna_bridge.notify"):
        for token in bad:
            res = await apns.send(token, {"aps": {}}, push_type="alert", priority=10)
            assert res == ApnsResult(0, "invalid_token")
    assert not mock_apns.calls
    assert any(r.name == "sauna_bridge.notify" for r in caplog.records)
    for token in ("aB" * 16, "f" * 200):
        assert (await apns.send(token, {"aps": {}}, push_type="alert", priority=10)).status == 200


async def test_send_that_never_returns_gives_up(apns, mock_apns, monkeypatch, caplog):
    # httpcore's HTTP/2 can wait forever without its own timeouts firing (seen on the NAS
    # with concurrent sends on a fresh connection): send must still come back
    monkeypatch.setattr("sauna_bridge.notify.apns.SEND_DEADLINE_SECONDS", 0.05)
    forever = asyncio.Event()

    async def hang(request):
        await forever.wait()

    mock_apns.routes["apns"].mock(side_effect=hang)
    with caplog.at_level(logging.WARNING, logger="sauna_bridge.notify"):
        res = await asyncio.wait_for(
            apns.send(TOK, {"aps": {}}, push_type="background", priority=5), 2
        )
    assert res == ApnsResult(0, "network_error")
    assert any("gave up" in r.getMessage() for r in caplog.records)


async def test_concurrent_sends_go_out_one_at_a_time(apns, mock_apns):
    in_flight = peak = 0

    async def slow(request):
        nonlocal in_flight, peak
        in_flight += 1
        peak = max(peak, in_flight)
        await asyncio.sleep(0.01)
        in_flight -= 1
        return httpx.Response(200)

    mock_apns.routes["apns"].mock(side_effect=slow)
    results = await asyncio.gather(
        *(apns.send(TOK, {"aps": {}}, push_type="background", priority=5) for _ in range(3))
    )
    assert [r.status for r in results] == [200, 200, 200]
    assert peak == 1
