"""HTTP API v1 for the app: status, control, guarded start, passkeys, programs, history, devices."""

import asyncio
import logging
import re
from collections.abc import AsyncIterator
from contextlib import asynccontextmanager, suppress
from datetime import timedelta
from typing import Annotated
from zoneinfo import ZoneInfo

from fastapi import APIRouter, Depends, FastAPI, Request, Response
from fastapi.exceptions import RequestValidationError
from fastapi.responses import JSONResponse
from starlette.exceptions import HTTPException as StarletteHTTPException

from sauna_bridge.api import schemas as s
from sauna_bridge.api.container import Container
from sauna_bridge.auth.devices import PairingError, PairingLocked, Unauthorized
from sauna_bridge.auth.limiter import FailureLimiter, TooManyFailures
from sauna_bridge.auth.passkeys import PasskeyInvalid, apple_app_site_association
from sauna_bridge.auth.start_guard import InvalidChallenge, StartDenied, StartLocked, WrongPin
from sauna_bridge.klafs.client import KlafsAuthError, KlafsCommandRejected, KlafsError
from sauna_bridge.klafs.models import TEMP_RANGES, Mode, SaunaStatus
from sauna_bridge.store import DEFAULT_PREFS, DeviceRow

log = logging.getLogger("sauna_bridge.api")

MODE_NAMES = {Mode.SAUNA: "Sauna", Mode.SANARIUM: "Sanarium", Mode.INFRARED: "Infrarot"}
LEVEL_RANGE = (1, 10)
BATHING_HOURS = (0, 12)
BATHING_MINUTES = (0, 59)
SESSION_LIMIT = (1, 500)
CABIN_CHECK_TEXT = (
    "Fernstart gesperrt: Die Freigabe der Sauna ist abgelaufen. Am Bedienteil "
    "„Kabinenkontrolle“ antippen, dann innerhalb von 30 Minuten die Saunatür öffnen, "
    "den Ofen prüfen und die Tür wieder schließen."
)
_HHMM = re.compile(r"^([01]\d|2[0-3]):([0-5]\d)$")


class ApiError(Exception):
    def __init__(self, status: int, error: str, detail: str, **extra: object) -> None:
        super().__init__(detail)
        self.status, self.error, self.detail, self.extra = status, error, detail, extra


def invalid(detail: str) -> ApiError:
    return ApiError(422, "invalid_value", detail)


def not_found(detail: str) -> ApiError:
    return ApiError(404, "not_found", detail)


def _check_range(value: int, bounds: tuple[int, int], label: str) -> None:
    lo, hi = bounds
    if not lo <= value <= hi:
        raise invalid(f"{label}: {lo}–{hi}")


def _error(status: int, error: str, detail: str, **extra: object) -> JSONResponse:
    return JSONResponse({"error": error, "detail": detail, **extra}, status_code=status)


def _error_response(e: Exception, tz: ZoneInfo) -> JSONResponse:
    match e:
        case ApiError():
            return _error(e.status, e.error, e.detail, **e.extra)
        case TooManyFailures():
            return _error(
                429, "too_many_failures",
                "Zu viele fehlgeschlagene Anfragen. Bitte später erneut versuchen.",
            )
        case Unauthorized():
            return _error(401, "unauthorized", "Gerät nicht angemeldet oder Zugang widerrufen.")
        case PairingLocked():
            return _error(
                429, "pairing_locked", "Zu viele Fehlversuche beim Koppeln. Bitte später erneut."
            )
        case PairingError():
            return _error(400, "pairing_failed", "Kopplungscode ungültig oder abgelaufen.")
        case StartLocked():
            return _error(
                423, "start_locked",
                f"Zu viele falsche PINs. Starten gesperrt bis {e.until.astimezone(tz):%H:%M} Uhr.",
                until=s.iso(e.until, tz),
            )
        case WrongPin():
            return _error(
                403, "wrong_pin",
                f"Falsche PIN. Noch {e.remaining_attempts} "
                f"{'Versuch' if e.remaining_attempts == 1 else 'Versuche'}.",
                remaining_attempts=e.remaining_attempts,
            )
        case InvalidChallenge():
            return _error(
                409, "invalid_challenge", "Anfrage abgelaufen oder schon verwendet. Bitte erneut."
            )
        case PasskeyInvalid():
            return _error(403, "passkey_invalid", "Passkey konnte nicht bestätigt werden.")
        case KlafsAuthError(kind="account_locked"):
            return _error(
                503, "klafs_account_locked",
                "Klafs-Konto gesperrt (Sicherheitskontrolle). Bitte in der Klafs-App entsperren.",
            )
        case KlafsAuthError():
            return _error(
                503, "klafs_login_failed",
                "Klafs-Anmeldung fehlgeschlagen. Bitte Zugangsdaten des Dienstes prüfen.",
            )
        case KlafsCommandRejected():
            return _error(
                502, "klafs_rejected", f"Klafs hat den Befehl abgelehnt: {e.message}",
                message=e.message,
            )
        case KlafsError():
            return _error(503, "klafs_unreachable", "Klafs-Server nicht erreichbar.")
        case RequestValidationError():
            return _error(422, "invalid_value", _validation_detail(e))
        case StarletteHTTPException(status_code=404):
            return _error(404, "not_found", "Nicht gefunden.")
        case StarletteHTTPException(status_code=405):
            return _error(405, "method_not_allowed", "Methode nicht erlaubt.")
        case StarletteHTTPException():
            return _error(e.status_code, "http_error", "Anfrage fehlgeschlagen.")
        case _:
            return _error(500, "internal_error", "Interner Fehler der Sauna-Bridge.")


def _validation_detail(e: RequestValidationError) -> str:
    first = e.errors()[0] if e.errors() else {}
    field = ".".join(str(p) for p in first.get("loc", ()) if p not in ("body", "query", "path"))
    if not field:
        return "Ungültige Anfrage: JSON-Inhalt fehlt oder ist fehlerhaft."
    if first.get("type") == "missing":
        return f"Angabe „{field}“ fehlt."
    if first.get("type") == "invalid_push_token":
        return f"Ungültiges Push-Token für „{field}“."
    return f"Ungültiger Wert für „{field}“."


# base classes suffice: Starlette picks the handler along the exception's MRO
_HANDLED = (
    ApiError, TooManyFailures, Unauthorized, PairingError, StartDenied, KlafsError,
    RequestValidationError, StarletteHTTPException, Exception,
)


def create_app(c: Container, *, run_background: bool = True) -> FastAPI:
    tz = ZoneInfo(c.settings.timezone)

    @asynccontextmanager
    async def lifespan(_: FastAPI) -> AsyncIterator[None]:
        task = asyncio.create_task(c.poller.run_forever()) if run_background else None
        try:
            yield
        finally:
            if task is not None:
                task.cancel()
                with suppress(asyncio.CancelledError):
                    await task

    # no API description either: nothing public tells a stranger what the bridge can do
    app = FastAPI(
        title="sauna-bridge", lifespan=lifespan, docs_url=None, redoc_url=None, openapi_url=None
    )
    bad_tokens = FailureLimiter(
        c.clock, limit=20, window=timedelta(minutes=10), what="invalid device tokens"
    )
    # below the shared pairing lock (10 in 15 min), so one address cannot set it off alone
    bad_codes = FailureLimiter(
        c.clock, limit=5, window=timedelta(minutes=15), what="invalid pairing codes"
    )

    def address(request: Request) -> str:
        return request.client.host if request.client else "unknown"


    async def handle(_: Request, e: Exception) -> JSONResponse:
        return _error_response(e, tz)

    for exc_type in _HANDLED:
        app.add_exception_handler(exc_type, handle)

    async def current_device(request: Request) -> DeviceRow:
        # Always first: guard and passkey methods trust the device id they are given.
        try:
            return c.devices.authenticate(request.headers.get("authorization"))
        except Unauthorized:
            bad_tokens.check(address(request))
            bad_tokens.record(address(request))
            raise

    Device = Annotated[DeviceRow, Depends(current_device)]

    def no_data_yet() -> ApiError:
        return ApiError(
            503, "no_data_yet", "Noch keine Daten von der Sauna.",
            bridge_status=c.poller.bridge_status,
        )

    async def latest_status() -> SaunaStatus:
        status = c.poller.latest or await c.poller.poll_once()
        if status is None:
            raise no_data_yet()
        return status

    def current_status() -> dict:
        status = c.poller.latest
        if status is None:
            raise no_data_yet()
        return s.status_dto(
            status,
            session=c.store.open_session_row(),
            forecast=c.poller.forecast,
            updated_at=c.poller.latest_at,
            bridge_status=c.poller.bridge_status,
            tz=tz,
        )

    async def after_command(device: DeviceRow, action: str, detail: str = "") -> dict:
        c.store.log_event(c.clock.now(), device.id, action, detail)
        if await c.poller.poll_once(started_by=device.id) is not None:
            # the state may have changed (e.g. off -> heating): let the background loop pick
            # its interval for the new state now instead of after the old, longer one
            c.poller.poke()
        return current_status()

    async def programs_list() -> list[dict]:
        return [s.program_dto(p) for p in await c.client.get_programs()]

    def clean_name(name: str) -> str:
        name = name.strip()
        if not name:
            raise invalid("Name darf nicht leer sein.")
        return name

    # --- public ------------------------------------------------------------------------

    @app.get("/healthz")
    async def healthz() -> dict:
        return {"ok": True}

    @app.get("/.well-known/apple-app-site-association")
    async def aasa() -> dict:
        return apple_app_site_association(c.settings)

    api = APIRouter(prefix="/api/v1")

    @api.post("/pair")
    async def pair(body: s.PairIn, request: Request) -> dict:
        bad_codes.check(address(request))
        try:
            device_id, token = c.devices.pair(body.code, clean_name(body.device_name),
                                              clean_name(body.person))
        except PairingLocked:
            raise
        except PairingError:
            bad_codes.record(address(request))
            raise
        return {"device_id": device_id, "token": token}

    # --- status & control --------------------------------------------------------------

    @api.get("/status")
    async def status(device: Device) -> dict:
        return current_status()

    @api.post("/control/mode")
    async def control_mode(body: s.ModeIn, device: Device) -> dict:
        mode = Mode.from_api(body.mode)
        await c.client.set_mode(mode)
        return await after_command(device, "mode", body.mode)

    @api.post("/control/temperature")
    async def control_temperature(body: s.TemperatureIn, device: Device) -> dict:
        latest = await latest_status()
        lo, hi = TEMP_RANGES[latest.mode]
        if not lo <= body.temperature <= hi:
            raise invalid(f"Temperatur für {MODE_NAMES[latest.mode]}: {lo}–{hi} °C")
        await c.client.set_temperature(body.temperature)
        return await after_command(device, "temperature", str(body.temperature))

    @api.post("/control/humidity")
    async def control_humidity(body: s.LevelIn, device: Device) -> dict:
        _check_range(body.level, LEVEL_RANGE, "Feuchtestufe")
        await c.client.set_humidity_level(body.level)
        return await after_command(device, "humidity", str(body.level))

    @api.post("/control/ir-level")
    async def control_ir_level(body: s.LevelIn, device: Device) -> dict:
        _check_range(body.level, LEVEL_RANGE, "IR-Stufe")
        await c.client.set_ir_level(body.level)
        return await after_command(device, "ir_level", str(body.level))

    @api.post("/control/bathing-time")
    async def control_bathing_time(body: s.BathingTimeIn, device: Device) -> dict:
        _check_range(body.hours, BATHING_HOURS, "Badezeit Stunden")
        _check_range(body.minutes, BATHING_MINUTES, "Badezeit Minuten")
        await c.client.set_bathing_time(body.set, body.hours, body.minutes)
        detail = f"{body.hours}:{body.minutes:02d}" if body.set else "aus"
        return await after_command(device, "bathing_time", detail)

    @api.post("/control/light")
    async def control_light(body: s.LightIn, device: Device) -> dict:
        _check_range(body.brightness, LEVEL_RANGE, "Helligkeit")
        latest = await latest_status()
        current = latest.light if body.light == "main" else latest.sunset
        if body.on != current.on:
            await c.client.switch_light(body.light, body.on)
        if body.brightness != current.brightness:
            await c.client.set_light_brightness(body.light, body.on, body.brightness)
        detail = f"{body.light} {'an' if body.on else 'aus'} {body.brightness}"
        return await after_command(device, "light", detail)

    @api.post("/control/stop")
    async def control_stop(device: Device) -> dict:
        # Stopping is never locked: only the device token is checked.
        c.supervisor.stopped()
        await c.client.stop()
        return await after_command(device, "stop")

    # --- guarded start -----------------------------------------------------------------

    @api.post("/start/challenge")
    async def start_challenge(device: Device) -> dict:
        if c.store.has_passkeys():
            challenge, options = c.passkeys.authentication_options(device.id)
        else:
            challenge, options = c.guard.new_challenge(device.id, "start"), None
        return {
            "challenge_id": challenge.id,
            "expires_at": s.iso(challenge.expires_at, tz),
            "passkey_options": options,
        }

    @api.post("/start")
    async def start(body: s.StartIn, device: Device) -> dict:
        # validate everything first, so a malformed request never burns the challenge
        at: tuple[int, int] | None = None
        if body.at is not None:
            m = _HHMM.match(body.at)
            if m is None:
                raise invalid("Startzeit bitte als HH:MM (00:00–23:59).")
            at = (int(m.group(1)), int(m.group(2)))
        if body.method == "pin":
            if not body.pin:
                raise invalid("PIN fehlt.")
            c.guard.check_pin(device.id, body.challenge_id, body.pin)
        else:
            if not body.credential:
                raise invalid("Passkey-Bestätigung fehlt.")
            c.passkeys.verify_start(device.id, body.challenge_id, body.credential)
        # only reached after a correct PIN or a valid passkey
        try:
            await c.client.start(at)
        except KlafsCommandRejected as e:
            if c.poller.latest is not None and c.poller.latest.cabin_check_expired:
                raise ApiError(409, "cabin_check_required", CABIN_CHECK_TEXT) from e
            raise
        c.supervisor.started(at, device.id)
        return await after_command(device, "start", s.hhmm(at) or "")

    # --- passkey registration ----------------------------------------------------------

    @api.post("/passkeys/challenge")
    async def passkey_challenge(device: Device) -> dict:
        challenge = c.guard.new_challenge(device.id, "register_pin")
        return {"challenge_id": challenge.id, "expires_at": s.iso(challenge.expires_at, tz)}

    @api.post("/passkeys/options")
    async def passkey_options(body: s.PasskeyOptionsIn, device: Device) -> Response:
        options = c.passkeys.registration_options(
            device.id, clean_name(body.user_name), body.challenge_id, body.pin
        )
        return Response(content=options, media_type="application/json")

    @api.post("/passkeys")
    async def passkey_register(body: s.PasskeyIn, device: Device) -> dict:
        passkey_id = c.passkeys.verify_registration(device.id, body.challenge_id, body.credential)
        return {"passkey_id": passkey_id}

    # --- programs ----------------------------------------------------------------------

    @api.get("/programs")
    async def programs(device: Device) -> list[dict]:
        return await programs_list()

    @api.post("/programs")
    async def program_add(body: s.NameIn, device: Device) -> list[dict]:
        name = clean_name(body.name)
        await c.client.add_program(name, await c.client.get_status())
        c.store.log_event(c.clock.now(), device.id, "program_add", name)
        return await programs_list()

    @api.post("/programs/{program_id}/select")
    async def program_select(program_id: str, device: Device) -> dict:
        program = next((p for p in await c.client.get_programs() if p.id == program_id), None)
        if program is None:
            raise not_found("Programm nicht gefunden.")
        await c.client.select_program(program)
        return await after_command(device, "program_select", program.name)

    @api.patch("/programs/{program_id}")
    async def program_rename(program_id: str, body: s.NameIn, device: Device) -> list[dict]:
        name = clean_name(body.name)
        await c.client.rename_program(program_id, name)
        c.store.log_event(c.clock.now(), device.id, "program_rename", f"{program_id} {name}")
        return await programs_list()

    @api.delete("/programs/{program_id}")
    async def program_delete(program_id: str, device: Device) -> list[dict]:
        await c.client.delete_program(program_id)
        c.store.log_event(c.clock.now(), device.id, "program_delete", program_id)
        return await programs_list()

    # --- history -----------------------------------------------------------------------

    @api.get("/sessions")
    async def sessions(device: Device, limit: int = 50) -> list[dict]:
        _check_range(limit, SESSION_LIMIT, "limit")
        return [s.session_dto(row, tz) for row in c.store.list_sessions(limit)]

    @api.get("/sessions/{session_id}")
    async def session_detail(session_id: int, device: Device) -> dict:
        row = c.store.session(session_id)
        if row is None:
            raise not_found("Saunagang nicht gefunden.")
        points = [s.point_dto(p, tz) for p in c.store.session_points(session_id)]
        return {**s.session_dto(row, tz), "points": points}

    # --- pairing & devices -------------------------------------------------------------

    @api.post("/pairing-codes")
    async def pairing_code(device: Device) -> dict:
        pc = c.devices.create_pairing_code()
        return {"code": pc.code, "expires_at": s.iso(pc.expires_at, tz), "qr_payload": pc.qr_payload}

    @api.get("/devices")
    async def devices(device: Device) -> list[dict]:
        return [s.device_dto(d, device.id, tz) for d in c.store.list_devices()]

    @api.delete("/devices/{device_id}", status_code=204)
    async def device_revoke(device_id: int, device: Device) -> Response:
        if all(d.id != device_id for d in c.store.list_devices()):
            raise not_found("Gerät nicht gefunden.")
        c.store.revoke_device(device_id)
        c.store.log_event(c.clock.now(), device.id, "device_revoke", str(device_id))
        return Response(status_code=204)

    @api.put("/devices/me/push", status_code=204)
    async def device_push(body: s.PushIn, device: Device) -> Response:
        given = body.model_fields_set
        tokens = ("apns_token", "push_to_start_token", "activity_token")
        update: dict = {k: getattr(body, k) for k in tokens if k in given}
        if body.prefs is not None:
            unknown = sorted(set(body.prefs) - set(DEFAULT_PREFS))
            if unknown:
                raise invalid(f"Unbekannte Mitteilungsart: {', '.join(unknown)}")
            update["prefs"] = {**device.prefs, **body.prefs}
        c.store.update_device_push(device.id, **update)
        try:
            await c.notifier.refresh_device_push(device.id)
        except Exception:
            log.exception("refresh_device_push failed")
        return Response(status_code=204)

    app.include_router(api)
    return app
