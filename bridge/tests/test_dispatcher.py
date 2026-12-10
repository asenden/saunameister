import asyncio
from datetime import timedelta

import httpx

from sauna_bridge.klafs.models import Mode
from sauna_bridge.notify.dispatcher import AlertKind
from sauna_bridge.tracker import EventKind
from tests.apns_fixtures import (  # noqa: F401
    apns,
    apns_key_file,
    apns_settings,
    clock,
    dispatcher,
    dispatcher_no_key,
    ec_private_key,
    ec_public_key,
    ev,
    mock_apns,
    mock_apns_410,
    paired,
    sent,
    store,
    tok,
)
from tests.status_factory import st

PTS, ACT, ACT1, ACT2, OTHER, NEW = (tok(n) for n in ("PTS", "ACT", "ACT1", "ACT2", "OTHER", "NEW"))
A1, A2, A3, DEAD = (tok(n) for n in ("A1", "A2", "A3", "DEAD"))


def unix(dt):
    return int(dt.timestamp())


# --- brief ---------------------------------------------------------------------------


async def test_session_start_sends_push_to_start(dispatcher, store, sent, clock):
    dev = paired(store, push_to_start_token=PTS)  # noqa: F841
    await dispatcher.on_status(st("heating", 30), [ev(EventKind.SESSION_STARTED)], None)
    p = sent.only(token=PTS)
    assert p.payload["aps"]["event"] == "start" and p.payload["aps"]["attributes-type"] == "SaunaActivityAttributes"
    assert p.payload["aps"]["content-state"]["target_temperature"] == 80
    assert p.payload["aps"]["stale-date"] == unix(clock.now()) + 180  # same window as updates


async def test_update_throttling(dispatcher, store, sent, clock):
    paired(store, activity_token=ACT); await dispatcher.on_status(st("heating", 40), [], None)
    await dispatcher.on_status(st("heating", 40), [], None); assert sent.count(ACT) == 1        # nichts Neues
    await dispatcher.on_status(st("heating", 41), [], None); assert sent.count(ACT) == 2        # +1 K
    clock.advance(61); await dispatcher.on_status(st("heating", 41), [], None); assert sent.count(ACT) == 3


async def test_ready_alert_respects_prefs(dispatcher, store, sent):
    paired(store, apns_token=A1); paired(store, apns_token=A2, prefs={"ready": False})
    await dispatcher.on_status(st("ready", 80), [ev(EventKind.BECAME_READY, heatup_minutes=52, target=80)], None)
    alerts = sent.alerts()
    assert [a.token for a in alerts] == [A1] and alerts[0].payload["aps"]["alert"] == {"title": "Sauna ist bereit 🔥", "body": "80 °C erreicht · nach 52 min aufgeheizt"}


async def test_end_clears_activity_tokens(dispatcher, store, sent):
    paired(store, activity_token=ACT); await dispatcher.on_status(st("off", 70), [ev(EventKind.SESSION_ENDED)], None)
    assert sent.last(ACT).payload["aps"]["event"] == "end" and store.list_devices()[0].activity_token is None


async def test_bad_token_cleared(dispatcher, store, mock_apns_410):
    paired(store, apns_token=DEAD); await dispatcher.alert("start_failed")
    assert store.list_devices()[0].apns_token is None


async def test_disabled_without_key(dispatcher_no_key, store):
    paired(store, apns_token=A1); await dispatcher_no_key.alert("start_failed")   # wirft nicht, sendet nichts


# --- payloads ------------------------------------------------------------------------


async def test_push_to_start_payload(dispatcher, store, sent, clock):
    paired(store, push_to_start_token=PTS)
    await dispatcher.on_status(
        st("heating", 30), [ev(EventKind.SESSION_STARTED, mode="sauna", target=80)], None
    )
    p = sent.only(PTS)
    aps = p.payload["aps"]
    assert p.push_type == "liveactivity" and p.priority == 10
    assert p.topic == "de.jb23.sauna.push-type.liveactivity"
    assert aps["timestamp"] == unix(clock.now())
    assert aps["attributes"] == {"name": "Sauna"}
    assert aps["alert"] == {"title": "Sauna heizt auf", "body": "Ziel 80 °C"}


async def test_content_state_exact(dispatcher, store, sent, clock):
    start = clock.now() - timedelta(minutes=40)
    sid = store.open_session(start, Mode.SAUNA, 80, None)
    temps = [None, *range(20, 80)]  # 61 points, first invalid -> 60 valid temperatures
    for i, t in enumerate(temps):
        store.add_measurement(start + timedelta(seconds=30 * i), st("heating", t), sid)
    ready_at = clock.now() - timedelta(minutes=2)
    store.set_session_ready(sid, ready_at)
    forecast = clock.now() + timedelta(minutes=10)
    paired(store, activity_token=ACT)

    await dispatcher.on_status(st("heating", 62), [], forecast)

    aps = sent.only(ACT).payload["aps"]
    cs = aps["content-state"]
    assert set(cs) == {
        "mode", "state", "current_temperature", "target_temperature", "humidity",
        "remaining_minutes", "forecast_ready_at", "ready_since", "recent",
    }
    assert cs["mode"] == "sauna" and cs["state"] == "heating"
    assert cs["current_temperature"] == 62 and cs["target_temperature"] == 80
    assert cs["humidity"] is None and cs["remaining_minutes"] is None
    assert cs["forecast_ready_at"] == unix(forecast)
    assert cs["ready_since"] == unix(ready_at)
    assert len(cs["recent"]) == 30
    assert cs["recent"][0] == 20 and cs["recent"][-1] == 79
    assert cs["recent"] == sorted(cs["recent"])
    assert aps["event"] == "update"
    assert aps["timestamp"] == unix(clock.now())
    assert aps["stale-date"] == unix(clock.now()) + 180


async def test_content_state_without_session_is_empty_recent(dispatcher, store, sent):
    paired(store, activity_token=ACT)
    await dispatcher.on_status(st("heating", 40), [], None)
    cs = sent.only(ACT).payload["aps"]["content-state"]
    assert cs["recent"] == [] and cs["ready_since"] is None and cs["forecast_ready_at"] is None


async def test_update_priorities(dispatcher, store, sent, clock):
    paired(store, activity_token=ACT)
    await dispatcher.on_status(st("heating", 40), [], None)
    assert sent.last(ACT).priority == 10  # first update
    await dispatcher.on_status(st("heating", 41), [], None)
    assert sent.last(ACT).priority == 5  # temperature
    clock.advance(60)
    await dispatcher.on_status(st("heating", 41), [], None)
    assert sent.count(ACT) == 3 and sent.last(ACT).priority == 5  # time
    await dispatcher.on_status(st("ready", 41), [], None)
    assert sent.count(ACT) == 4 and sent.last(ACT).priority == 10  # state change


async def test_update_throttle_is_per_token(dispatcher, store, sent):
    a = paired(store, activity_token=ACT1)  # noqa: F841
    await dispatcher.on_status(st("heating", 40), [], None)
    paired(store, activity_token=ACT2)
    await dispatcher.on_status(st("heating", 40), [], None)
    assert sent.count(ACT1) == 1 and sent.count(ACT2) == 1


async def test_no_update_when_sauna_off_and_no_session(dispatcher, store, sent):
    paired(store, activity_token=ACT)
    await dispatcher.on_status(st("off", 40), [], None)
    assert sent.count(ACT) == 0


async def test_end_payload(dispatcher, store, sent, clock):
    paired(store, activity_token=ACT)
    await dispatcher.on_status(st("off", 70), [ev(EventKind.SESSION_ENDED)], None)
    p = sent.only(ACT)
    assert p.priority == 10 and p.push_type == "liveactivity"
    assert p.payload["aps"]["dismissal-date"] == unix(clock.now()) + 300
    assert p.payload["aps"]["timestamp"] == unix(clock.now())
    assert "content-state" in p.payload["aps"]


# --- alerts --------------------------------------------------------------------------


async def test_alert_texts(dispatcher, store, sent):
    paired(store, apns_token=A1)
    await dispatcher.alert("start_failed")
    await dispatcher.on_status(st("heating", 40), [ev(EventKind.NOT_RISING)], None)
    await dispatcher.on_status(st("offline", None), [ev(EventKind.MODULE_OFFLINE)], None)
    alerts = sent.alerts()
    assert [a.payload["aps"]["alert"] for a in alerts] == [
        {
            "title": "Start nicht angekommen",
            "body": "Die Sauna heizt nicht. Bitte am Bedienteil die Kabinenkontrolle prüfen.",
        },
        {
            "title": "Temperatur steigt nicht",
            "body": "Seit 15 min kein Anstieg – bitte Sauna prüfen.",
        },
        {"title": "WLAN-Modul offline", "body": "Die Sauna läuft, sendet aber keine Werte mehr."},
    ]
    assert all(a.priority == 10 and a.topic == "de.jb23.sauna" for a in alerts)


def test_alert_kinds():
    assert [k.value for k in AlertKind] == [
        "ready", "start_failed", "not_rising", "module_offline", "klafs_login_failed",
        "session_started", "session_ended", "sauna_offline",
    ]


async def test_session_and_offline_alert_texts(dispatcher, store, sent):
    paired(store, apns_token=A1)
    await dispatcher.on_status(
        st("heating", 30), [ev(EventKind.SESSION_STARTED, mode="infrared", target=55)], None
    )
    await dispatcher.on_status(st("off", 70), [ev(EventKind.SESSION_ENDED, duration_minutes=95)], None)
    await dispatcher.on_status(st("offline", None), [ev(EventKind.SAUNA_OFFLINE, None, minutes=16)], None)
    assert [a.payload["aps"]["alert"] for a in sent.alerts()] == [
        {"title": "Saunagang gestartet", "body": "Infrarot · Ziel 55 °C"},
        {"title": "Saunagang beendet", "body": "Nach 95 min ausgeschaltet."},
        {
            "title": "Sauna offline",
            "body": "Seit 16 min keine Verbindung zur Sauna – bitte WLAN-Modul prüfen.",
        },
    ]


async def test_session_and_offline_alerts_respect_prefs(dispatcher, store, sent):
    paired(store, apns_token=A1)
    paired(store, apns_token=A2, prefs={"session_started": False, "session_ended": False, "sauna_offline": False})
    await dispatcher.on_status(
        st("heating", 30), [ev(EventKind.SESSION_STARTED, mode="sauna", target=80)], None
    )
    await dispatcher.on_status(st("off", 70), [ev(EventKind.SESSION_ENDED, duration_minutes=60)], None)
    await dispatcher.on_status(st("offline", None), [ev(EventKind.SAUNA_OFFLINE, None, minutes=15)], None)
    assert [a.token for a in sent.alerts()] == [A1, A1, A1]


async def test_alert_needs_apns_token_and_pref(dispatcher, store, sent):
    paired(store, activity_token=ACT, push_to_start_token=PTS)  # no apns_token
    paired(store, apns_token=A2, prefs={"start_failed": False})
    # only another kind switched off -> this kind falls back to its default (on)
    paired(store, apns_token=A3, prefs={"ready": False})
    await dispatcher.alert("start_failed")
    assert [a.token for a in sent.alerts()] == [A3]


async def test_bridge_status_alerts_once_per_transition(dispatcher, store, sent):
    paired(store, apns_token=A1)
    await dispatcher.on_bridge_status("klafs_login_failed")
    await dispatcher.on_bridge_status("klafs_login_failed")
    await dispatcher.on_bridge_status("klafs_account_locked")
    assert len(sent.alerts()) == 1
    assert sent.alerts()[0].payload["aps"]["alert"] == {
        "title": "Klafs-Anmeldung fehlgeschlagen",
        "body": "Bitte Zugangsdaten des Dienstes prüfen.",
    }
    await dispatcher.on_bridge_status("klafs_unreachable")
    await dispatcher.on_bridge_status("ok")
    assert len(sent.alerts()) == 1
    await dispatcher.on_bridge_status("klafs_account_locked")
    assert len(sent.alerts()) == 2


# --- device selection / errors ---------------------------------------------------------


async def test_revoked_devices_skipped(dispatcher, store, sent):
    dev = paired(
        store, apns_token=A1, push_to_start_token=PTS, activity_token=ACT
    )
    store.revoke_device(dev)
    await dispatcher.on_status(
        st("ready", 80),
        [ev(EventKind.SESSION_STARTED), ev(EventKind.BECAME_READY, heatup_minutes=5, target=80)],
        None,
    )
    await dispatcher.alert("start_failed")
    await dispatcher.refresh_device_push(dev)
    assert sent.all() == []


async def test_bad_device_token_reason_cleared(dispatcher, store, mock_apns):
    mock_apns.routes["apns"].mock(
        return_value=httpx.Response(400, json={"reason": "BadDeviceToken"})
    )
    paired(store, activity_token=ACT)
    await dispatcher.on_status(st("heating", 40), [], None)
    assert store.list_devices()[0].activity_token is None


async def test_other_error_keeps_token(dispatcher, store, mock_apns):
    mock_apns.routes["apns"].mock(
        return_value=httpx.Response(429, json={"reason": "TooManyRequests"})
    )
    paired(store, apns_token=A1)
    await dispatcher.alert("start_failed")
    assert store.list_devices()[0].apns_token == A1


async def test_network_error_does_not_raise(dispatcher, store, mock_apns):
    mock_apns.routes["apns"].mock(side_effect=httpx.ConnectError("boom"))
    paired(store, apns_token=A1, push_to_start_token=PTS, activity_token=ACT)
    await dispatcher.on_status(
        st("heating", 40), [ev(EventKind.SESSION_STARTED), ev(EventKind.NOT_RISING)], None
    )
    await dispatcher.alert("start_failed")
    await dispatcher.on_bridge_status("klafs_login_failed")
    assert store.list_devices()[0].apns_token == A1


async def test_failed_update_is_retried_next_poll(dispatcher, store, mock_apns, sent):
    route = mock_apns.routes["apns"]
    route.mock(side_effect=httpx.ConnectError("boom"))
    paired(store, activity_token=ACT)
    await dispatcher.on_status(st("heating", 40), [], None)
    route.mock(return_value=httpx.Response(200))
    await dispatcher.on_status(st("heating", 40), [], None)
    assert sent.count(ACT) == 2


async def test_alert_reaches_every_device_one_at_a_time(dispatcher, store, mock_apns):
    in_flight = 0
    peak = 0

    async def slow(request):
        nonlocal in_flight, peak
        in_flight += 1
        peak = max(peak, in_flight)
        await asyncio.sleep(0.01)
        in_flight -= 1
        return httpx.Response(200)

    mock_apns.routes["apns"].mock(side_effect=slow)
    for i in range(3):
        paired(store, apns_token=tok(f"A{i}"))
    await dispatcher.alert("start_failed")
    # parallel HTTP/2 streams hung the bridge on the NAS: APNs sends are serialized
    assert peak == 1 and len(mock_apns.calls) == 3


# --- widget refresh ------------------------------------------------------------------


async def test_widget_refresh_throttle(dispatcher, store, sent, clock):
    paired(store, apns_token=A1)
    await dispatcher.on_status(st("heating", 40), [], None)
    bg = sent.background()
    assert len(bg) == 1
    assert bg[0].payload == {"aps": {"content-available": 1}} and bg[0].priority == 5
    assert bg[0].topic == "de.jb23.sauna"

    await dispatcher.on_status(st("heating", 45), [], None)  # temp changed, but < 5 min
    assert len(sent.background()) == 1
    clock.advance(4 * 60)
    await dispatcher.on_status(st("heating", 46), [], None)
    assert len(sent.background()) == 1
    clock.advance(61)
    await dispatcher.on_status(st("heating", 46), [], None)  # 5 min passed, +6 K since last
    assert len(sent.background()) == 2
    clock.advance(10 * 60)
    await dispatcher.on_status(st("heating", 46), [], None)  # no temp change -> nothing
    assert len(sent.background()) == 2
    await dispatcher.on_status(st("ready", 46), [], None)  # state change -> immediately
    assert len(sent.background()) == 3


async def test_widget_refresh_is_global(dispatcher, store, sent):
    paired(store, apns_token=A1)
    paired(store, apns_token=A2)
    await dispatcher.on_status(st("heating", 40), [], None)
    await dispatcher.on_status(st("heating", 41), [], None)
    assert sorted(p.token for p in sent.background()) == [A1, A2]


# --- refresh_device_push -------------------------------------------------------------


async def test_refresh_without_last_status_sends_nothing(dispatcher, store, sent, clock):
    store.open_session(clock.now(), Mode.SAUNA, 80, None)
    dev = paired(store, activity_token=ACT)
    await dispatcher.refresh_device_push(dev)
    assert sent.all() == []


async def test_refresh_without_session_sends_nothing(dispatcher, store, sent):
    await dispatcher.on_status(st("off", 30), [], None)
    dev = paired(store, activity_token=ACT)
    await dispatcher.refresh_device_push(dev)
    assert sent.all() == []


async def test_refresh_with_session_sends_update_to_that_device(dispatcher, store, sent, clock):
    sid = store.open_session(clock.now(), Mode.SAUNA, 80, None)
    store.add_measurement(clock.now(), st("heating", 55), sid)
    forecast = clock.now() + timedelta(minutes=20)
    await dispatcher.on_status(st("heating", 55), [], forecast)
    other = paired(store, activity_token=OTHER)  # noqa: F841
    dev = paired(store, activity_token=NEW)
    await dispatcher.refresh_device_push(dev)
    assert sent.count(OTHER) == 0
    p = sent.only(NEW)
    assert p.payload["aps"]["event"] == "update"
    cs = p.payload["aps"]["content-state"]
    assert cs["current_temperature"] == 55 and cs["recent"] == [55]
    assert cs["forecast_ready_at"] == unix(forecast)


async def test_refresh_device_without_activity_token_sends_nothing(dispatcher, store, sent, clock):
    store.open_session(clock.now(), Mode.SAUNA, 80, None)
    await dispatcher.on_status(st("heating", 55), [], None)
    dev = paired(store, apns_token=A1)
    n = len(sent.all())
    await dispatcher.refresh_device_push(dev)
    assert len(sent.all()) == n


# --- end retries (fix round 1) ---------------------------------------------------------


async def test_failed_end_is_resent_until_accepted(dispatcher, store, mock_apns, sent):
    route = mock_apns.routes["apns"]
    route.mock(side_effect=httpx.ConnectError("boom"))
    paired(store, activity_token=ACT)
    await dispatcher.on_status(st("off", 70), [ev(EventKind.SESSION_ENDED)], None)
    assert sent.count(ACT) == 1
    assert store.list_devices()[0].activity_token == ACT  # survives the failed end

    route.mock(return_value=httpx.Response(200))
    await dispatcher.on_status(st("off", 69), [], None)  # next poll: no session, sauna off
    assert sent.count(ACT) == 2 and sent.last(ACT).payload["aps"]["event"] == "end"
    assert store.list_devices()[0].activity_token is None

    await dispatcher.on_status(st("off", 68), [], None)
    assert sent.count(ACT) == 2  # accepted -> not sent again


async def test_end_rejected_with_server_error_stays_pending(dispatcher, store, mock_apns, sent):
    route = mock_apns.routes["apns"]
    route.mock(return_value=httpx.Response(429, json={"reason": "TooManyRequests"}))
    paired(store, activity_token=ACT)
    await dispatcher.on_status(st("off", 70), [ev(EventKind.SESSION_ENDED)], None)
    await dispatcher.on_status(st("off", 70), [], None)
    assert store.list_devices()[0].activity_token == ACT
    assert [p.payload["aps"]["event"] for p in sent.to(ACT)] == ["end", "end"]


async def test_end_with_dead_token_is_not_resent(dispatcher, store, mock_apns_410, sent):
    paired(store, activity_token=ACT)
    await dispatcher.on_status(st("off", 70), [ev(EventKind.SESSION_ENDED)], None)
    assert store.list_devices()[0].activity_token is None
    await dispatcher.on_status(st("off", 70), [], None)
    assert sent.count(ACT) == 1


async def test_pending_end_blocks_updates_and_refresh(dispatcher, store, mock_apns, sent, clock):
    route = mock_apns.routes["apns"]
    route.mock(side_effect=httpx.ConnectError("boom"))
    dev = paired(store, activity_token=ACT)
    await dispatcher.on_status(st("off", 70), [ev(EventKind.SESSION_ENDED)], None)
    route.mock(side_effect=httpx.ConnectError("still down"))
    # a new session starts before the old end got through
    store.open_session(clock.now(), Mode.SAUNA, 80, None)
    await dispatcher.on_status(st("heating", 40), [], None)
    await dispatcher.refresh_device_push(dev)
    assert [p.payload["aps"]["event"] for p in sent.to(ACT)] == ["end", "end"]


async def test_malformed_stored_token_is_cleared(dispatcher, store, mock_apns):
    paired(store, apns_token="not-a-hex-token")
    await dispatcher.alert("start_failed")
    assert store.list_devices()[0].apns_token is None
    assert not mock_apns.calls


# --- test push -----------------------------------------------------------------------


async def test_test_push_alerts_every_active_device_with_a_token(dispatcher, store, sent):
    with_token = paired(store, apns_token=A1)
    without_token = paired(store)
    revoked = paired(store, apns_token=A2)
    store.revoke_device(revoked)

    results = await dispatcher.send_test()

    assert [(d.id, r.status if r else None) for d, r in results] == [
        (with_token, 200), (without_token, None),
    ]
    alert = sent.only(A1)
    assert alert.payload["aps"]["alert"] == {
        "title": "Test vom Saunameister", "body": "Mitteilungen kommen an. 👍",
    }
    assert sent.count(A2) == 0
