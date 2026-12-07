from __future__ import annotations

import asyncio
import re
from typing import Any, Literal

import httpx
from bs4 import BeautifulSoup

from sauna_bridge.config import Settings
from sauna_bridge.klafs.models import Mode, Program, SaunaStatus
from sauna_bridge.klafs.programs import parse_programs

LOGIN_PATH = "/Account/Login"
AUTH_COOKIE = ".ASPXAUTH"
_GUID = re.compile(r"[0-9a-fA-F]{8}-(?:[0-9a-fA-F]{4}-){3}[0-9a-fA-F]{12}")
_LOCKED_MARKERS = ("sicherheitskontrolle", "security check")


_LIGHT_IDS = {"main": 1, "sunset": 3}

class KlafsError(Exception):
    pass


class KlafsAuthError(KlafsError):
    def __init__(self, kind: Literal["bad_credentials", "account_locked"]):
        super().__init__(kind)
        self.kind = kind


class KlafsUnavailable(KlafsError):
    pass


class KlafsCommandRejected(KlafsError):
    def __init__(self, message: str):
        super().__init__(message)
        self.message = message


class _NotLoggedIn(Exception):
    pass


def _login_page(page: httpx.Response) -> BeautifulSoup | None:
    """The parsed page if it is a 200 page with a login form (password field), else None."""
    if page.status_code != 200:
        return None
    doc = BeautifulSoup(page.text, "html.parser")
    for form in doc.find_all("form"):
        if form.find("input", attrs={"name": "Password"}) is not None:
            return doc
    return None


class KlafsClient:
    def __init__(self, settings: Settings, http: httpx.AsyncClient | None = None):
        self._settings = settings
        self._http = http or httpx.AsyncClient(
            base_url=settings.klafs_base_url,
            timeout=20.0,
            follow_redirects=True,
            headers={
                "X-Requested-With": "XMLHttpRequest",
                "User-Agent": "Mozilla/5.0 (sauna-bridge)",
            },
        )
        self._lock = asyncio.Lock()
        self._login_generation = 0
        self._auth_failure: KlafsAuthError | None = None
        self._sauna_id = settings.klafs_sauna_id

    @property
    def auth_failure(self) -> KlafsAuthError | None:
        return self._auth_failure

    async def aclose(self) -> None:
        await self._http.aclose()

    # --- login ---
    async def login(self) -> None:
        async with self._lock:
            await self._login_locked()

    def _logged_in(self) -> bool:
        return self._http.cookies.get(AUTH_COOKIE) is not None

    async def _login_locked(self) -> None:
        if self._auth_failure:
            raise self._auth_failure.with_traceback(None)
        try:
            self._http.cookies.clear()
            page = await self._http.get(LOGIN_PATH)
            # Only a real login form may receive the credentials: answering a maintenance
            # or error page with a POST would be misread as a (sticky) bad_credentials.
            login_page = _login_page(page)
            if login_page is None:
                raise KlafsUnavailable(
                    f"login page unavailable (HTTP {page.status_code}, no login form)"
                )
            form = {"UserName": self._settings.klafs_username,
                    "Password": self._settings.klafs_password,
                    "RememberMe": "false"}
            token = login_page.find("input", attrs={"name": "__RequestVerificationToken"})
            if token is not None and token.get("value"):
                form["__RequestVerificationToken"] = str(token["value"])
            resp = await self._http.post(LOGIN_PATH, data=form)
        except httpx.HTTPError as e:
            raise KlafsUnavailable(f"login failed: {e}") from e
        self._login_generation += 1
        if self._logged_in():
            return
        if resp.status_code >= 500:
            raise KlafsUnavailable(f"login returned {resp.status_code}")
        text = resp.text.lower()
        kind = "account_locked" if any(m in text for m in _LOCKED_MARKERS) else "bad_credentials"
        self._auth_failure = KlafsAuthError(kind)
        raise self._auth_failure.with_traceback(None)

    async def _ensure_login(self) -> None:
        if self._auth_failure:
            raise self._auth_failure.with_traceback(None)
        if self._logged_in():
            return
        async with self._lock:
            if not self._logged_in():
                await self._login_locked()

    async def _relogin(self, seen_generation: int) -> None:
        async with self._lock:
            if self._login_generation == seen_generation:  # nobody refreshed meanwhile
                await self._login_locked()

    # --- transport ---
    async def _once(self, method: str, path: str, *, json: Any, params: Any, expect_json: bool):
        try:
            resp = await self._http.request(method, path, json=json, params=params)
        except httpx.HTTPError as e:
            raise KlafsUnavailable(f"{method} {path}: {e}") from e
        if resp.status_code in (401, 403) or resp.url.path == LOGIN_PATH:
            raise _NotLoggedIn
        if resp.status_code >= 400:
            raise KlafsUnavailable(f"{method} {path} returned {resp.status_code}")
        if not expect_json:
            return resp.text
        try:
            data = resp.json()
        except ValueError as e:
            raise KlafsUnavailable(f"{method} {path}: unexpected non-JSON response") from e
        if not isinstance(data, dict):
            raise KlafsUnavailable(f"{method} {path}: unexpected JSON response")
        if data.get("LoginRequired"):
            raise _NotLoggedIn
        return data

    async def _request(
        self, method: str, path: str, *, json: Any = None, params: Any = None,
        expect_json: bool = True,
    ):
        await self._ensure_login()
        generation = self._login_generation
        try:
            return await self._once(method, path, json=json, params=params, expect_json=expect_json)
        except _NotLoggedIn:
            pass
        await self._relogin(generation)
        try:
            return await self._once(method, path, json=json, params=params, expect_json=expect_json)
        except _NotLoggedIn:
            raise KlafsUnavailable(f"{method} {path}: still not logged in after relogin") from None

    async def _command(self, name: str, payload: dict | None = None) -> None:
        body = {"id": await self._get_sauna_id(), **(payload or {})}
        data = await self._request("POST", f"/SaunaApp/{name}", json=body)
        if data.get("Success") is False:
            raise KlafsCommandRejected(str(data.get("ErrorMessage") or name))

    # --- sauna id ---
    async def _get_sauna_id(self) -> str:
        if self._sauna_id is None:
            await self.discover_sauna_id()
        assert self._sauna_id is not None
        return self._sauna_id

    async def discover_sauna_id(self) -> str:
        html = await self._request("GET", "/SaunaApp/ChangeSettings", expect_json=False)
        row = BeautifulSoup(html, "html.parser").select_one("tr.iw-sauna-webgrid-row-style")
        match = _GUID.search(str(row)) if row is not None else None
        if match is None:
            raise KlafsUnavailable("no sauna id found on ChangeSettings page")
        self._sauna_id = match.group(0)
        return self._sauna_id

    # --- reads ---
    async def get_status(self) -> SaunaStatus:
        data = await self._request(
            "GET", "/SaunaApp/GetData", params={"id": await self._get_sauna_id()}
        )
        if data.get("Success") is False:
            raise KlafsUnavailable(str(data.get("ErrorMessage") or "GetData failed"))
        try:
            return SaunaStatus.from_klafs(data)
        except (KeyError, ValueError, TypeError) as e:
            raise KlafsUnavailable(f"unexpected GetData payload: {e!r}") from e

    async def get_programs(self) -> list[Program]:
        html = await self._request("GET", "/SaunaApp", expect_json=False)
        return parse_programs(html)

    # --- commands ---
    async def start(self, scheduled: tuple[int, int] | None) -> None:
        if scheduled is None:
            await self._command(
                "StartCabin",
                {"pin": self._settings.klafs_pin, "time_selected": False,
                 "sel_hour": 0, "sel_min": 0},
            )
            return
        hours, minutes = scheduled
        await self._command("SetSelectedTime", {"time_set": True, "hours": hours, "minutes": minutes})
        await self._command(
            "StartCabin",
            {"pin": self._settings.klafs_pin, "time_selected": True,
             "sel_hour": hours, "sel_min": minutes},
        )

    async def stop(self) -> None:
        await self._command("StopCabin")

    async def set_mode(self, mode: Mode) -> None:
        await self._command("SetMode", {"selected_mode": int(mode)})

    async def set_temperature(self, t: int) -> None:
        await self._command("ChangeTemperature", {"temperature": t})

    async def set_humidity_level(self, level: int) -> None:
        await self._command("ChangeHumLevel", {"level": level})

    async def set_ir_level(self, level: int) -> None:
        await self._command("ChangeIRLevel", {"level": level})

    async def set_bathing_time(self, enabled: bool, hours: int, minutes: int) -> None:
        await self._command(
            "SetBathingTime", {"bathing_time_set": enabled, "hours": hours, "minutes": minutes}
        )

    # Lights follow the Klafs web app: on/off and brightness are separate commands. A switch
    # sends brightness 0 ("unchanged"); a brightness change sends switch_on_off False.
    async def switch_light(self, which: Literal["main", "sunset"], on: bool) -> None:
        await self._command(
            "LightChange",
            {"light_id": _LIGHT_IDS[which], "on_off": on, "brightness": 0, "color": 0,
             "switch_on_off": True},
        )

    async def set_light_brightness(
        self, which: Literal["main", "sunset"], on: bool, brightness: int
    ) -> None:
        await self._command(
            "LightChange",
            {"light_id": _LIGHT_IDS[which], "on_off": on, "brightness": brightness, "color": 0,
             "switch_on_off": False},
        )

    async def select_program(self, p: Program) -> None:
        if (await self.get_status()).mode is not p.mode:
            await self.set_mode(p.mode)
        await self._command(
            "FavoriteSelected",
            {"temp": p.temperature, "hum_level": p.hum_level, "ir_level": p.ir_level},
        )

    async def add_program(self, name: str, s: SaunaStatus) -> None:
        await self._command(
            "AddFavorite",
            {
                "name": name,
                "description": "",
                "mode": int(s.mode),
                "temperature": s.target_temperature,
                "ir_level": s.ir_level,
                "hum_level": s.hum_level,
                "bathing_time_set": s.bathing_time_set,
                "bathing_hours": s.bathing_hours,
                "bathing_minutes": s.bathing_minutes,
                "have_light": True,
                "light_on": s.light.on,
                "light_brightness": s.light.brightness,
                "have_colorlight": False,
                "colorlight_on": False,
                "color": 0,
                "colorlight_brightness": 0,
                "have_sunset": True,
                "sunset_on": s.sunset.on,
                "sunset_brightness": s.sunset.brightness,
            },
        )

    async def rename_program(self, program_id: str, name: str) -> None:
        await self._command("ChangeFavorite", {"favorite_id": program_id, "name": name})

    async def delete_program(self, program_id: str) -> None:
        await self._command("DeleteFavorite", {"favorite_id": program_id})
