import os
from collections.abc import Mapping
from dataclasses import dataclass, field, fields
from typing import Literal


class ConfigError(Exception):
    pass


@dataclass(frozen=True)
class Settings:
    klafs_username: str
    klafs_password: str = field(repr=False)
    klafs_pin: str = field(repr=False)
    klafs_sauna_id: str | None = None
    klafs_base_url: str = "https://sauna-app-19.klafs.com"
    db_path: str = "/data/bridge.db"
    public_domain: str = "sauna.jb23.myds.me"
    app_bundle_id: str = "de.jb23.sauna"
    apple_team_id: str = "QTL44NY26P"
    apns_key_path: str | None = None
    apns_key_id: str | None = None
    apns_env: Literal["sandbox", "production"] = "sandbox"
    poll_off_seconds: int = 150
    poll_active_seconds: int = 30
    timezone: str = "Europe/Berlin"

    def __repr__(self) -> str:
        parts = []
        for f in fields(self):
            value = getattr(self, f.name)
            if f.name in ("klafs_password", "klafs_pin"):
                value = "***"
            parts.append(f"{f.name}={value!r}")
        return f"Settings({', '.join(parts)})"


_REQUIRED = ("klafs_username", "klafs_password", "klafs_pin")
_OPTIONAL_STR = (
    "klafs_sauna_id",
    "klafs_base_url",
    "db_path",
    "public_domain",
    "app_bundle_id",
    "apple_team_id",
    "apns_key_path",
    "apns_key_id",
    "timezone",
)
_INTS = ("poll_off_seconds", "poll_active_seconds")


def load_settings(env: Mapping[str, str] = os.environ) -> Settings:
    def get(name: str) -> str | None:
        value = env.get(name.upper())
        return value if value else None

    missing = [n.upper() for n in _REQUIRED if get(n) is None]
    if missing:
        raise ConfigError("Missing required environment variables: " + ", ".join(missing))

    kwargs: dict[str, object] = {n: get(n) for n in _REQUIRED}
    for name in _OPTIONAL_STR:
        value = get(name)
        if value is not None:
            kwargs[name] = value
    for name in _INTS:
        value = get(name)
        if value is not None:
            try:
                kwargs[name] = int(value)
            except ValueError:
                raise ConfigError(f"{name.upper()} must be an integer, got {value!r}") from None
    apns_env = get("apns_env")
    if apns_env is not None:
        if apns_env not in ("sandbox", "production"):
            raise ConfigError(f"APNS_ENV must be 'sandbox' or 'production', got {apns_env!r}")
        kwargs["apns_env"] = apns_env
    return Settings(**kwargs)  # type: ignore[arg-type]
