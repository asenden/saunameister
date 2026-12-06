import dataclasses
import json
from pathlib import Path

from sauna_bridge.klafs.models import SaunaState, SaunaStatus

_BASE = SaunaStatus.from_klafs(
    json.loads((Path(__file__).parent / "fixtures" / "getdata_off.json").read_text())
)


def st(state: str, temp: int | None, **kw) -> SaunaStatus:
    """Build a SaunaStatus from the 'off' fixture; any field can be overridden via kw."""
    fields = {
        "state": SaunaState(state),
        "current_temperature": temp,
        "connected": state != "offline",
        "powered_on": state in ("heating", "ready"),
    }
    fields.update(kw)
    return dataclasses.replace(_BASE, **fields)
