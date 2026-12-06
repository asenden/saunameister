"""respx-based fake of the Klafs cloud for client tests."""

import json
from pathlib import Path

import httpx
import respx

SAUNA_ID = "b22373b0-bcd2-4a3a-a1de-f47074499eeb"


def _load(item) -> dict:
    if isinstance(item, Path):
        return json.loads(item.read_text())
    return item


class KlafsMock:
    def __init__(self, router: respx.MockRouter, fixtures_dir: Path):
        self.router = router
        self.fixtures_dir = fixtures_dir
        self.login_posts = 0
        self.requests: list[httpx.Request] = []
        router.get("/Account/Login").mock(
            return_value=httpx.Response(
                200,
                text=(fixtures_dir / "login_page.html").read_text(),
                headers={"content-type": "text/html"},
            )
        )

    def login_page(self, response: httpx.Response) -> None:
        """Replaces what GET /Account/Login serves (e.g. a maintenance page)."""
        self.router.get("/Account/Login").mock(return_value=response)

    def _record(self, request: httpx.Request) -> None:
        self.requests.append(request)

    # --- login ---
    def login_ok(self) -> None:
        def handler(request: httpx.Request) -> httpx.Response:
            self.login_posts += 1
            return httpx.Response(
                302,
                headers={"Location": "/SaunaApp", "Set-Cookie": ".ASPXAUTH=abc; Path=/"},
            )

        self.router.post("/Account/Login").mock(side_effect=handler)
        self.router.get("/SaunaApp", name="saunaapp_home").mock(
            return_value=httpx.Response(200, text="<html></html>")
        )

    def login_fails(self, body: str) -> None:
        def handler(request: httpx.Request) -> httpx.Response:
            self.login_posts += 1
            return httpx.Response(200, text=body, headers={"content-type": "text/html"})

        self.router.post("/Account/Login").mock(side_effect=handler)

    # --- status ---
    def getdata(self, item) -> None:
        self.getdata_sequence([item])

    def getdata_sequence(self, items: list) -> None:
        pending = list(items)

        def handler(request: httpx.Request) -> httpx.Response:
            self._record(request)
            item = pending.pop(0)
            if isinstance(item, httpx.Response):
                return item
            return httpx.Response(200, json=_load(item))

        self.router.get("/SaunaApp/GetData").mock(side_effect=handler)

    def getdata_redirects_to_login_then(self, item) -> None:
        self.getdata_sequence(
            [
                httpx.Response(302, headers={"Location": "/Account/Login?ReturnUrl=%2FSaunaApp"}),
                item,
            ]
        )

    # --- commands ---
    def command_json(self, endpoint: str, payload: dict) -> None:
        def handler(request: httpx.Request) -> httpx.Response:
            self._record(request)
            return httpx.Response(200, json=payload)

        self.router.post(f"/SaunaApp/{endpoint}").mock(side_effect=handler)

    def command_ok(self, endpoint: str) -> None:
        self.command_json(endpoint, {"Success": True, "LoginRequired": False})

    def command_status(self, endpoint: str, status: int) -> None:
        def handler(request: httpx.Request) -> httpx.Response:
            self._record(request)
            return httpx.Response(status)

        self.router.post(f"/SaunaApp/{endpoint}").mock(side_effect=handler)

    def page(self, path: str, file: Path) -> None:
        def handler(request: httpx.Request) -> httpx.Response:
            self._record(request)
            return httpx.Response(
                200, text=file.read_text(), headers={"content-type": "text/html"}
            )

        self.router.get(path).mock(side_effect=handler)

    # --- inspection ---
    def _calls(self, endpoint: str) -> list[httpx.Request]:
        return [r for r in self.requests if r.url.path == f"/SaunaApp/{endpoint}"]

    def last_json(self, endpoint: str) -> dict:
        return json.loads(self._calls(endpoint)[-1].content)

    def call_order(self) -> list[str]:
        return [r.url.path.rsplit("/", 1)[-1] for r in self.requests]
