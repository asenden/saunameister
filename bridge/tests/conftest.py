import dataclasses
from datetime import UTC, datetime
from pathlib import Path

import pytest
import respx

from sauna_bridge.clock import FakeClock
from sauna_bridge.config import Settings
from sauna_bridge.klafs.client import KlafsClient
from tests.klafs_mock import SAUNA_ID, KlafsMock


@pytest.fixture
def fixtures_dir() -> Path:
    return Path(__file__).parent / "fixtures"


@pytest.fixture
def fake_clock() -> FakeClock:
    return FakeClock(datetime(2026, 12, 6, 16, 0, 0, tzinfo=UTC))


@pytest.fixture
def settings(tmp_path) -> Settings:
    return Settings(
        klafs_username="test-user",
        klafs_password="test-password",
        klafs_pin="2468",
        klafs_sauna_id=None,
        db_path=str(tmp_path / "t.db"),
    )


@pytest.fixture
def mock_klafs(settings, fixtures_dir):
    with respx.mock(base_url=settings.klafs_base_url, assert_all_called=False) as router:
        yield KlafsMock(router, fixtures_dir)


@pytest.fixture
async def client(settings, mock_klafs):
    c = KlafsClient(dataclasses.replace(settings, klafs_sauna_id=SAUNA_ID))
    yield c
    await c.aclose()


@pytest.fixture
async def client_without_id(settings, mock_klafs):
    c = KlafsClient(settings)
    yield c
    await c.aclose()
