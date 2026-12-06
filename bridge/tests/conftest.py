from datetime import UTC, datetime
from pathlib import Path

import pytest

from sauna_bridge.clock import FakeClock
from sauna_bridge.config import Settings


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
