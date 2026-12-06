from datetime import datetime, timedelta
from statistics import median

from sauna_bridge.store import Point

READY_MARGIN_K = 3
BAND_K = 5

_RECENT_WINDOW = timedelta(minutes=10)
_MIN_SPAN_MIN = 5.0
_MIN_SLOPE_K_PER_MIN = 0.1


def forecast_ready_at(
    now: datetime,
    current: int | None,
    target: int,
    history: list[list[Point]],
    recent: list[Point],
) -> datetime | None:
    goal = target - READY_MARGIN_K
    if current is None or current >= goal:
        return None
    remaining = _learned_remaining(current, goal, history)
    if remaining is None:
        remaining = _linear_remaining(now, current, goal, recent)
    if remaining is None:
        return None
    return now + timedelta(seconds=round(remaining.total_seconds()))


def _band_minutes_per_k(curve: list[Point], b: int) -> float | None:
    pts = sorted((p for p in curve if p.temperature is not None), key=lambda p: p.at)
    if not pts or pts[0].temperature > b:
        return None  # curve starts inside/above the band: it never crossed b
    lo = next((p for p in pts if p.temperature >= b), None)
    hi = next((p for p in pts if p.temperature >= b + BAND_K), None)
    if lo is None or hi is None or hi.at <= lo.at:
        return None
    return (hi.at - lo.at).total_seconds() / 60 / BAND_K


def _learned_remaining(
    current: int, goal: int, history: list[list[Point]]
) -> timedelta | None:
    total_min = 0.0
    b = current // BAND_K * BAND_K
    while b < goal:
        rates = [r for c in history if (r := _band_minutes_per_k(c, b)) is not None]
        if not rates:
            return None
        kelvin = min(b + BAND_K, goal) - max(b, current)
        total_min += median(rates) * kelvin
        b += BAND_K
    return timedelta(minutes=total_min)


def _linear_remaining(
    now: datetime, current: int, goal: int, recent: list[Point]
) -> timedelta | None:
    pts = [
        ((p.at - now).total_seconds() / 60, p.temperature)
        for p in recent
        if p.temperature is not None and now - _RECENT_WINDOW <= p.at <= now
    ]
    if len(pts) < 2:
        return None
    xs = [x for x, _ in pts]
    if max(xs) - min(xs) < _MIN_SPAN_MIN:
        return None
    mx = sum(xs) / len(xs)
    my = sum(y for _, y in pts) / len(pts)
    sxx = sum((x - mx) ** 2 for x in xs)
    slope = sum((x - mx) * (y - my) for x, y in pts) / sxx
    if slope < _MIN_SLOPE_K_PER_MIN:
        return None
    return timedelta(minutes=(goal - current) / slope)
