import argparse
import sys
from zoneinfo import ZoneInfo

import qrcode

from sauna_bridge.auth.devices import DeviceAuth
from sauna_bridge.clock import SystemClock
from sauna_bridge.config import ConfigError, load_settings
from sauna_bridge.store import Store


def _pair() -> int:
    settings = load_settings()
    store = Store(settings.db_path)
    try:
        pc = DeviceAuth(store, settings, SystemClock()).create_pairing_code()
    finally:
        store.close()
    local = pc.expires_at.astimezone(ZoneInfo(settings.timezone))
    print(f"Code: {pc.code}")
    print(f"Gültig bis {local:%d.%m.%Y %H:%M:%S} ({settings.timezone})")
    qr = qrcode.QRCode()
    qr.add_data(pc.qr_payload)
    qr.print_ascii()
    return 0


def main(argv: list[str] | None = None) -> int:
    parser = argparse.ArgumentParser(prog="sauna_bridge")
    sub = parser.add_subparsers(dest="command", required=True)
    sub.add_parser("pair", help="Create a one-time pairing code for a new device")
    args = parser.parse_args(argv)
    try:
        if args.command == "pair":
            return _pair()
    except ConfigError as e:
        print(f"Konfigurationsfehler: {e}", file=sys.stderr)
        return 2
    return 1


if __name__ == "__main__":
    sys.exit(main())
