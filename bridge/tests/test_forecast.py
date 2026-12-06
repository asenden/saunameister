from datetime import UTC, datetime, timedelta

import pytest

from sauna_bridge.forecast import forecast_ready_at
from sauna_bridge.store import Point


@pytest.fixture
def t0():
    return datetime(2026, 12, 6, 16, 0, 0, tzinfo=UTC)


def curve(minutes_per_k, t0, frm=20, to=80, skip=()):
    """Uniform heat-up curve; `skip` omits those temperatures."""
    return [
        Point(t0 + timedelta(minutes=(k - frm) * minutes_per_k), k, 80, None)
        for k in range(frm, to + 1)
        if k not in skip
    ]


def test_learned_forecast_uses_median(t0):
    base = t0 - timedelta(hours=3)
    hist = [curve(mpk, base) for mpk in (1.0, 1.0, 2.0)]
    assert forecast_ready_at(t0, 47, 80, hist, []) == t0 + timedelta(minutes=30)


def test_learned_falls_back_to_linear_when_band_has_no_data(t0):
    base = t0 - timedelta(hours=3)
    hist = [curve(1.0, base, to=64)]  # never reaches 65: bands from 60 up have no data
    recent = [Point(t0 - timedelta(minutes=m), 60 - m // 2, 80, None) for m in range(10, -1, -1)]
    assert forecast_ready_at(t0, 60, 80, hist, recent) == t0 + timedelta(minutes=34)
    assert forecast_ready_at(t0, 47, 80, hist, []) is None


def test_none_temperatures_are_ignored(t0):
    base = t0 - timedelta(hours=3)
    noisy = curve(1.0, base) + [Point(base + timedelta(minutes=i), None, 80, None) for i in range(60)]
    assert forecast_ready_at(t0, 47, 80, [noisy], []) == t0 + timedelta(minutes=30)
    recent = [Point(t0 - timedelta(minutes=m), 60 - m // 2, 80, None) for m in range(10, -1, -1)]
    recent += [Point(t0 - timedelta(minutes=m) + timedelta(seconds=1), None, 80, None) for m in range(10)]
    assert forecast_ready_at(t0, 60, 80, [], recent) == t0 + timedelta(minutes=34)


def test_linear_fallback_without_history(t0):
    recent = [Point(t0 - timedelta(minutes=m), 60 - m // 2, 80, None) for m in range(10, -1, -1)]
    assert forecast_ready_at(t0, 60, 80, [], recent) == t0 + timedelta(minutes=34)


def test_no_forecast_when_flat(t0):
    recent = [Point(t0 - timedelta(minutes=m), 60, 80, None) for m in range(10, -1, -1)]
    assert forecast_ready_at(t0, 60, 80, [], recent) is None


def test_none_when_already_ready_or_unknown(t0):
    assert forecast_ready_at(t0, 78, 80, [], []) is None
    assert forecast_ready_at(t0, None, 80, [], []) is None


def test_curves_starting_mid_band_do_not_distort_median(t0):
    base = t0 - timedelta(hours=3)
    hist = [curve(2.0, base), curve(2.0, base, frm=33), curve(2.0, base, frm=55)]
    assert forecast_ready_at(t0, 27, 80, hist, []) == t0 + timedelta(minutes=100)


def test_boundary_current_on_multiple_of_five(t0):
    hist = [curve(1.0, t0 - timedelta(hours=3))]
    assert forecast_ready_at(t0, 45, 80, hist, []) == t0 + timedelta(minutes=32)


def test_boundary_goal_on_multiple_of_five(t0):
    hist = [curve(1.0, t0 - timedelta(hours=3), to=90)]
    assert forecast_ready_at(t0, 47, 83, hist, []) == t0 + timedelta(minutes=33)


def test_goal_within_five_k_of_current(t0):
    hist = [curve(1.0, t0 - timedelta(hours=3))]
    assert forecast_ready_at(t0, 74, 80, hist, []) == t0 + timedelta(minutes=3)


def test_truncated_curve_is_ignored_among_normal_curves(t0):
    base = t0 - timedelta(hours=3)
    hist = [curve(1.0, base), curve(3.0, base, to=40), curve(1.0, base)]
    assert forecast_ready_at(t0, 47, 80, hist, []) == t0 + timedelta(minutes=30)


def test_only_truncated_curve_falls_back_to_linear_or_none(t0):
    hist = [curve(1.0, t0 - timedelta(hours=3), to=40)]
    assert forecast_ready_at(t0, 47, 80, hist, []) is None
    recent = [Point(t0 - timedelta(minutes=m), 60 - m // 2, 80, None) for m in range(10, -1, -1)]
    assert forecast_ready_at(t0, 60, 80, hist, recent) == t0 + timedelta(minutes=34)
