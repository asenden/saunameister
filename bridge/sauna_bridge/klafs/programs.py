from __future__ import annotations

from bs4 import BeautifulSoup, Tag

from sauna_bridge.klafs.models import Mode, Program

_CONTAINERS = {
    "iw-sauna-favorites": Mode.SAUNA,
    "iw-sanarium-favorites": Mode.SANARIUM,
    "iw-ir-favorites": Mode.INFRARED,
}


def _value(container: Tag, field: str) -> str:
    el = container.find("input", id=f"fav_{field}")
    value = el.get("value") if el else None
    return value.strip() if isinstance(value, str) else ""


def _int(container: Tag, field: str) -> int:
    try:
        return int(_value(container, field))
    except ValueError:
        return 0


def parse_programs(html: str) -> list[Program]:
    soup = BeautifulSoup(html, "html.parser")
    programs: list[Program] = []
    for div_id, mode in _CONTAINERS.items():
        section = soup.find(id=div_id)
        if section is None:
            continue
        for fav in section.select("div.iw-fav-container"):
            name = _value(fav, "Name")
            if not name:
                continue
            programs.append(
                Program(
                    id=str(fav.get("id", "")),
                    name=name,
                    mode=mode,
                    temperature=_int(fav, "SelectedTemperature"),
                    hum_level=_int(fav, "SelectedHumLevel"),
                    ir_level=_int(fav, "SelectedIrLevel"),
                    is_default=_value(fav, "IsDefaultProgram").lower() == "true",
                )
            )
    return programs
