"""Request bodies and JSON views of the API. Times leave the API in the display timezone."""

from datetime import datetime, tzinfo
from typing import Annotated, Literal

from pydantic import AfterValidator, BaseModel
from pydantic_core import PydanticCustomError

from sauna_bridge.klafs.models import Light, Program, SaunaStatus
from sauna_bridge.notify.apns import is_valid_push_token
from sauna_bridge.store import DeviceRow, Point, SessionRow

# --- requests ------------------------------------------------------------------------


class PairIn(BaseModel):
    code: str
    device_name: str
    person: str


class ModeIn(BaseModel):
    mode: Literal["sauna", "sanarium", "infrared"]


class TemperatureIn(BaseModel):
    temperature: int


class LevelIn(BaseModel):
    level: int


class BathingTimeIn(BaseModel):
    set: bool
    hours: int
    minutes: int


class LightIn(BaseModel):
    light: Literal["main", "sunset"]
    on: bool
    brightness: int


class StartIn(BaseModel):
    challenge_id: str
    method: Literal["pin", "passkey"]
    pin: str | None = None
    credential: str | None = None
    at: str | None = None


class PasskeyOptionsIn(BaseModel):
    challenge_id: str
    pin: str
    user_name: str


class PasskeyIn(BaseModel):
    challenge_id: str
    credential: str


class NameIn(BaseModel):
    name: str


def _push_token(value: str) -> str:
    if not is_valid_push_token(value):
        raise PydanticCustomError("invalid_push_token", "Ungültiges Push-Token")
    return value


PushToken = Annotated[str, AfterValidator(_push_token)]


class PushIn(BaseModel):
    apns_token: PushToken | None = None
    push_to_start_token: PushToken | None = None
    activity_token: PushToken | None = None
    prefs: dict[str, bool] | None = None


# --- responses -----------------------------------------------------------------------


def iso(dt: datetime | None, tz: tzinfo) -> str | None:
    return dt.astimezone(tz).isoformat(timespec="seconds") if dt else None


def hhmm(t: tuple[int, int] | None) -> str | None:
    return f"{t[0]:02d}:{t[1]:02d}" if t else None


def _light(light: Light) -> dict:
    return {"on": light.on, "brightness": light.brightness}


def status_dto(
    s: SaunaStatus,
    *,
    session: SessionRow | None,
    forecast: datetime | None,
    updated_at: datetime | None,
    bridge_status: str,
    tz: tzinfo,
) -> dict:
    return {
        "mode": s.mode.api_name,
        "state": s.state.value,
        "connected": s.connected,
        "current_temperature": s.current_temperature,
        "current_humidity": s.current_humidity,
        "target_temperature": s.target_temperature,
        "targets": {m.api_name: t for m, t in s.targets.items()},
        "hum_level": s.hum_level,
        "ir_level": s.ir_level,
        "scheduled_start": hhmm(s.scheduled_start),
        "bathing_time": {
            "set": s.bathing_time_set,
            "hours": s.bathing_hours,
            "minutes": s.bathing_minutes,
        },
        "remaining_minutes": s.remaining_minutes,
        "light": _light(s.light),
        "sunset": _light(s.sunset),
        "session": (
            {
                "id": session.id,
                "started_at": iso(session.started_at, tz),
                "ready_at": iso(session.ready_at, tz),
            }
            if session
            else None
        ),
        "forecast_ready_at": iso(forecast, tz),
        "updated_at": iso(updated_at, tz),
        "bridge_status": bridge_status,
        "cabin_check_required": s.cabin_check_expired,
    }


def program_dto(p: Program) -> dict:
    return {
        "id": p.id,
        "name": p.name,
        "mode": p.mode.api_name,
        "temperature": p.temperature,
        "hum_level": p.hum_level,
        "ir_level": p.ir_level,
        "is_default": p.is_default,
    }


def session_dto(s: SessionRow, tz: tzinfo) -> dict:
    heatup = round((s.ready_at - s.started_at).total_seconds() / 60) if s.ready_at else None
    return {
        "id": s.id,
        "started_at": iso(s.started_at, tz),
        "ended_at": iso(s.ended_at, tz),
        "mode": s.mode.api_name,
        "target": s.target,
        "ready_at": iso(s.ready_at, tz),
        "heatup_minutes": heatup,
        "max_temperature": s.max_temperature,
    }


def point_dto(p: Point, tz: tzinfo) -> dict:
    return {
        "at": iso(p.at, tz),
        "temperature": p.temperature,
        "target": p.target,
        "humidity": p.humidity,
    }


def device_dto(d: DeviceRow, me: int, tz: tzinfo) -> dict:
    return {
        "id": d.id,
        "name": d.name,
        "person": d.person,
        "last_seen": iso(d.last_seen, tz),
        "is_me": d.id == me,
    }
