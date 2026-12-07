import httpx
import pytest

from sauna_bridge.klafs.client import (
    KlafsAuthError,
    KlafsCommandRejected,
    KlafsUnavailable,
)
from sauna_bridge.klafs.models import Mode
from tests.klafs_mock import SAUNA_ID


async def test_login_sets_cookie_and_get_status(client, mock_klafs, fixtures_dir):
    mock_klafs.login_ok()
    mock_klafs.getdata(fixtures_dir / "getdata_off.json")
    s = await client.get_status()
    assert s.current_temperature == 46
    assert mock_klafs.login_posts == 1


async def test_bad_credentials_is_sticky(client, mock_klafs):
    mock_klafs.login_fails(body="Ungültige Anmeldung")
    with pytest.raises(KlafsAuthError) as e:
        await client.get_status()
    assert e.value.kind == "bad_credentials"
    assert client.auth_failure is e.value
    with pytest.raises(KlafsAuthError):
        await client.stop()
    assert mock_klafs.login_posts == 1


async def test_account_locked_detected(client, mock_klafs):
    mock_klafs.login_fails(body="... Sicherheitskontrolle ...")
    with pytest.raises(KlafsAuthError) as e:
        await client.get_status()
    assert e.value.kind == "account_locked"


async def test_relogin_once_on_login_required(client, mock_klafs, fixtures_dir):
    mock_klafs.login_ok()
    mock_klafs.getdata_sequence(
        [{"LoginRequired": True, "Success": False}, fixtures_dir / "getdata_off.json"]
    )
    await client.get_status()
    assert mock_klafs.login_posts == 2  # erster Login + genau ein erneuter


async def test_relogin_on_redirect_to_login_page(client, mock_klafs, fixtures_dir):
    mock_klafs.login_ok()
    mock_klafs.getdata_redirects_to_login_then(fixtures_dir / "getdata_off.json")
    await client.get_status()
    assert mock_klafs.login_posts == 2


async def test_second_login_required_raises_unavailable(client, mock_klafs):
    mock_klafs.login_ok()
    mock_klafs.getdata_sequence([{"LoginRequired": True}] * 3)
    with pytest.raises(KlafsUnavailable):
        await client.get_status()


async def test_concurrent_requests_login_once(client, mock_klafs, fixtures_dir):
    import asyncio

    mock_klafs.login_ok()
    mock_klafs.getdata_sequence([fixtures_dir / "getdata_off.json"] * 2)
    await asyncio.gather(client.get_status(), client.get_status())
    assert mock_klafs.login_posts == 1


@pytest.mark.parametrize(
    "call,endpoint,body",
    [
        (
            lambda c: c.start(None),
            "StartCabin",
            {"pin": "2468", "time_selected": False, "sel_hour": 0, "sel_min": 0},
        ),
        (lambda c: c.stop(), "StopCabin", {}),
        (lambda c: c.set_mode(Mode.INFRARED), "SetMode", {"selected_mode": 3}),
        (lambda c: c.set_temperature(85), "ChangeTemperature", {"temperature": 85}),
        (lambda c: c.set_humidity_level(6), "ChangeHumLevel", {"level": 6}),
        (lambda c: c.set_ir_level(7), "ChangeIRLevel", {"level": 7}),
        (
            lambda c: c.set_bathing_time(True, 1, 30),
            "SetBathingTime",
            {"bathing_time_set": True, "hours": 1, "minutes": 30},
        ),
        (
            lambda c: c.switch_light("sunset", True),
            "LightChange",
            {"light_id": 3, "on_off": True, "brightness": 0, "color": 0, "switch_on_off": True},
        ),
        (
            lambda c: c.set_light_brightness("main", True, 4),
            "LightChange",
            {"light_id": 1, "on_off": True, "brightness": 4, "color": 0, "switch_on_off": False},
        ),
        (
            lambda c: c.rename_program("abc", "Neu"),
            "ChangeFavorite",
            {"favorite_id": "abc", "name": "Neu"},
        ),
        (lambda c: c.delete_program("abc"), "DeleteFavorite", {"favorite_id": "abc"}),
    ],
)
async def test_command_payloads(client, mock_klafs, call, endpoint, body):
    mock_klafs.login_ok()
    mock_klafs.command_ok(endpoint)
    await call(client)
    assert mock_klafs.last_json(endpoint) == {"id": SAUNA_ID, **body}


async def test_scheduled_start_sets_time_first(client, mock_klafs):
    mock_klafs.login_ok()
    mock_klafs.command_ok("SetSelectedTime")
    mock_klafs.command_ok("StartCabin")
    await client.start((18, 30))
    assert mock_klafs.call_order() == ["SetSelectedTime", "StartCabin"]
    assert mock_klafs.last_json("SetSelectedTime")["time_set"] is True
    assert mock_klafs.last_json("StartCabin")["time_selected"] is True


async def test_command_rejected(client, mock_klafs):
    mock_klafs.login_ok()
    mock_klafs.command_json("ChangeTemperature", {"Success": False, "ErrorMessage": "Wert ungültig"})
    with pytest.raises(KlafsCommandRejected, match="Wert ungültig"):
        await client.set_temperature(85)


async def test_server_error_is_unavailable(client, mock_klafs):
    mock_klafs.login_ok()
    mock_klafs.command_status("StopCabin", 500)
    with pytest.raises(KlafsUnavailable):
        await client.stop()


async def test_discover_sauna_id(client_without_id, mock_klafs, fixtures_dir):
    mock_klafs.login_ok()
    mock_klafs.page("/SaunaApp/ChangeSettings", fixtures_dir / "change_settings.html")
    assert await client_without_id.discover_sauna_id() == SAUNA_ID


async def test_get_programs(client, mock_klafs, fixtures_dir):
    mock_klafs.login_ok()
    mock_klafs.page("/SaunaApp", fixtures_dir / "saunaapp.html")
    programs = await client.get_programs()
    assert len(programs) == 21


async def test_select_program_sets_mode_first_when_different(client, mock_klafs, fixtures_dir):
    mock_klafs.login_ok()
    mock_klafs.getdata(fixtures_dir / "getdata_off.json")  # mode SAUNA
    mock_klafs.command_ok("SetMode")
    mock_klafs.command_ok("FavoriteSelected")
    from sauna_bridge.klafs.models import Program

    p = Program("x", "IR", Mode.INFRARED, 45, 0, 5, False)
    await client.select_program(p)
    assert mock_klafs.call_order() == ["GetData", "SetMode", "FavoriteSelected"]
    assert mock_klafs.last_json("FavoriteSelected") == {
        "id": SAUNA_ID,
        "temp": 45,
        "hum_level": 0,
        "ir_level": 5,
    }


async def test_add_program_payload(client, mock_klafs, fixtures_dir):
    import json

    from sauna_bridge.klafs.models import SaunaStatus

    mock_klafs.login_ok()
    mock_klafs.command_ok("AddFavorite")
    s = SaunaStatus.from_klafs(json.loads((fixtures_dir / "getdata_off.json").read_text()))
    await client.add_program("Mein", s)
    body = mock_klafs.last_json("AddFavorite")
    assert body["name"] == "Mein"
    assert body["description"] == ""
    assert body["mode"] == 1
    assert body["temperature"] == 80
    assert body["have_light"] is True and body["have_colorlight"] is False
    assert body["have_sunset"] is True and body["color"] == 0
    assert body["sunset_brightness"] == 3


async def test_sticky_auth_failure_traceback_does_not_grow(client, mock_klafs):
    def depth(exc: BaseException) -> int:
        n, tb = 0, exc.__traceback__
        while tb is not None:
            n, tb = n + 1, tb.tb_next
        return n

    mock_klafs.login_fails(body="Ungültige Anmeldung")
    with pytest.raises(KlafsAuthError) as first:
        await client.get_status()
    with pytest.raises(KlafsAuthError) as second:
        await client.stop()
    baseline = depth(second.value)
    for _ in range(20):
        with pytest.raises(KlafsAuthError) as e:
            await client.get_status()
    assert e.value is first.value
    assert depth(e.value) <= baseline
    assert mock_klafs.login_posts == 1


MAINTENANCE = (
    "<html><head><title>Wartung</title></head><body><h1>Wartungsarbeiten</h1>"
    "<p>Die KLAFS Sauna App ist in Kürze wieder erreichbar.</p></body></html>"
)


@pytest.mark.parametrize(
    "page",
    [
        httpx.Response(200, text=MAINTENANCE, headers={"content-type": "text/html"}),
        httpx.Response(503, text="Service Unavailable"),
        httpx.Response(200, text="<form><input name='UserName'></form>"),  # no password field
    ],
    ids=["maintenance-200", "status-503", "no-password-field"],
)
async def test_no_login_post_without_real_login_form(
    client, mock_klafs, fixtures_dir, page
):
    mock_klafs.login_ok()
    mock_klafs.login_page(page)
    with pytest.raises(KlafsUnavailable):
        await client.get_status()
    assert mock_klafs.login_posts == 0
    assert client.auth_failure is None  # not sticky: the next poll may try again
    # once Klafs serves the login form again, the normal login works
    mock_klafs.login_page(
        httpx.Response(
            200,
            text=(fixtures_dir / "login_page.html").read_text(),
            headers={"content-type": "text/html"},
        )
    )
    mock_klafs.getdata(fixtures_dir / "getdata_off.json")
    assert (await client.get_status()).current_temperature == 46
    assert mock_klafs.login_posts == 1


async def test_login_posts_credentials_from_real_form(client, mock_klafs, fixtures_dir):
    posted = []

    def handler(request):
        posted.append(dict(httpx.QueryParams(request.content.decode())))
        mock_klafs.login_posts += 1
        return httpx.Response(
            302, headers={"Location": "/SaunaApp", "Set-Cookie": ".ASPXAUTH=abc; Path=/"}
        )

    mock_klafs.login_ok()
    mock_klafs.router.post("/Account/Login").mock(side_effect=handler)
    mock_klafs.getdata(fixtures_dir / "getdata_off.json")
    await client.get_status()
    assert posted == [{"UserName": "test-user", "Password": "test-password", "RememberMe": "false"}]


@pytest.mark.parametrize(
    "override",
    [
        {"showRemainingBathingTime": True, "remainingBathingHours": None},  # None * 60
        {"currentTemperature": "46"},  # str > int
    ],
)
async def test_malformed_status_payload_is_unavailable(client, mock_klafs, fixtures_dir, override):
    import json

    data = json.loads((fixtures_dir / "getdata_off.json").read_text())
    data.update(override)
    mock_klafs.login_ok()
    mock_klafs.getdata(data)
    with pytest.raises(KlafsUnavailable, match="unexpected GetData payload"):
        await client.get_status()
