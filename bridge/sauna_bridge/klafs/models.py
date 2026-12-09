from __future__ import annotations

from dataclasses import dataclass
from enum import IntEnum, StrEnum


class Mode(IntEnum):
    SAUNA = 1
    SANARIUM = 2
    INFRARED = 3

    @property
    def api_name(self) -> str:
        return self.name.lower()

    @classmethod
    def from_api(cls, name: str) -> Mode:
        try:
            return cls[name.strip().upper()]
        except KeyError:
            raise ValueError(f"unknown mode: {name!r}") from None


class SaunaState(StrEnum):
    OFF = "off"
    SCHEDULED = "scheduled"
    HEATING = "heating"
    READY = "ready"
    OFFLINE = "offline"


TEMP_RANGES: dict[Mode, tuple[int, int]] = {
    Mode.SAUNA: (10, 100),
    Mode.SANARIUM: (40, 75),
    Mode.INFRARED: (20, 65),
}


@dataclass(frozen=True)
class Light:
    on: bool
    brightness: int


@dataclass(frozen=True)
class Program:
    id: str
    name: str
    mode: Mode
    temperature: int
    hum_level: int
    ir_level: int
    is_default: bool


def _state(data: dict) -> SaunaState:
    if not data.get("isConnected"):
        return SaunaState.OFFLINE
    op = data.get("opStatus")
    if op == 3 or data.get("isReadyForUse"):
        return SaunaState.READY
    if op == 2:
        return SaunaState.HEATING
    if op == 1:
        return SaunaState.SCHEDULED
    return SaunaState.HEATING if data.get("isPoweredOn") else SaunaState.OFF


@dataclass(frozen=True)
class SaunaStatus:
    sauna_id: str
    mode: Mode
    state: SaunaState
    connected: bool
    powered_on: bool
    current_temperature: int | None
    current_humidity: int | None
    target_temperature: int
    targets: dict[Mode, int]
    hum_level: int
    ir_level: int
    scheduled_start: tuple[int, int] | None
    bathing_time_set: bool
    bathing_hours: int
    bathing_minutes: int
    remaining_minutes: int | None
    light: Light
    sunset: Light
    # Klafs statusCode 1, "Standby-Zeit abgelaufen": the remote start needs the on-site cabin
    # check again (panel: "Kabinenkontrolle", then open and close the cabin door)
    cabin_check_expired: bool = False

    @property
    def is_active(self) -> bool:
        return self.state in {SaunaState.HEATING, SaunaState.READY} or self.powered_on

    @classmethod
    def from_klafs(cls, data: dict) -> SaunaStatus:
        mode = Mode(data["selectedMode"])
        targets = {
            Mode.SAUNA: data["selectedSaunaTemperature"],
            Mode.SANARIUM: data["selectedSanariumTemperature"],
            Mode.INFRARED: data["selectedIrTemperature"],
        }
        temp = data.get("currentTemperature")
        if temp is None or temp > 120 or temp < -20:
            temp = None
        hum = data.get("currentHumidity")
        if mode is not Mode.SANARIUM or hum is None or hum <= 0:
            hum = None
        scheduled = (
            (data["selectedHour"], data["selectedMinute"]) if data.get("timeSelected") else None
        )
        remaining = (
            data["remainingBathingHours"] * 60 + data["remainingBathingMinutes"]
            if data.get("showRemainingBathingTime")
            else None
        )
        return cls(
            sauna_id=data["saunaId"],
            mode=mode,
            state=_state(data),
            connected=bool(data.get("isConnected")),
            powered_on=bool(data.get("isPoweredOn")),
            current_temperature=temp,
            current_humidity=hum,
            target_temperature=targets[mode],
            targets=targets,
            hum_level=data.get("selectedHumLevel", 0),
            ir_level=data.get("selectedIrLevel", 0),
            scheduled_start=scheduled,
            bathing_time_set=bool(data.get("bathingTimeSelected")),
            bathing_hours=data.get("selectedBathingTimeHours", 0),
            bathing_minutes=data.get("selectedBathingTimeMinutes", 0),
            remaining_minutes=remaining,
            light=Light(bool(data.get("lightIsOn")), data.get("lightBrightness", 0)),
            sunset=Light(bool(data.get("sunsetIsOn")), data.get("sunsetBrightness", 0)),
            cabin_check_expired=data.get("statusCode") == 1,
        )
