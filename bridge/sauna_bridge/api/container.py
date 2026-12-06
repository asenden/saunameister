from dataclasses import dataclass
from typing import Protocol

from sauna_bridge.auth.devices import DeviceAuth
from sauna_bridge.auth.passkeys import PasskeyService
from sauna_bridge.auth.start_guard import StartGuard
from sauna_bridge.clock import Clock
from sauna_bridge.config import Settings
from sauna_bridge.klafs.client import KlafsClient
from sauna_bridge.notify.apns import ApnsClient
from sauna_bridge.poller import Poller
from sauna_bridge.store import Store
from sauna_bridge.tracker import SessionTracker


class Supervisor(Protocol):
    """Watches whether a start actually heats the sauna (Task 13)."""

    def started(self, scheduled: tuple[int, int] | None, device_id: int) -> None: ...

    def stopped(self) -> None: ...


class Notifier(Protocol):
    """Pushes the current state to a device that just (re)registered push tokens (Task 14)."""

    async def refresh_device_push(self, device_id: int) -> None: ...


@dataclass
class Container:
    settings: Settings
    clock: Clock
    store: Store
    client: KlafsClient
    tracker: SessionTracker
    poller: Poller
    devices: DeviceAuth
    guard: StartGuard
    passkeys: PasskeyService
    supervisor: Supervisor
    notifier: Notifier
    apns: ApnsClient | None = None

    async def aclose(self) -> None:
        """Release the network clients and the database (end of `serve`)."""
        self.supervisor.stopped()
        try:
            await self.client.aclose()
            if self.apns is not None:
                await self.apns.aclose()
        finally:
            self.store.close()
