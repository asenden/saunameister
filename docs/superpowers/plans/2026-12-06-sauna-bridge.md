# sauna-bridge (Begleitdienst) – Implementierungsplan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Ein Docker-Dienst, der die Klafs-Cloud abfragt und steuert, Saunagänge aufzeichnet, eine Bereit-Prognose rechnet, Apple-Pushes (Live-Aktivität, Widgets, Mitteilungen) verschickt und der iPhone/iPad-App eine abgesicherte JSON-API bietet.

**Architecture:** Python-asyncio-Dienst (FastAPI) mit einem Poller, der `GetData` in einem Takt von 150 s (aus) bzw. 30 s (aktiv) abruft und jeden Status an einen `SessionTracker` (SQLite) und einen `Dispatcher` (APNs) gibt. Die App spricht nur mit diesem Dienst; jedes Gerät hat ein eigenes Bearer-Token. Starten erfordert eine einmalige Challenge plus PIN oder Passkey (WebAuthn).

**Tech Stack:** Python 3.13, uv, FastAPI + uvicorn, httpx (HTTP/2), SQLite (stdlib `sqlite3`), PyJWT[crypto] (APNs-JWT ES256), `webauthn` (py_webauthn ≥ 2.2), beautifulsoup4, qrcode; Tests: pytest, pytest-asyncio, respx, soft-webauthn.

**Spec:** `docs/superpowers/specs/2026-12-06-klafs-sauna-app-design.md` (Anhang A = Klafs-Protokoll). Dieser Plan deckt §5.1, §5.3 und die Lieferung ab; die App folgt in einem zweiten Plan, der die hier festgelegte API (Task 12) und die Live-Aktivitäts-Nutzdaten (Task 14) verwendet.

## Global Constraints

- Repo-Wurzel: `/Users/asenden/Projekte/klafs`; Dienst unter `bridge/`, Python-Paket `sauna_bridge`. Python **3.13**, Abhängigkeiten über `uv` (`bridge/pyproject.toml`).
- **Nie** Zugangsdaten, PIN, APNs-Schlüssel oder `.env` committen. `.gitignore` enthält `.env`, `bridge/data/`, `bridge/secrets/`, `.superpowers/`.
- Klafs-Basis `https://sauna-app-19.klafs.com`, Header `X-Requested-With: XMLHttpRequest`, User-Agent `Mozilla/5.0 (sauna-bridge)`.
- **Nach einem fehlgeschlagenen Klafs-Login (falsches Passwort / Sicherheitskontrolle) keine weiteren Login-Versuche** bis zum Neustart des Dienstes (Klafs sperrt nach 3 Fehlversuchen).
- **Eine falsche PIN wird nie an Klafs gesendet.** 5 falsche PINs → Starten 15 min gesperrt. **Stoppen ist nie gesperrt.**
- Temperaturbereiche: Sauna 10–100 °C, Sanarium 40–75 °C, Infrarot 20–65 °C; Feuchte-/IR-Stufe 1–10; Helligkeit 1–10.
- Abfragetakt: aus 150 s, aktiv 30 s (`POLL_OFF_SECONDS`, `POLL_ACTIVE_SECONDS`).
- Zeitzone für Startzeiten und Anzeige: `Europe/Berlin`. In der DB alles als ISO-8601-UTC.
- Öffentliche Domain (RP-ID für Passkeys): `sauna.jb23.myds.me`. Bundle-ID der App: `de.jb23.sauna` *(Entscheidung des Planers)*, Team-ID `QTL44NY26P`.
- Container lauscht auf `8080`; Compose veröffentlicht `127.0.0.1:8085:8080` (8081/8082 sind auf der Synology belegt).
- **Tests gegen die echte Sauna nur lesend** (`probe`). Keine Steuerbefehle an die echte Sauna ohne ausdrückliche Zustimmung des Nutzers im Moment des Tests.
- Nutzer-sichtbare Texte (Mitteilungen, Fehlermeldungen) auf Deutsch, Wortlaut wie in Task 14.

## Review Focus

1. **Klafs-Sitzung läuft zwischen zwei Abfragen ab** (JSON `LoginRequired: true` oder Umleitung auf `/Account/Login`) → genau ein erneuter Login, Anfrage wird wiederholt, kein Fehler nach außen. → Task 4, `test_relogin_once_on_login_required` / `test_relogin_on_redirect_to_login_page`.
2. **Klafs-Passwort wurde geändert** → erster Fehl-Login setzt dauerhaft `klafs_login_failed`; danach kein einziger weiterer Login-POST, auch nicht bei Befehlen; eine Mitteilung. → Task 4 `test_bad_credentials_is_sticky`, Task 8 `test_login_failure_sets_bridge_status_and_stops_polling_logins`.
3. **Klafs antwortet auf einen Befehl mit HTML-Fehlerseite, 500 oder Zeitüberschreitung** → API antwortet mit JSON-Fehler (502/503), Dienst läuft weiter. → Task 12 `test_klafs_errors_map_to_json`.
4. **Platzhalterwerte** (141 °C, Feuchte 0 außerhalb Sanarium) → `null`, fließen nicht in Höchsttemperatur, Prognose oder „steigt nicht“ ein. → Task 2 `test_sentinel_temperature_is_none`, Task 6 `test_sentinel_values_do_not_affect_max_or_not_rising`.
5. **Stoppen während Start-Sperre oder offener Start-Challenge** → Stoppen wird ausgeführt, Start-Überwachung abgebrochen. → Task 12 `test_stop_works_while_start_locked`, Task 13 `test_stop_cancels_supervision`.

---

## Dateistruktur

```
bridge/
  pyproject.toml            # uv-Projekt, Abhängigkeiten, pytest-Konfig (asyncio_mode=auto)
  Dockerfile
  docker-compose.yml
  .env.example
  sauna_bridge/
    __init__.py
    __main__.py             # CLI: serve | pair | probe
    config.py               # Settings + load_settings
    clock.py                # Clock-Protokoll, SystemClock, FakeClock (für Tests)
    klafs/
      models.py             # Mode, SaunaState, Light, SaunaStatus, Program, TEMP_RANGES
      programs.py           # parse_programs(html)
      client.py             # KlafsClient + Fehlerklassen
    store.py                # SQLite-Schema und Zugriffe
    tracker.py              # SessionTracker → Events
    forecast.py             # forecast_ready_at
    poller.py               # Poller
    auth/
      devices.py            # Koppeln, Tokens, Bearer-Prüfung
      start_guard.py        # Challenges, PIN, Sperre
      passkeys.py           # WebAuthn
    supervisor.py           # StartSupervisor (Start-Kontrolle)
    notify/
      apns.py               # ApnsClient
      dispatcher.py         # Live-Aktivität, Widgets, Mitteilungen
    api/
      container.py          # Container-Dataclass (alle Dienste)
      schemas.py            # Pydantic-Modelle der API
      app.py                # create_app(container)
  tests/
    fixtures/               # bereits vorhanden: saunaapp.html, change_settings.html, getdata_off.json, login_page.html
    conftest.py
    test_*.py
docs/deploy-synology.md
```

---

### Task 1: Projektgerüst, Konfiguration, Uhr

**Files:**
- Create: `.gitignore`, `bridge/pyproject.toml`, `bridge/.env.example`, `bridge/sauna_bridge/__init__.py`, `bridge/sauna_bridge/config.py`, `bridge/sauna_bridge/clock.py`, `bridge/tests/conftest.py`
- Test: `bridge/tests/test_config.py`

**Interfaces:**
- Produces:
  - `@dataclass(frozen=True) class Settings` mit Feldern: `klafs_username: str`, `klafs_password: str`, `klafs_pin: str`, `klafs_sauna_id: str | None`, `klafs_base_url: str = "https://sauna-app-19.klafs.com"`, `db_path: str = "/data/bridge.db"`, `public_domain: str = "sauna.jb23.myds.me"`, `app_bundle_id: str = "de.jb23.sauna"`, `apple_team_id: str = "QTL44NY26P"`, `apns_key_path: str | None = None`, `apns_key_id: str | None = None`, `apns_env: Literal["sandbox","production"] = "sandbox"`, `poll_off_seconds: int = 150`, `poll_active_seconds: int = 30`, `timezone: str = "Europe/Berlin"`. `__repr__` maskiert Passwort und PIN.
  - `class ConfigError(Exception)`; `def load_settings(env: Mapping[str, str] = os.environ) -> Settings` – Umgebungsvariablen in GROSSBUCHSTABEN gleich den Feldnamen (`KLAFS_USERNAME` …).
  - `class Clock(Protocol): def now(self) -> datetime` (immer tz-aware UTC); `SystemClock`; `FakeClock(start: datetime)` mit `advance(seconds: float)`.
  - `conftest.py`: Fixture `fixtures_dir -> Path`, `fake_clock -> FakeClock` (Start `2026-12-06T16:00:00Z`), `settings -> Settings` (Testwerte, `klafs_pin="2468"`, `db_path=":memory:"` ist **nicht** erlaubt → `tmp_path / "t.db"`).

- [ ] **Step 1: Repo anlegen.** `git init` in `/Users/asenden/Projekte/klafs`, `.gitignore` mit `.env`, `**/.env`, `bridge/data/`, `bridge/secrets/`, `.superpowers/`, `__pycache__/`, `.venv/`. `uv init --package --python 3.13 bridge` (Paketname `sauna_bridge`), Abhängigkeiten laut Tech Stack mit `uv add` / `uv add --dev`. In `pyproject.toml`: `[tool.pytest.ini_options] asyncio_mode = "auto"`, `testpaths = ["tests"]`.

- [ ] **Step 2: Failing tests schreiben** (`bridge/tests/test_config.py`)

```python
def test_load_settings_reads_env():
    s = load_settings({"KLAFS_USERNAME": "u", "KLAFS_PASSWORD": "p", "KLAFS_PIN": "1234"})
    assert s.klafs_username == "u" and s.poll_off_seconds == 150 and s.public_domain == "sauna.jb23.myds.me"

def test_missing_required_lists_all_keys():
    with pytest.raises(ConfigError) as e:
        load_settings({})
    assert "KLAFS_USERNAME" in str(e.value) and "KLAFS_PASSWORD" in str(e.value) and "KLAFS_PIN" in str(e.value)

def test_repr_masks_secrets():
    s = load_settings({"KLAFS_USERNAME": "u", "KLAFS_PASSWORD": "geheim", "KLAFS_PIN": "1234"})
    assert "geheim" not in repr(s) and "1234" not in repr(s)

def test_int_env_parsed():
    s = load_settings({"KLAFS_USERNAME": "u", "KLAFS_PASSWORD": "p", "KLAFS_PIN": "1", "POLL_ACTIVE_SECONDS": "20"})
    assert s.poll_active_seconds == 20
```

- [ ] **Step 3: Test laufen lassen** – `cd bridge && uv run pytest tests/test_config.py -v` → FAIL (Import).
- [ ] **Step 4: `config.py` und `clock.py` implementieren**; `.env.example` mit allen Schlüsseln ohne Werte.
- [ ] **Step 5: Tests grün** – gleicher Befehl → PASS.
- [ ] **Step 6: Commit** – `git add -A && git commit -m "chore: scaffold sauna-bridge service with settings and clock"`

---

### Task 2: Klafs-Statusmodell

**Files:**
- Create: `bridge/sauna_bridge/klafs/__init__.py`, `bridge/sauna_bridge/klafs/models.py`
- Test: `bridge/tests/test_models.py`

**Interfaces:**
- Produces:
  - `class Mode(IntEnum): SAUNA = 1; SANARIUM = 2; INFRARED = 3` mit `api_name` (`"sauna" | "sanarium" | "infrared"`) und `Mode.from_api(name: str) -> Mode`.
  - `class SaunaState(StrEnum): OFF="off"; SCHEDULED="scheduled"; HEATING="heating"; READY="ready"; OFFLINE="offline"`
  - `TEMP_RANGES: dict[Mode, tuple[int, int]] = {SAUNA: (10, 100), SANARIUM: (40, 75), INFRARED: (20, 65)}`
  - `@dataclass(frozen=True) class Light: on: bool; brightness: int`
  - `@dataclass(frozen=True) class SaunaStatus`: `sauna_id: str`, `mode: Mode`, `state: SaunaState`, `connected: bool`, `powered_on: bool`, `current_temperature: int | None`, `current_humidity: int | None`, `target_temperature: int`, `targets: dict[Mode, int]`, `hum_level: int`, `ir_level: int`, `scheduled_start: tuple[int, int] | None`, `bathing_time_set: bool`, `bathing_hours: int`, `bathing_minutes: int`, `remaining_minutes: int | None`, `light: Light`, `sunset: Light`; `@classmethod from_klafs(cls, data: dict) -> SaunaStatus`; Property `is_active -> bool` (= `state in {HEATING, READY}` oder `powered_on`).
  - `@dataclass(frozen=True) class Program: id: str; name: str; mode: Mode; temperature: int; hum_level: int; ir_level: int; is_default: bool`

Ableitungsregeln für `from_klafs` (aus Anhang A):
- `mode` = `selectedMode`; `target_temperature` = Ziel des aktiven Modus aus `selectedSaunaTemperature` / `selectedSanariumTemperature` / `selectedIrTemperature`.
- `state`: `isConnected` falsch → `OFFLINE`; sonst `opStatus == 3` oder `isReadyForUse` → `READY`; `opStatus == 2` → `HEATING`; `opStatus == 1` → `SCHEDULED`; sonst `isPoweredOn` → `HEATING`, sonst `OFF`.
- `current_temperature`: `None`, wenn > 120 oder < -20. `current_humidity`: `None`, wenn Modus ≠ Sanarium oder Wert ≤ 0.
- `scheduled_start` = `(selectedHour, selectedMinute)` nur wenn `timeSelected`. `remaining_minutes` = `remainingBathingHours*60 + remainingBathingMinutes` nur wenn `showRemainingBathingTime`.
- Schlüssel `Success`/`LoginRequired` gehören nicht ins Modell.

- [ ] **Step 1: Failing tests**

```python
def load(fixtures_dir, **override):
    d = json.loads((fixtures_dir / "getdata_off.json").read_text()); d.update(override); return d

def test_parses_off_fixture(fixtures_dir):
    s = SaunaStatus.from_klafs(load(fixtures_dir))
    assert s.mode is Mode.SAUNA and s.state is SaunaState.OFF and s.connected
    assert s.current_temperature == 46 and s.target_temperature == 80
    assert s.targets == {Mode.SAUNA: 80, Mode.SANARIUM: 60, Mode.INFRARED: 45}
    assert s.current_humidity is None and s.scheduled_start is None and s.remaining_minutes is None
    assert s.light == Light(False, 10) and s.sunset == Light(False, 3)

@pytest.mark.parametrize("op,ready,powered,expected", [
    (2, False, True, SaunaState.HEATING), (3, False, True, SaunaState.READY),
    (0, True, True, SaunaState.READY), (1, False, False, SaunaState.SCHEDULED), (0, False, True, SaunaState.HEATING)])
def test_state_mapping(fixtures_dir, op, ready, powered, expected):
    s = SaunaStatus.from_klafs(load(fixtures_dir, opStatus=op, isReadyForUse=ready, isPoweredOn=powered))
    assert s.state is expected

def test_offline_when_not_connected(fixtures_dir):
    assert SaunaStatus.from_klafs(load(fixtures_dir, isConnected=False, opStatus=2)).state is SaunaState.OFFLINE

def test_sentinel_temperature_is_none(fixtures_dir):
    assert SaunaStatus.from_klafs(load(fixtures_dir, currentTemperature=141)).current_temperature is None

def test_sanarium_humidity_and_target(fixtures_dir):
    s = SaunaStatus.from_klafs(load(fixtures_dir, selectedMode=2, saunaSelected=False, sanariumSelected=True, currentHumidity=38))
    assert s.mode is Mode.SANARIUM and s.target_temperature == 60 and s.current_humidity == 38

def test_schedule_and_remaining(fixtures_dir):
    s = SaunaStatus.from_klafs(load(fixtures_dir, timeSelected=True, selectedHour=18, selectedMinute=30,
                                    showRemainingBathingTime=True, remainingBathingHours=2, remainingBathingMinutes=15))
    assert s.scheduled_start == (18, 30) and s.remaining_minutes == 135
```

- [ ] **Step 2:** `uv run pytest tests/test_models.py -v` → FAIL
- [ ] **Step 3:** `models.py` implementieren.
- [ ] **Step 4:** → PASS
- [ ] **Step 5:** `git commit -m "feat(bridge): parse Klafs GetData into SaunaStatus"`

---

### Task 3: Programme aus dem Klafs-HTML lesen

**Files:**
- Create: `bridge/sauna_bridge/klafs/programs.py`
- Test: `bridge/tests/test_programs.py`

**Interfaces:**
- Consumes: `Program`, `Mode` (Task 2)
- Produces: `def parse_programs(html: str) -> list[Program]`

Aufbau (siehe `tests/fixtures/saunaapp.html`): Container `div#iw-sauna-favorites`, `div#iw-sanarium-favorites`, `div#iw-ir-favorites` → Modus. Darin je Programm ein `div.iw-fav-container` mit `id` = Programm-GUID und versteckten `input` mit `id` `fav_Name`, `fav_SelectedTemperature`, `fav_SelectedHumLevel`, `fav_SelectedIrLevel`, `fav_IsDefaultProgram` (`"True"/"False"`). Parser: BeautifulSoup mit `html.parser`.

- [ ] **Step 1: Failing tests**

```python
def test_parses_all_21_programs(fixtures_dir):
    progs = parse_programs((fixtures_dir / "saunaapp.html").read_text())
    assert len(progs) == 21
    assert Counter(p.mode for p in progs) == {Mode.SAUNA: 8, Mode.SANARIUM: 8, Mode.INFRARED: 5}

def test_program_values(fixtures_dir):
    progs = {p.name: p for p in parse_programs((fixtures_dir / "saunaapp.html").read_text())}
    assert progs["Banja-Sauna"].temperature == 100 and progs["Banja-Sauna"].mode is Mode.SAUNA
    assert progs["Tropen"].hum_level == 10 and progs["Tropen"].mode is Mode.SANARIUM
    assert progs["Strong Recovery"].ir_level == 10 and progs["Strong Recovery"].mode is Mode.INFRARED
    assert re.fullmatch(r"[0-9a-f-]{36}", progs["Banja-Sauna"].id)

def test_empty_html_gives_empty_list():
    assert parse_programs("<html></html>") == []
```

- [ ] **Step 2:** → FAIL · **Step 3:** implementieren · **Step 4:** → PASS
- [ ] **Step 5:** `git commit -m "feat(bridge): parse saved Klafs programs from web app HTML"`

---

### Task 4: Klafs-Client

**Files:**
- Create: `bridge/sauna_bridge/klafs/client.py`
- Test: `bridge/tests/test_client.py`

**Interfaces:**
- Consumes: `Settings` (Task 1), `SaunaStatus`, `Program`, `Mode` (Task 2), `parse_programs` (Task 3)
- Produces:
  - Fehler: `class KlafsError(Exception)`; `class KlafsAuthError(KlafsError)` mit `kind: Literal["bad_credentials", "account_locked"]`; `class KlafsUnavailable(KlafsError)` (Netz, Timeout, 5xx, unerwartetes HTML); `class KlafsCommandRejected(KlafsError)` mit `message: str`.
  - `class KlafsClient`:
    - `__init__(self, settings: Settings, http: httpx.AsyncClient | None = None)` (Timeout 20 s, Cookies im Client)
    - `auth_failure: KlafsAuthError | None` (Property)
    - `async login() -> None`
    - `async get_status() -> SaunaStatus`
    - `async get_programs() -> list[Program]` (GET `/SaunaApp`)
    - `async discover_sauna_id() -> str` (GET `/SaunaApp/ChangeSettings`, erste GUID in `tr.iw-sauna-webgrid-row-style`)
    - `async start(scheduled: tuple[int, int] | None) -> None`
    - `async stop() -> None`
    - `async set_mode(mode: Mode) -> None`, `async set_temperature(t: int) -> None`, `async set_humidity_level(level: int) -> None`, `async set_ir_level(level: int) -> None`
    - `async set_bathing_time(enabled: bool, hours: int, minutes: int) -> None`
    - `async set_light(which: Literal["main", "sunset"], on: bool, brightness: int) -> None`
    - `async select_program(p: Program) -> None`, `async add_program(name: str, s: SaunaStatus) -> None`, `async rename_program(program_id: str, name: str) -> None`, `async delete_program(program_id: str) -> None`
  - Sauna-ID: `settings.klafs_sauna_id` oder einmalig per `discover_sauna_id()` beim ersten Bedarf.

Verhalten:
- Login: `GET /Account/Login`, dann `POST /Account/Login` (Form: `UserName`, `Password`, `RememberMe=false`, plus `__RequestVerificationToken`, falls im Formular). Erfolg = Cookie `.ASPXAUTH` vorhanden. Kein Cookie und Antwort enthält „Sicherheitskontrolle“ oder „security check“ → `KlafsAuthError("account_locked")`; sonst → `KlafsAuthError("bad_credentials")`. Ein `KlafsAuthError` wird in `auth_failure` gespeichert; **jeder spätere Aufruf wirft ihn sofort, ohne Netzwerkzugriff**.
- „Nicht angemeldet“ erkannt an: Status 401/403, finaler URL-Pfad `/Account/Login`, oder JSON mit `LoginRequired: true`. Dann **einmal** `login()` und die Anfrage **einmal** wiederholen; erneut „nicht angemeldet“ → `KlafsUnavailable`.
- Befehle: `POST /SaunaApp/<Befehl>`, JSON, Feld `id` = Sauna-ID, Nutzdaten exakt laut Anhang A. Antwort-JSON mit `Success: false` → `KlafsCommandRejected(ErrorMessage)`. 5xx, Timeout, Verbindungsfehler → `KlafsUnavailable`.
- `start(None)` → `StartCabin {pin, time_selected: false, sel_hour: 0, sel_min: 0}`. `start((h, m))` → erst `SetSelectedTime {time_set: true, hours: h, minutes: m}`, dann `StartCabin {pin, time_selected: true, sel_hour: h, sel_min: m}`. PIN = `settings.klafs_pin` (die PIN-Prüfung macht Task 10, nicht der Client).
- `set_light("main"|"sunset", on, b)` → `LightChange {light_id: 1|3, on_off: on, brightness: b, color: 0, switch_on_off: true}`.
- `select_program(p)` → `FavoriteSelected {temp: p.temperature, hum_level: p.hum_level, ir_level: p.ir_level}`, vorher `SetMode`, falls der Programmmodus vom aktuellen abweicht (nachfragen per `get_status()`).
- `add_program(name, s)` → `AddFavorite` mit allen Feldern aus Anhang A + `sunset_on`, `sunset_brightness`; `have_light: true`, `have_colorlight: false`, `have_sunset: true`, `color: 0`, `colorlight_on: false`, `colorlight_brightness: 0`, `description: ""`, Werte aus `s`.

- [ ] **Step 1: Failing tests** (alle mit `respx`, Basis-URL aus `settings`; Fixture `login_page.html` für GET `/Account/Login`)

```python
async def test_login_sets_cookie_and_get_status(client, mock_klafs, fixtures_dir):
    mock_klafs.login_ok(); mock_klafs.getdata(fixtures_dir / "getdata_off.json")
    s = await client.get_status()
    assert s.current_temperature == 46
    assert mock_klafs.login_posts == 1

async def test_bad_credentials_is_sticky(client, mock_klafs):
    mock_klafs.login_fails(body="Ungültige Anmeldung")
    with pytest.raises(KlafsAuthError) as e: await client.get_status()
    assert e.value.kind == "bad_credentials"
    with pytest.raises(KlafsAuthError): await client.stop()
    assert mock_klafs.login_posts == 1

async def test_account_locked_detected(client, mock_klafs):
    mock_klafs.login_fails(body="... Sicherheitskontrolle ...")
    with pytest.raises(KlafsAuthError) as e: await client.get_status()
    assert e.value.kind == "account_locked"

async def test_relogin_once_on_login_required(client, mock_klafs, fixtures_dir):
    mock_klafs.login_ok(); mock_klafs.getdata_sequence([{"LoginRequired": True, "Success": False}, fixtures_dir / "getdata_off.json"])
    await client.get_status()
    assert mock_klafs.login_posts == 2   # erster Login + genau ein erneuter

async def test_relogin_on_redirect_to_login_page(client, mock_klafs, fixtures_dir):
    mock_klafs.login_ok(); mock_klafs.getdata_redirects_to_login_then(fixtures_dir / "getdata_off.json")
    await client.get_status()
    assert mock_klafs.login_posts == 2

async def test_second_login_required_raises_unavailable(client, mock_klafs):
    mock_klafs.login_ok(); mock_klafs.getdata_sequence([{"LoginRequired": True}] * 3)
    with pytest.raises(KlafsUnavailable): await client.get_status()

@pytest.mark.parametrize("call,endpoint,body", [
    (lambda c: c.start(None), "StartCabin", {"pin": "2468", "time_selected": False, "sel_hour": 0, "sel_min": 0}),
    (lambda c: c.stop(), "StopCabin", {}),
    (lambda c: c.set_mode(Mode.INFRARED), "SetMode", {"selected_mode": 3}),
    (lambda c: c.set_temperature(85), "ChangeTemperature", {"temperature": 85}),
    (lambda c: c.set_humidity_level(6), "ChangeHumLevel", {"level": 6}),
    (lambda c: c.set_ir_level(7), "ChangeIRLevel", {"level": 7}),
    (lambda c: c.set_bathing_time(True, 1, 30), "SetBathingTime", {"bathing_time_set": True, "hours": 1, "minutes": 30}),
    (lambda c: c.set_light("sunset", True, 4), "LightChange", {"light_id": 3, "on_off": True, "brightness": 4, "color": 0, "switch_on_off": True}),
    (lambda c: c.rename_program("abc", "Neu"), "ChangeFavorite", {"favorite_id": "abc", "name": "Neu"}),
    (lambda c: c.delete_program("abc"), "DeleteFavorite", {"favorite_id": "abc"}),
])
async def test_command_payloads(client, mock_klafs, call, endpoint, body):
    mock_klafs.login_ok(); mock_klafs.command_ok(endpoint)
    await call(client)
    assert mock_klafs.last_json(endpoint) == {"id": SAUNA_ID, **body}

async def test_scheduled_start_sets_time_first(client, mock_klafs):
    mock_klafs.login_ok(); mock_klafs.command_ok("SetSelectedTime"); mock_klafs.command_ok("StartCabin")
    await client.start((18, 30))
    assert mock_klafs.call_order() == ["SetSelectedTime", "StartCabin"]
    assert mock_klafs.last_json("StartCabin")["time_selected"] is True

async def test_command_rejected(client, mock_klafs):
    mock_klafs.login_ok(); mock_klafs.command_json("ChangeTemperature", {"Success": False, "ErrorMessage": "Wert ungültig"})
    with pytest.raises(KlafsCommandRejected, match="Wert ungültig"): await client.set_temperature(85)

async def test_server_error_is_unavailable(client, mock_klafs):
    mock_klafs.login_ok(); mock_klafs.command_status("StopCabin", 500)
    with pytest.raises(KlafsUnavailable): await client.stop()

async def test_discover_sauna_id(client_without_id, mock_klafs, fixtures_dir):
    mock_klafs.login_ok(); mock_klafs.page("/SaunaApp/ChangeSettings", fixtures_dir / "change_settings.html")
    assert await client_without_id.discover_sauna_id() == "b22373b0-bcd2-4a3a-a1de-f47074499eeb"
```

`mock_klafs` ist ein kleiner Test-Helfer in `tests/klafs_mock.py` auf Basis von `respx` (zählt Login-POSTs, merkt sich JSON-Bodies je Endpunkt und die Aufrufreihenfolge). `SAUNA_ID = "b22373b0-bcd2-4a3a-a1de-f47074499eeb"`.

- [ ] **Step 2:** → FAIL · **Step 3:** Client + `tests/klafs_mock.py` implementieren · **Step 4:** → PASS
- [ ] **Step 5:** `git commit -m "feat(bridge): Klafs cloud client with sticky auth failure and single relogin"`

---

### Task 5: SQLite-Speicher

**Files:**
- Create: `bridge/sauna_bridge/store.py`
- Test: `bridge/tests/test_store.py`

**Interfaces:**
- Consumes: `SaunaStatus`, `Mode` (Task 2)
- Produces: `class Store(path: str)` – öffnet SQLite (WAL, `check_same_thread=False`, ein `threading.Lock` um Schreibzugriffe), legt Schema beim Öffnen an. Datentypen:
  - `@dataclass Point: at: datetime; temperature: int | None; target: int; humidity: int | None`
  - `@dataclass SessionRow: id: int; started_at: datetime; ended_at: datetime | None; mode: Mode; target: int; ready_at: datetime | None; max_temperature: int | None; started_by: int | None`
  - `@dataclass DeviceRow: id: int; name: str; person: str; created_at: datetime; last_seen: datetime | None; apns_token: str | None; push_to_start_token: str | None; activity_token: str | None; prefs: dict[str, bool]; revoked: bool`
  - `@dataclass PasskeyRow: id: int; device_id: int; credential_id: bytes; public_key: bytes; sign_count: int`
- Methoden (alle synchron):
  - Messwerte/Sitzungen: `add_measurement(at, status, session_id) -> None`, `open_session(at, mode, target, started_by) -> int`, `set_session_ready(id, at)`, `bump_session_max(id, temperature)`, `close_session(id, at)`, `open_session_row() -> SessionRow | None`, `list_sessions(limit: int = 50) -> list[SessionRow]` (neueste zuerst, nur geschlossene + offene), `session_points(id) -> list[Point]`, `recent_points(since: datetime) -> list[Point]`, `completed_heatups(mode: Mode, limit: int = 10) -> list[tuple[SessionRow, list[Point]]]` (Sitzungen mit `ready_at`, Punkte bis `ready_at`)
  - Geräte: `create_device(name, person, token_hash, at) -> int`, `device_by_token_hash(h) -> DeviceRow | None` (widerrufene liefern `None`), `list_devices() -> list[DeviceRow]` (ohne widerrufene), `revoke_device(id)`, `touch_device(id, at)`, `update_device_push(id, *, apns_token=UNSET, push_to_start_token=UNSET, activity_token=UNSET, prefs=UNSET)`, `clear_token(token: str)` (setzt jedes Feld mit diesem Token auf NULL)
  - Kopplungscodes: `add_pairing_code(code_hash, expires_at)`, `consume_pairing_code(code_hash, now) -> bool` (einmalig, nicht abgelaufen), `add_pair_failure(at)`, `pair_failures_since(at) -> int`
  - Challenges: `add_challenge(id: str, device_id: int, purpose: Literal["start", "register"], challenge: bytes, expires_at)`, `consume_challenge(id, device_id, purpose, now) -> bytes | None` (einmalig)
  - PIN: `add_pin_failure(at)`, `pin_failures_since(at) -> int`, `clear_pin_failures()`
  - Passkeys: `add_passkey(device_id, credential_id, public_key, sign_count) -> int`, `passkey_by_credential_id(cid) -> PasskeyRow | None` (nur von nicht widerrufenen Geräten), `passkeys_for_device(device_id) -> list[PasskeyRow]`, `update_sign_count(id, n)`
  - Protokoll: `log_event(at, device_id: int | None, action: str, detail: str = "")`
- Standard-`prefs`: `{"ready": True, "start_failed": True, "not_rising": True, "module_offline": True, "klafs_login_failed": True}`

- [ ] **Step 1: Failing tests** – je Gruppe ein Test, u. a.:

```python
def test_session_lifecycle(store, t0, status_heating):
    sid = store.open_session(t0, Mode.SAUNA, 80, started_by=None)
    store.add_measurement(t0, status_heating, sid); store.bump_session_max(sid, 62); store.set_session_ready(sid, t0 + timedelta(minutes=50))
    store.close_session(sid, t0 + timedelta(hours=2))
    row = store.list_sessions()[0]
    assert row.max_temperature == 62 and row.ready_at and row.ended_at and store.open_session_row() is None

def test_pairing_code_single_use(store, t0):
    store.add_pairing_code("h", t0 + timedelta(minutes=10))
    assert store.consume_pairing_code("h", t0) is True
    assert store.consume_pairing_code("h", t0) is False

def test_expired_pairing_code(store, t0):
    store.add_pairing_code("h", t0); assert store.consume_pairing_code("h", t0 + timedelta(seconds=1)) is False

def test_revoked_device_not_found_by_token(store, t0):
    d = store.create_device("iPhone Albrecht", "Albrecht", "hash", t0); store.revoke_device(d)
    assert store.device_by_token_hash("hash") is None and store.list_devices() == []

def test_challenge_single_use_and_bound_to_device(store, t0):
    store.add_challenge("c1", 1, "start", b"n", t0 + timedelta(seconds=60))
    assert store.consume_challenge("c1", 2, "start", t0) is None
    assert store.consume_challenge("c1", 1, "start", t0) == b"n"
    assert store.consume_challenge("c1", 1, "start", t0) is None

def test_clear_token_removes_everywhere(store, t0):
    d = store.create_device("a", "p", "h", t0); store.update_device_push(d, apns_token="X", activity_token="X")
    store.clear_token("X"); row = store.list_devices()[0]
    assert row.apns_token is None and row.activity_token is None
```

- [ ] **Step 2:** → FAIL · **Step 3:** implementieren · **Step 4:** → PASS
- [ ] **Step 5:** `git commit -m "feat(bridge): SQLite store for measurements, sessions, devices, auth state"`

---

### Task 6: Sitzungs-Tracker

**Files:**
- Create: `bridge/sauna_bridge/tracker.py`
- Test: `bridge/tests/test_tracker.py`

**Interfaces:**
- Consumes: `Store`, `Point`, `SessionRow` (Task 5), `SaunaStatus`, `SaunaState` (Task 2), `Clock` (Task 1)
- Produces:
  - `class EventKind(StrEnum): SESSION_STARTED, BECAME_READY, SESSION_ENDED, NOT_RISING, MODULE_OFFLINE`
  - `@dataclass(frozen=True) class Event: kind: EventKind; session_id: int; at: datetime; detail: dict`
  - `class SessionTracker: __init__(store: Store, clock: Clock)`; `ingest(status: SaunaStatus, started_by: int | None = None) -> list[Event]`

Regeln:
- Jeder Aufruf speichert eine Messung (mit `session_id` der offenen Sitzung, sonst `None`).
- Keine offene Sitzung und `status.is_active` → Sitzung öffnen, `SESSION_STARTED` (detail: `mode`, `target`).
- Offene Sitzung, `state == OFFLINE` → Sitzung bleibt offen; einmal je Sitzung `MODULE_OFFLINE`.
- Offene Sitzung, `connected` und nicht `is_active` → schließen, `SESSION_ENDED` (detail: `duration_minutes`).
- Erstes `state == READY` je Sitzung → `set_session_ready`, `BECAME_READY` (detail: `heatup_minutes`, `target`).
- `NOT_RISING` einmal je Sitzung: Zustand `HEATING`, Sitzung ≥ 15 min alt, und (max − min) der gültigen Temperaturen der letzten 15 min < 1.
- Höchsttemperatur nur aus gültigen (nicht-`None`) Werten.

- [ ] **Step 1: Failing tests** (Hilfsfunktion `st(state, temp, **kw)` baut `SaunaStatus` aus der Fixture; `FakeClock`)

```python
def test_start_ready_end_sequence(tracker, clock):
    assert kinds(tracker.ingest(st("off", 24))) == []
    assert kinds(tracker.ingest(st("heating", 25))) == [EventKind.SESSION_STARTED]
    clock.advance(50 * 60); ev = tracker.ingest(st("ready", 80))
    assert kinds(ev) == [EventKind.BECAME_READY] and ev[0].detail["heatup_minutes"] == 50
    clock.advance(60); assert kinds(tracker.ingest(st("off", 79))) == [EventKind.SESSION_ENDED]

def test_offline_keeps_session_open_and_reports_once(tracker, clock):
    tracker.ingest(st("heating", 30))
    assert kinds(tracker.ingest(st("offline", None))) == [EventKind.MODULE_OFFLINE]
    assert tracker.ingest(st("offline", None)) == []
    assert tracker.store.open_session_row() is not None

def test_not_rising_after_15_minutes_flat(tracker, clock):
    tracker.ingest(st("heating", 40))
    for _ in range(31): clock.advance(30); ev = tracker.ingest(st("heating", 40))
    assert EventKind.NOT_RISING in kinds(ev)

def test_rising_temperature_no_alert(tracker, clock):
    for i in range(40): clock.advance(30); ev = tracker.ingest(st("heating", 30 + i))
    assert EventKind.NOT_RISING not in kinds(ev)

def test_sentinel_values_do_not_affect_max_or_not_rising(tracker, clock):
    tracker.ingest(st("heating", 50)); tracker.ingest(st("heating", None))
    assert tracker.store.open_session_row().max_temperature == 50

def test_scheduled_does_not_open_session(tracker):
    assert tracker.ingest(st("scheduled", 22, powered_on=False)) == []
```

- [ ] **Step 2:** → FAIL · **Step 3:** implementieren · **Step 4:** → PASS
- [ ] **Step 5:** `git commit -m "feat(bridge): track sauna sessions and derive events"`

---

### Task 7: Bereit-Prognose

**Files:**
- Create: `bridge/sauna_bridge/forecast.py`
- Test: `bridge/tests/test_forecast.py`

**Interfaces:**
- Consumes: `Point` (Task 5)
- Produces: `READY_MARGIN_K = 3`, `BAND_K = 5`; `def forecast_ready_at(now: datetime, current: int | None, target: int, history: list[list[Point]], recent: list[Point]) -> datetime | None`

Algorithmus (Ziel = `target − READY_MARGIN_K`; `current is None` oder `current >= Ziel` → `None`):
1. **Gelernt:** Für jede Kurve in `history` und jedes 5-K-Band `[b, b+5)` (b Vielfaches von 5): Minuten zwischen dem ersten Punkt ≥ b und dem ersten Punkt ≥ b+5, geteilt durch 5 = min/K. Je Band der Median über alle Kurven. Wenn **jedes** Band zwischen `current` und Ziel einen Median hat: Summe (min/K × Kelvin, die im Band noch zurückzulegen sind) → `now + Summe`.
2. **Sonst linear:** Punkte aus `recent` der letzten 10 min mit Temperatur; Zeitspanne ≥ 5 min und Steigung ≥ 0,1 K/min (lineare Regression) → `now + (Ziel − current) / Steigung`.
3. Sonst `None`.

- [ ] **Step 1: Failing tests**

```python
def curve(start, minutes_per_k, t0, frm=20, to=80):   # gleichmäßige Kurve
    return [Point(t0 + timedelta(minutes=(k - frm) * minutes_per_k), k, 80, None) for k in range(frm, to + 1)]

def test_learned_forecast_uses_median(t0):
    hist = [curve(...) for mpk in (1.0, 1.0, 2.0)]            # Median 1,0 min/K
    assert forecast_ready_at(t0, 47, 80, hist, []) == t0 + timedelta(minutes=30)   # 47 → 77

def test_linear_fallback_without_history(t0):
    recent = [Point(t0 - timedelta(minutes=m), 60 - m // 2, 80, None) for m in range(10, -1, -1)]   # 0,5 K/min
    assert forecast_ready_at(t0, 60, 80, [], recent) == t0 + timedelta(minutes=34)

def test_no_forecast_when_flat(t0):
    recent = [Point(t0 - timedelta(minutes=m), 60, 80, None) for m in range(10, -1, -1)]
    assert forecast_ready_at(t0, 60, 80, [], recent) is None

def test_none_when_already_ready_or_unknown(t0):
    assert forecast_ready_at(t0, 78, 80, [], []) is None
    assert forecast_ready_at(t0, None, 80, [], []) is None
```

- [ ] **Step 2:** → FAIL · **Step 3:** implementieren · **Step 4:** → PASS
- [ ] **Step 5:** `git commit -m "feat(bridge): ready-time forecast from learned heat-ups with linear fallback"`

---

### Task 8: Poller

**Files:**
- Create: `bridge/sauna_bridge/poller.py`
- Test: `bridge/tests/test_poller.py`

**Interfaces:**
- Consumes: `KlafsClient` + Fehler (Task 4), `SessionTracker`, `Event` (Task 6), `forecast_ready_at` (Task 7), `Store` (Task 5), `Settings`, `Clock`
- Produces:
  - `BridgeStatus = Literal["ok", "klafs_login_failed", "klafs_account_locked", "klafs_unreachable"]`
  - `OnStatus = Callable[[SaunaStatus, list[Event], datetime | None], Awaitable[None]]` (Status, Events, Prognose)
  - `class Poller`: `__init__(client, tracker, store, settings, clock, on_status: OnStatus, on_bridge_status: Callable[[BridgeStatus], Awaitable[None]])`; Attribute `latest: SaunaStatus | None`, `latest_at: datetime | None`, `forecast: datetime | None`, `bridge_status: BridgeStatus`; `async poll_once(started_by: int | None = None) -> SaunaStatus | None`; `next_interval() -> float`; `poke() -> None`; `async run_forever() -> None`

Verhalten:
- `poll_once`: `client.get_status()` → `tracker.ingest` → Prognose (`completed_heatups(mode)` + `recent_points(now − 10 min)`; nur bei Zustand `HEATING`) → `on_status(...)`. `bridge_status = "ok"`.
- `KlafsAuthError` → `bridge_status` je nach `kind`; `on_bridge_status` **nur beim Wechsel**; Rückgabe `None`. (Der Client macht danach selbst keine Logins mehr.)
- `KlafsUnavailable` → `"klafs_unreachable"`, Backoff 10, 30, 60, 120, 300 s (zurücksetzen bei Erfolg).
- `next_interval`: aktiv (`latest.is_active` oder `SCHEDULED`) → `poll_active_seconds`, sonst `poll_off_seconds`; bei Backoff der Backoff-Wert.
- `poke()` weckt `run_forever` sofort (asyncio.Event). Ausnahmen in `on_status` werden geloggt, nie weitergereicht.

- [ ] **Step 1: Failing tests** (Fake-Client mit Statusliste; `FakeClock`)

```python
async def test_poll_once_feeds_tracker_and_callback(poller, fake_client, calls):
    fake_client.statuses = [st("heating", 40)]
    await poller.poll_once()
    assert calls[0][1][0].kind is EventKind.SESSION_STARTED and poller.bridge_status == "ok"

def test_intervals(poller):
    poller.latest = st("off", 20); assert poller.next_interval() == 150
    poller.latest = st("heating", 40); assert poller.next_interval() == 30

async def test_login_failure_sets_bridge_status_and_stops_polling_logins(poller, fake_client, bridge_calls):
    fake_client.raise_auth("bad_credentials")
    await poller.poll_once(); await poller.poll_once()
    assert poller.bridge_status == "klafs_login_failed" and bridge_calls == ["klafs_login_failed"]

async def test_unreachable_backoff(poller, fake_client):
    fake_client.raise_unavailable()
    for expected in (10, 30, 60, 120, 300, 300):
        await poller.poll_once(); assert poller.next_interval() == expected

async def test_callback_exception_does_not_kill_poller(poller_with_failing_callback, fake_client):
    fake_client.statuses = [st("off", 20)]
    assert await poller_with_failing_callback.poll_once() is not None
```

- [ ] **Step 2:** → FAIL · **Step 3:** implementieren · **Step 4:** → PASS
- [ ] **Step 5:** `git commit -m "feat(bridge): adaptive poller with backoff and sticky login failure"`

---

### Task 9: Geräte koppeln und authentifizieren

**Files:**
- Create: `bridge/sauna_bridge/auth/__init__.py`, `bridge/sauna_bridge/auth/devices.py`, `bridge/sauna_bridge/__main__.py` (nur Unterbefehl `pair`; `serve`/`probe` folgen in Task 12/15)
- Test: `bridge/tests/test_devices.py`

**Interfaces:**
- Consumes: `Store`, `DeviceRow` (Task 5), `Settings`, `Clock`
- Produces:
  - `def new_token() -> str` (`secrets.token_urlsafe(32)`), `def hash_secret(s: str) -> str` (SHA-256 hex)
  - `@dataclass PairingCode: code: str; expires_at: datetime; qr_payload: str`
  - Fehler: `class PairingError(Exception)`, `class PairingLocked(PairingError)`, `class Unauthorized(Exception)`
  - `class DeviceAuth(store, settings, clock)`: `create_pairing_code() -> PairingCode`; `pair(code: str, name: str, person: str) -> tuple[int, str]` (Geräte-ID, Token); `authenticate(authorization_header: str | None) -> DeviceRow` (aktualisiert `last_seen`)
- Code: 8 Zeichen aus `ABCDEFGHJKMNPQRSTUVWXYZ23456789`, Anzeige `XXXX-XXXX`, Eingabe ohne Bindestrich und Groß-/Kleinschreibung akzeptiert; gültig 10 min; gespeichert nur als Hash. `qr_payload = f"saunabridge://pair?host={public_domain}&code={code}"`.
- Mehr als 10 fehlgeschlagene `pair`-Versuche in 15 min (global) → `PairingLocked`, auch mit gültigem Code.
- CLI `python -m sauna_bridge pair` erzeugt einen Code und gibt Code, Ablaufzeit und den QR-Code als Text (`qrcode`, ASCII) aus.

- [ ] **Step 1: Failing tests**

```python
def test_pair_and_authenticate(auth):
    pc = auth.create_pairing_code()
    dev_id, token = auth.pair(pc.code.lower().replace("-", ""), "iPad", "Mia")
    assert auth.authenticate(f"Bearer {token}").id == dev_id

def test_code_single_use(auth):
    pc = auth.create_pairing_code(); auth.pair(pc.code, "a", "p")
    with pytest.raises(PairingError): auth.pair(pc.code, "b", "p")

def test_expired_code(auth, clock):
    pc = auth.create_pairing_code(); clock.advance(601)
    with pytest.raises(PairingError): auth.pair(pc.code, "a", "p")

def test_bruteforce_lock(auth):
    for _ in range(10):
        with pytest.raises(PairingError): auth.pair("AAAA-AAAA", "x", "y")
    pc = auth.create_pairing_code()
    with pytest.raises(PairingLocked): auth.pair(pc.code, "a", "p")

@pytest.mark.parametrize("header", [None, "", "Bearer", "Bearer falsch", "Basic abc"])
def test_rejects_bad_headers(auth, header):
    with pytest.raises(Unauthorized): auth.authenticate(header)

def test_revoked_token_rejected(auth, store):
    pc = auth.create_pairing_code(); dev_id, token = auth.pair(pc.code, "a", "p"); store.revoke_device(dev_id)
    with pytest.raises(Unauthorized): auth.authenticate(f"Bearer {token}")

def test_qr_payload(auth):
    assert auth.create_pairing_code().qr_payload.startswith("saunabridge://pair?host=sauna.jb23.myds.me&code=")
```

- [ ] **Step 2:** → FAIL · **Step 3:** implementieren · **Step 4:** → PASS
- [ ] **Step 5:** `git commit -m "feat(bridge): device pairing codes, per-device tokens, CLI pair command"`

---

### Task 10: Start-Wächter (Challenge, PIN, Sperre)

**Files:**
- Create: `bridge/sauna_bridge/auth/start_guard.py`
- Test: `bridge/tests/test_start_guard.py`

**Interfaces:**
- Consumes: `Store` (Task 5), `Settings`, `Clock`
- Produces:
  - `PIN_MAX_FAILURES = 5`, `PIN_LOCK_MINUTES = 15`, `CHALLENGE_TTL_SECONDS = 60`
  - `@dataclass Challenge: id: str; nonce: bytes; expires_at: datetime`
  - Fehler: `class StartDenied(Exception)`; `class StartLocked(StartDenied)` mit `until: datetime`; `class WrongPin(StartDenied)` mit `remaining_attempts: int`; `class InvalidChallenge(StartDenied)`
  - `class StartGuard(store, settings, clock)`: `new_challenge(device_id: int, purpose: Literal["start", "register"] = "start") -> Challenge`; `check_pin(device_id: int, challenge_id: str, pin: str, purpose: Literal["start", "register"] = "start") -> None`; `consume(device_id, challenge_id, purpose) -> bytes` (für Passkey-Weg, wirft `InvalidChallenge`); `locked_until() -> datetime | None`
- Reihenfolge in `check_pin`: Sperre prüfen (`StartLocked`) → Challenge verbrauchen (`InvalidChallenge`; **jeder Versuch verbraucht sie**) → PIN mit `hmac.compare_digest` gegen `settings.klafs_pin` → falsch: Fehlversuch speichern, `WrongPin(remaining)`; beim 5. Fehlversuch innerhalb 15 min stattdessen `StartLocked`. Richtig: Fehlversuche löschen.
- Der Wächter ruft **nie** Klafs auf.

- [ ] **Step 1: Failing tests**

```python
def test_correct_pin_passes(guard):
    c = guard.new_challenge(1); guard.check_pin(1, c.id, "2468")

def test_wrong_pin_counts_down_then_locks(guard):
    for remaining in (4, 3, 2, 1):
        c = guard.new_challenge(1)
        with pytest.raises(WrongPin) as e: guard.check_pin(1, c.id, "0000")
        assert e.value.remaining_attempts == remaining
    c = guard.new_challenge(1)
    with pytest.raises(StartLocked): guard.check_pin(1, c.id, "0000")
    c = guard.new_challenge(1)
    with pytest.raises(StartLocked): guard.check_pin(1, c.id, "2468")      # auch richtige PIN gesperrt

def test_lock_expires(guard, clock):
    lock(guard); clock.advance(15 * 60 + 1); c = guard.new_challenge(1); guard.check_pin(1, c.id, "2468")

def test_challenge_reuse_rejected(guard):
    c = guard.new_challenge(1); guard.check_pin(1, c.id, "2468")
    with pytest.raises(InvalidChallenge): guard.check_pin(1, c.id, "2468")

def test_challenge_expired(guard, clock):
    c = guard.new_challenge(1); clock.advance(61)
    with pytest.raises(InvalidChallenge): guard.check_pin(1, c.id, "2468")

def test_challenge_bound_to_device(guard):
    c = guard.new_challenge(1)
    with pytest.raises(InvalidChallenge): guard.check_pin(2, c.id, "2468")
```

- [ ] **Step 2:** → FAIL · **Step 3:** implementieren · **Step 4:** → PASS
- [ ] **Step 5:** `git commit -m "feat(bridge): start guard with one-time challenges and PIN lockout"`

---

### Task 11: Passkeys (WebAuthn)

**Files:**
- Create: `bridge/sauna_bridge/auth/passkeys.py`
- Test: `bridge/tests/test_passkeys.py`

**Interfaces:**
- Consumes: `Store`, `PasskeyRow` (Task 5), `StartGuard` (Task 10), `Settings`
- Produces: `class PasskeyService(store, guard, settings)`:
  - `registration_options(device_id: int, user_name: str, challenge_id: str, pin: str) -> str` – prüft PIN über `guard.check_pin(..., purpose="register")`, erzeugt neue `register`-Challenge, liefert `options_to_json(...)` von `webauthn.generate_registration_options` (RP-ID `public_domain`, RP-Name `Sauna`, `user_id` = Geräte-ID als Bytes, `authenticator_selection` mit `resident_key=REQUIRED`, `user_verification=REQUIRED`). Rückgabe enthält zusätzlich die neue Challenge-ID (JSON-Feld `challenge_id`).
  - `verify_registration(device_id: int, challenge_id: str, credential_json: str) -> int` – `verify_registration_response(expected_origin=f"https://{public_domain}", expected_rp_id=public_domain, require_user_verification=True)`, speichert Passkey, Rückgabe Passkey-ID.
  - `authentication_options(device_id: int) -> tuple[str, str]` – neue `start`-Challenge über `guard.new_challenge`, Rückgabe `(challenge_id, options_json)` aus `generate_authentication_options` (ohne `allow_credentials`, damit jeder Familien-Passkey geht; `user_verification=REQUIRED`).
  - `verify_start(device_id: int, challenge_id: str, credential_json: str) -> int` – Challenge über `guard.consume(..., "start")`, Passkey per `credential_id`, `verify_authentication_response(...)`, Sign-Count aktualisieren; Rückgabe Passkey-ID. Fehler → `InvalidChallenge` bzw. `class PasskeyInvalid(StartDenied)`.
  - `def apple_app_site_association(settings) -> dict` → `{"webcredentials": {"apps": [f"{apple_team_id}.{app_bundle_id}"]}}`

- [ ] **Step 1: Failing tests** – mit `soft_webauthn.SoftWebauthnDevice`; ein Test-Helfer `to_json_credential(dict) -> str` wandelt dessen Bytes-Ausgabe in das base64url-JSON, das py_webauthn erwartet.

```python
def test_register_then_start(passkeys, guard, soft_device):
    c = guard.new_challenge(1, "register")
    opts = json.loads(passkeys.registration_options(1, "Albrecht", c.id, "2468"))
    cred = soft_device.create(to_create_options(opts), "https://sauna.jb23.myds.me")
    pk_id = passkeys.verify_registration(1, opts["challenge_id"], to_json_credential(cred))
    ch_id, aopts = passkeys.authentication_options(1)
    assertion = soft_device.get(to_get_options(json.loads(aopts)), "https://sauna.jb23.myds.me")
    assert passkeys.verify_start(1, ch_id, to_json_credential(assertion)) == pk_id

def test_registration_requires_correct_pin(passkeys, guard):
    c = guard.new_challenge(1, "register")
    with pytest.raises(WrongPin): passkeys.registration_options(1, "x", c.id, "0000")

def test_wrong_origin_rejected(passkeys, guard, registered_soft_device):
    ch_id, aopts = passkeys.authentication_options(1)
    assertion = registered_soft_device.get(to_get_options(json.loads(aopts)), "https://evil.example")
    with pytest.raises(PasskeyInvalid): passkeys.verify_start(1, ch_id, to_json_credential(assertion))

def test_assertion_cannot_be_replayed(passkeys, registered_soft_device):
    ch_id, aopts = passkeys.authentication_options(1)
    a = to_json_credential(registered_soft_device.get(to_get_options(json.loads(aopts)), "https://sauna.jb23.myds.me"))
    passkeys.verify_start(1, ch_id, a)
    with pytest.raises(InvalidChallenge): passkeys.verify_start(1, ch_id, a)

def test_aasa(settings):
    assert apple_app_site_association(settings) == {"webcredentials": {"apps": ["QTL44NY26P.de.jb23.sauna"]}}
```

- [ ] **Step 2:** → FAIL · **Step 3:** implementieren (Testhelfer in `tests/webauthn_helpers.py`) · **Step 4:** → PASS
- [ ] **Step 5:** `git commit -m "feat(bridge): passkey registration and start verification"`

---

### Task 12: HTTP-API

**Files:**
- Create: `bridge/sauna_bridge/api/__init__.py`, `api/container.py`, `api/schemas.py`, `api/app.py`; `__main__.py` um `serve` erweitern
- Test: `bridge/tests/test_api.py`

**Interfaces:**
- Consumes: alles aus Tasks 2–11; `StartSupervisor` (Task 13) und `Dispatcher` (Task 14) nur über die Protokolle `Supervisor` (`started(scheduled, device_id)`, `stopped()`) und `Notifier` (`async refresh_device_push(device_id)`) – in Tests Fakes.
- Produces:
  - `@dataclass class Container: settings, clock, store, client, tracker, poller, devices: DeviceAuth, guard: StartGuard, passkeys: PasskeyService, supervisor, notifier`
  - `def create_app(c: Container) -> FastAPI` (Lifespan startet `poller.run_forever()` nur, wenn `c.settings` nicht `testing`; Tests rufen `poll_once` selbst)
  - CLI `python -m sauna_bridge serve` → uvicorn `0.0.0.0:8080`, `proxy_headers=True`.

**API v1** (alle Pfade unter `/api/v1`, außer markiert; Auth = `Authorization: Bearer <token>`; Fehler immer JSON `{"error": <code>, ...}`):

| Methode & Pfad | Body | Antwort | Auth |
|---|---|---|---|
| `GET /healthz` (ohne Präfix) | – | `{"ok": true}` | keine |
| `GET /.well-known/apple-app-site-association` (ohne Präfix) | – | AASA-JSON | keine |
| `POST /pair` | `{"code","device_name","person"}` | `{"device_id","token"}` | keine |
| `GET /status` | – | `StatusDTO` | Gerät |
| `POST /control/mode` | `{"mode": "sauna"\|"sanarium"\|"infrared"}` | `StatusDTO` | Gerät |
| `POST /control/temperature` | `{"temperature": int}` (Bereich des **aktuellen** Modus) | `StatusDTO` | Gerät |
| `POST /control/humidity` | `{"level": 1..10}` | `StatusDTO` | Gerät |
| `POST /control/ir-level` | `{"level": 1..10}` | `StatusDTO` | Gerät |
| `POST /control/bathing-time` | `{"set": bool, "hours": 0..12, "minutes": 0..59}` | `StatusDTO` | Gerät |
| `POST /control/light` | `{"light": "main"\|"sunset", "on": bool, "brightness": 1..10}` | `StatusDTO` | Gerät |
| `POST /control/stop` | – | `StatusDTO` | Gerät |
| `POST /start/challenge` | – | `{"challenge_id","expires_at","passkey_options": <json-string\|null>}` (Passkey-Optionen nur, wenn irgendein Passkey existiert) | Gerät |
| `POST /start` | `{"challenge_id", "method": "pin"\|"passkey", "pin"?: str, "credential"?: str, "at"?: "HH:MM"}` | `StatusDTO` | Gerät |
| `POST /passkeys/challenge` | – | `{"challenge_id","expires_at"}` (purpose `register`) | Gerät |
| `POST /passkeys/options` | `{"challenge_id","pin","user_name"}` | Registrierungsoptionen (JSON) | Gerät |
| `POST /passkeys` | `{"challenge_id","credential"}` | `{"passkey_id"}` | Gerät |
| `GET /programs` | – | `[{"id","name","mode","temperature","hum_level","ir_level","is_default"}]` | Gerät |
| `POST /programs` | `{"name"}` (aus aktuellen Einstellungen) | Programmliste | Gerät |
| `POST /programs/{id}/select` | – | `StatusDTO` | Gerät |
| `PATCH /programs/{id}` | `{"name"}` | Programmliste | Gerät |
| `DELETE /programs/{id}` | – | Programmliste | Gerät |
| `GET /sessions?limit=50` | – | `[{"id","started_at","ended_at","mode","target","ready_at","heatup_minutes","max_temperature"}]` | Gerät |
| `GET /sessions/{id}` | – | Sitzung + `"points": [{"at","temperature","target","humidity"}]` | Gerät |
| `POST /pairing-codes` | – | `{"code","expires_at","qr_payload"}` | Gerät |
| `GET /devices` | – | `[{"id","name","person","last_seen","is_me"}]` | Gerät |
| `DELETE /devices/{id}` | – | `204` | Gerät |
| `PUT /devices/me/push` | `{"apns_token"?, "push_to_start_token"?, "activity_token"?, "prefs"?: {kind: bool}}` | `204` | Gerät |

`StatusDTO` (exakt, wird vom App-Plan übernommen; Zeiten ISO-8601 mit Zeitzone `Europe/Berlin`):

```json
{"mode": "sauna", "state": "heating", "connected": true,
 "current_temperature": 62, "current_humidity": null, "target_temperature": 80,
 "targets": {"sauna": 80, "sanarium": 60, "infrared": 45},
 "hum_level": 0, "ir_level": 0, "scheduled_start": null,
 "bathing_time": {"set": false, "hours": 2, "minutes": 15}, "remaining_minutes": null,
 "light": {"on": false, "brightness": 10}, "sunset": {"on": false, "brightness": 3},
 "session": {"id": 12, "started_at": "2026-12-06T17:50:00+01:00", "ready_at": null},
 "forecast_ready_at": "2026-12-06T18:42:00+01:00",
 "updated_at": "2026-12-06T17:56:10+01:00", "bridge_status": "ok"}
```
Vor dem ersten erfolgreichen Abruf: `503 {"error": "no_data_yet", "bridge_status": ...}`.

Verhalten:
- Jeder Steuerbefehl: Klafs-Befehl → `await poller.poll_once(started_by=device)` → frisches `StatusDTO`. Protokolleintrag (`log_event`) mit Geräte-ID für `start`, `stop`, `control/*`, `programs/*`, `devices` (DELETE).
- `/start`: `method=pin` → `guard.check_pin`; `method=passkey` → `passkeys.verify_start`; dann `client.start(at)`; `supervisor.started(at, device_id)`. `at` wird in `Europe/Berlin` interpretiert; liegt es in der Vergangenheit des heutigen Tages, ist es der nächste Tag (Klafs-Verhalten) – die API nimmt `HH:MM` unverändert entgegen.
- `/control/stop`: **keine** Prüfung außer Geräte-Token; `supervisor.stopped()` **vor** dem Klafs-Aufruf; Klafs-Fehler werden gemeldet.
- Fehlerabbildung: `Unauthorized` 401 `unauthorized` · `PairingError` 400 `pairing_failed` · `PairingLocked` 429 `pairing_locked` · `StartLocked` 423 `start_locked` + `until` · `WrongPin` 403 `wrong_pin` + `remaining_attempts` · `InvalidChallenge` 409 `invalid_challenge` · `PasskeyInvalid` 403 `passkey_invalid` · `KlafsAuthError` 503 `klafs_login_failed`/`klafs_account_locked` · `KlafsUnavailable` 503 `klafs_unreachable` · `KlafsCommandRejected` 502 `klafs_rejected` + `message` · Validierung 422 `invalid_value` + `detail` (deutscher Text, z. B. „Temperatur für Sanarium: 40–75 °C“).
- `PUT /devices/me/push` speichert Tokens/Prefs und ruft `notifier.refresh_device_push(device_id)` (Task 14 nutzt das, um einer neu gemeldeten Live-Aktivität sofort den aktuellen Stand zu schicken).

- [ ] **Step 1: Failing tests** (`httpx.AsyncClient(transport=ASGITransport(app))`, Fake-`KlafsClient`, echte `Store`/`DeviceAuth`/`StartGuard`, Fakes für Supervisor/Notifier). Mindestens:

```python
async def test_status_requires_token(api):            assert (await api.get("/api/v1/status")).status_code == 401
async def test_status_ok(api, auth_headers, polled):  r = await api.get("/api/v1/status", headers=auth_headers); assert r.json()["state"] == "off" and r.json()["targets"]["infrared"] == 45
async def test_no_data_yet(api, auth_headers):        assert (await api.get("/api/v1/status", headers=auth_headers)).json()["error"] == "no_data_yet"

@pytest.mark.parametrize("mode,temp,ok", [("sauna", 100, True), ("sauna", 101, False), ("sanarium", 39, False), ("infrared", 65, True), ("infrared", 66, False)])
async def test_temperature_range_follows_current_mode(api, auth_headers, fake_client, mode, temp, ok):
    fake_client.set_mode_now(mode)
    r = await api.post("/api/v1/control/temperature", json={"temperature": temp}, headers=auth_headers)
    assert (r.status_code == 200) is ok and (ok or r.json()["error"] == "invalid_value")

async def test_start_with_pin(api, auth_headers, fake_client, supervisor):
    ch = (await api.post("/api/v1/start/challenge", headers=auth_headers)).json()
    r = await api.post("/api/v1/start", json={"challenge_id": ch["challenge_id"], "method": "pin", "pin": "2468"}, headers=auth_headers)
    assert r.status_code == 200 and fake_client.calls[-2:] == [("start", None), ("get_status",)] and supervisor.started_calls

async def test_wrong_pin_never_reaches_klafs(api, auth_headers, fake_client):
    ch = (await api.post("/api/v1/start/challenge", headers=auth_headers)).json()
    r = await api.post("/api/v1/start", json={"challenge_id": ch["challenge_id"], "method": "pin", "pin": "0000"}, headers=auth_headers)
    assert r.status_code == 403 and r.json()["remaining_attempts"] == 4 and not any(c[0] == "start" for c in fake_client.calls)

async def test_stop_works_while_start_locked(api, auth_headers, fake_client, lock_start, supervisor):
    r = await api.post("/api/v1/control/stop", headers=auth_headers)
    assert r.status_code == 200 and ("stop",) in fake_client.calls and supervisor.stopped_calls == 1

async def test_scheduled_start(api, auth_headers, fake_client):
    ch = (await api.post("/api/v1/start/challenge", headers=auth_headers)).json()
    await api.post("/api/v1/start", json={"challenge_id": ch["challenge_id"], "method": "pin", "pin": "2468", "at": "18:30"}, headers=auth_headers)
    assert ("start", (18, 30)) in fake_client.calls

@pytest.mark.parametrize("exc,status,code", [(KlafsUnavailable(), 503, "klafs_unreachable"), (KlafsCommandRejected("x"), 502, "klafs_rejected"), (KlafsAuthError("bad_credentials"), 503, "klafs_login_failed")])
async def test_klafs_errors_map_to_json(api, auth_headers, fake_client, exc, status, code):
    fake_client.fail_next("set_ir_level", exc)
    r = await api.post("/api/v1/control/ir-level", json={"level": 3}, headers=auth_headers)
    assert r.status_code == status and r.json()["error"] == code

async def test_pair_flow_and_revoke(api, auth_headers, container):
    code = (await api.post("/api/v1/pairing-codes", headers=auth_headers)).json()["code"]
    new = (await api.post("/api/v1/pair", json={"code": code, "device_name": "iPad", "person": "Mia"})).json()
    devs = (await api.get("/api/v1/devices", headers=auth_headers)).json(); assert len(devs) == 2
    await api.delete(f"/api/v1/devices/{new['device_id']}", headers=auth_headers)
    assert (await api.get("/api/v1/status", headers={"Authorization": f"Bearer {new['token']}"})).status_code == 401

async def test_aasa_public(api):
    assert (await api.get("/.well-known/apple-app-site-association")).json()["webcredentials"]["apps"] == ["QTL44NY26P.de.jb23.sauna"]

async def test_events_logged_with_device(api, auth_headers, container):
    await api.post("/api/v1/control/stop", headers=auth_headers)
    assert container.store.last_event().action == "stop" and container.store.last_event().device_id is not None
```
(`store.last_event()` als kleine Testhilfe in `Store` ergänzen.)

- [ ] **Step 2:** → FAIL · **Step 3:** implementieren · **Step 4:** → PASS (`uv run pytest -v`, alle Tests)
- [ ] **Step 5:** `git commit -m "feat(bridge): authenticated JSON API for app control, start and pairing"`

---

### Task 13: Start-Überwachung

**Files:**
- Create: `bridge/sauna_bridge/supervisor.py`
- Test: `bridge/tests/test_supervisor.py`

**Interfaces:**
- Consumes: `KlafsClient.start` (Task 4), `Poller.poll_once`/`latest` (Task 8), `Store.log_event` (Task 5), `Clock`; Alarm über `Callable[[str], Awaitable[None]]` (`alert("start_failed")`, umgesetzt in Task 14)
- Produces: `RETRY_AFTER_SECONDS = 180`, `GIVE_UP_AFTER_SECONDS = 360`; `class StartSupervisor(client, poller, store, alert, sleep=asyncio.sleep)`: `started(scheduled: tuple[int, int] | None, device_id: int) -> None` (startet Task, bricht vorherigen ab), `stopped() -> None`, `async wait_idle() -> None` (für Tests)

Verhalten: nach 180 s `poll_once`; **Erfolg** = Zustand `HEATING`/`READY`, `powered_on`, oder (bei Vorwahl) `SCHEDULED`. Kein Erfolg → `client.start(scheduled)` **ein einziges Mal** erneut, `log_event(…, "start_retry")`; nach weiteren 180 s erneut prüfen; kein Erfolg → `alert("start_failed")`. `stopped()` bricht jederzeit ab (kein Retry nach Stopp).

- [ ] **Step 1: Failing tests** (`sleep` als sofort zurückkehrender Fake, der die Wartezeiten aufzeichnet)

```python
async def test_success_no_retry(sup, fake_client, fake_poller):
    fake_poller.next = [st("heating", 30)]; sup.started(None, 1); await sup.wait_idle()
    assert fake_client.start_calls == [] and alerts == []

async def test_retry_once_then_alert(sup, fake_client, fake_poller, alerts):
    fake_poller.next = [st("off", 20), st("off", 20)]; sup.started(None, 1); await sup.wait_idle()
    assert fake_client.start_calls == [None] and alerts == ["start_failed"]

async def test_retry_succeeds(sup, fake_client, fake_poller, alerts):
    fake_poller.next = [st("off", 20), st("heating", 25)]; sup.started(None, 1); await sup.wait_idle()
    assert fake_client.start_calls == [None] and alerts == []

async def test_scheduled_counts_as_success(sup, fake_poller, fake_client):
    fake_poller.next = [st("scheduled", 20, powered_on=False)]; sup.started((18, 30), 1); await sup.wait_idle()
    assert fake_client.start_calls == []

async def test_stop_cancels_supervision(sup, fake_client, fake_poller, alerts):
    fake_poller.next = [st("off", 20)] * 2; sup.started(None, 1); sup.stopped(); await sup.wait_idle()
    assert fake_client.start_calls == [] and alerts == []
```

- [ ] **Step 2:** → FAIL · **Step 3:** implementieren · **Step 4:** → PASS
- [ ] **Step 5:** `git commit -m "feat(bridge): verify remote start and retry once"`

---

### Task 14: APNs und Dispatcher

**Files:**
- Create: `bridge/sauna_bridge/notify/__init__.py`, `notify/apns.py`, `notify/dispatcher.py`
- Test: `bridge/tests/test_apns.py`, `bridge/tests/test_dispatcher.py`

**Interfaces:**
- Consumes: `Settings`, `Clock`, `Store`/`DeviceRow` (Task 5), `SaunaStatus` (Task 2), `Event`/`EventKind` (Task 6), `BridgeStatus` (Task 8)
- Produces:
  - `@dataclass ApnsResult: status: int; reason: str | None`
  - `class ApnsClient(settings, clock, http: httpx.AsyncClient | None = None)`: `async send(token: str, payload: dict, *, push_type: Literal["alert", "background", "liveactivity"], priority: int) -> ApnsResult`. Host `api.sandbox.push.apple.com` bzw. `api.push.apple.com` (`apns_env`), Pfad `/3/device/{token}`, HTTP/2. Header: `authorization: bearer <JWT>` (ES256, `iss` = Team-ID, `iat`, Header `kid` = Key-ID; 50 min wiederverwenden), `apns-push-type`, `apns-priority`, `apns-topic` = Bundle-ID bzw. `<bundle>.push-type.liveactivity`. Ohne konfigurierten Schlüssel: nichts senden, `ApnsResult(0, "disabled")`.
  - `class AlertKind(StrEnum): READY="ready"; START_FAILED="start_failed"; NOT_RISING="not_rising"; MODULE_OFFLINE="module_offline"; KLAFS_LOGIN_FAILED="klafs_login_failed"`
  - `class Dispatcher(store, apns, settings, clock)`: `async on_status(status, events, forecast) -> None`; `async on_bridge_status(bs: BridgeStatus) -> None`; `async alert(kind: str, **fmt) -> None`; `async refresh_device_push(device_id: int) -> None`
  - Live-Aktivität: `attributes-type` = `"SaunaActivityAttributes"`, `attributes` = `{"name": "Sauna"}`. **`content-state`** (exakt, vom App-Plan übernommen):
    ```json
    {"mode": "sauna", "state": "heating", "current_temperature": 62, "target_temperature": 80,
     "humidity": null, "remaining_minutes": null, "forecast_ready_at": 1796579400,
     "ready_since": null, "recent": [40, 43, 46, 49, 52, 55, 58, 60, 62]}
    ```
    (Zeiten als Unix-Sekunden; `recent` = gültige Temperaturen der laufenden Sitzung, auf höchstens 30 Werte gleichmäßig ausgedünnt.)

Regeln:
- `SESSION_STARTED` → an jedes Gerät mit `push_to_start_token`: `{"aps": {"timestamp", "event": "start", "content-state", "attributes-type", "attributes", "alert": {"title": "Sauna heizt auf", "body": "Ziel {target} °C"}}}`, Priorität 10.
- Update an jedes Gerät mit `activity_token`, wenn Zustand gewechselt (Priorität 10) **oder** |Temperatur − zuletzt gesendet| ≥ 1 (Priorität 5) **oder** ≥ 60 s seit letztem Update (Priorität 5). `"event": "update"`, `"stale-date"` = jetzt + 180 s.
- `SESSION_ENDED` → `"event": "end"`, `"dismissal-date"` = jetzt + 300 s; danach `activity_token` der Geräte löschen.
- Widget-Auffrischung: Hintergrund-Push `{"aps": {"content-available": 1}}`, Priorität 5, an Geräte mit `apns_token`, bei Zustandswechsel sofort, sonst höchstens alle 5 min bei Temperaturänderung ≥ 1.
- Mitteilungen (Push-Typ `alert`, Priorität 10, nur an Geräte mit `prefs[kind] == True`), Texte **exakt**:
  - `ready`: „Sauna ist bereit 🔥“ / „{target} °C erreicht · nach {minutes} min aufgeheizt“ (aus `BECAME_READY`)
  - `start_failed`: „Start nicht angekommen“ / „Die Sauna heizt nicht. Bitte Bedienteil prüfen (Schlüsselschalter?).“
  - `not_rising`: „Temperatur steigt nicht“ / „Seit 15 min kein Anstieg – bitte Sauna prüfen.“
  - `module_offline`: „WLAN-Modul offline“ / „Die Sauna läuft, sendet aber keine Werte mehr.“
  - `klafs_login_failed`: „Klafs-Anmeldung fehlgeschlagen“ / „Bitte Zugangsdaten des Dienstes prüfen.“ (aus `on_bridge_status` bei `klafs_login_failed` oder `klafs_account_locked`)
- APNs-Antwort 410 oder `reason` ∈ {`BadDeviceToken`, `Unregistered`, `ExpiredToken`} → `store.clear_token(token)`. Andere Fehler loggen, nie werfen.
- `refresh_device_push(device_id)`: Hat das Gerät ein `activity_token` und läuft eine Sitzung → sofort ein Update an dieses Gerät.

- [ ] **Step 1: Failing tests** (`respx` für APNs; Testschlüssel per `cryptography` erzeugt)

```python
async def test_apns_headers_and_jwt(apns, mock_apns, ec_public_key):
    await apns.send("tok", {"aps": {}}, push_type="liveactivity", priority=5)
    req = mock_apns.calls.last.request
    assert req.url.host == "api.sandbox.push.apple.com" and req.url.path == "/3/device/tok"
    assert req.headers["apns-topic"] == "de.jb23.sauna.push-type.liveactivity" and req.headers["apns-priority"] == "5"
    claims = jwt.decode(req.headers["authorization"].split()[1], ec_public_key, algorithms=["ES256"])
    assert claims["iss"] == "QTL44NY26P"

async def test_session_start_sends_push_to_start(dispatcher, store, sent):
    dev = paired(store, push_to_start_token="PTS")
    await dispatcher.on_status(st("heating", 30), [ev(EventKind.SESSION_STARTED)], None)
    p = sent.only(token="PTS")
    assert p.payload["aps"]["event"] == "start" and p.payload["aps"]["attributes-type"] == "SaunaActivityAttributes"
    assert p.payload["aps"]["content-state"]["target_temperature"] == 80

async def test_update_throttling(dispatcher, store, sent, clock):
    paired(store, activity_token="ACT"); await dispatcher.on_status(st("heating", 40), [], None)
    await dispatcher.on_status(st("heating", 40), [], None); assert sent.count("ACT") == 1        # nichts Neues
    await dispatcher.on_status(st("heating", 41), [], None); assert sent.count("ACT") == 2        # +1 K
    clock.advance(61); await dispatcher.on_status(st("heating", 41), [], None); assert sent.count("ACT") == 3

async def test_ready_alert_respects_prefs(dispatcher, store, sent):
    paired(store, apns_token="A1"); paired(store, apns_token="A2", prefs={"ready": False})
    await dispatcher.on_status(st("ready", 80), [ev(EventKind.BECAME_READY, heatup_minutes=52, target=80)], None)
    alerts = sent.alerts()
    assert [a.token for a in alerts] == ["A1"] and alerts[0].payload["aps"]["alert"] == {"title": "Sauna ist bereit 🔥", "body": "80 °C erreicht · nach 52 min aufgeheizt"}

async def test_end_clears_activity_tokens(dispatcher, store, sent):
    paired(store, activity_token="ACT"); await dispatcher.on_status(st("off", 70), [ev(EventKind.SESSION_ENDED)], None)
    assert sent.last("ACT").payload["aps"]["event"] == "end" and store.list_devices()[0].activity_token is None

async def test_bad_token_cleared(dispatcher, store, mock_apns_410):
    paired(store, apns_token="DEAD"); await dispatcher.alert("start_failed")
    assert store.list_devices()[0].apns_token is None

async def test_disabled_without_key(dispatcher_no_key, store):
    paired(store, apns_token="A1"); await dispatcher_no_key.alert("start_failed")   # wirft nicht, sendet nichts
```

- [ ] **Step 2:** → FAIL · **Step 3:** implementieren · **Step 4:** → PASS
- [ ] **Step 5:** `git commit -m "feat(bridge): APNs client and dispatcher for live activity, widgets and alerts"`

---

### Task 15: Zusammenbau, Container, Live-Probe, Synology-Anleitung

**Files:**
- Modify: `bridge/sauna_bridge/__main__.py` (Unterbefehle `serve`, `pair`, `probe`; `serve` baut `Container` aus `load_settings()` und verdrahtet: `Poller.on_status` → `Dispatcher.on_status`, `on_bridge_status` → `Dispatcher.on_bridge_status`, `StartSupervisor.alert` → `Dispatcher.alert`, API-`notifier` = `Dispatcher`)
- Create: `bridge/Dockerfile`, `bridge/docker-compose.yml`, `docs/deploy-synology.md`
- Test: `bridge/tests/test_wiring.py`

**Interfaces:**
- Consumes: alles
- Produces: `def build_container(settings: Settings, clock: Clock = SystemClock()) -> Container`; CLI `probe`: ein Login, `get_status()`, `get_programs()`, Ausgabe einer Zusammenfassung (Modus, Zustand, Ist/Soll, Anzahl Programme je Modus) – **nur lesend**.

- [ ] **Step 1: Failing test**

```python
async def test_wiring_end_to_end(tmp_path, fake_klafs_http, mock_apns):
    c = build_container(test_settings(tmp_path, apns_key=True))
    paired_device(c, activity_token="ACT", push_to_start_token="PTS")
    fake_klafs_http.status_sequence([off(24), heating(30)])
    await c.poller.poll_once(); await c.poller.poll_once()
    assert mock_apns.sent_to("PTS")[0]["aps"]["event"] == "start"
```

- [ ] **Step 2:** → FAIL · **Step 3:** `build_container` + CLI implementieren · **Step 4:** `uv run pytest -v` → alle PASS
- [ ] **Step 5: Dockerfile** – Basis `python:3.13-slim`, uv-Install der Abhängigkeiten (`uv sync --frozen --no-dev`), Nutzer `bridge` (UID 1000), `VOLUME /data`, `EXPOSE 8080`, `HEALTHCHECK` per `python -c` gegen `http://127.0.0.1:8080/healthz`, `CMD ["python", "-m", "sauna_bridge", "serve"]`.
- [ ] **Step 6: docker-compose.yml** – Service `sauna-bridge`, `build: .`, `platform: linux/amd64`, `env_file: .env`, `environment: TZ=Europe/Berlin, DB_PATH=/data/bridge.db, APNS_KEY_PATH=/run/secrets/apns.p8`, `volumes: ./data:/data, ./secrets/apns.p8:/run/secrets/apns.p8:ro`, `ports: "127.0.0.1:8085:8080"`, `restart: unless-stopped`.
- [ ] **Step 7: Lokal bauen** – `cd bridge && docker compose build` → Erfolg.
- [ ] **Step 8: Live-Probe gegen echte Klafs-Cloud (nur lesend)** – Nutzer legt `bridge/.env` an (Vorlage `.env.example`; nie committen). `docker compose run --rm sauna-bridge python -m sauna_bridge probe` → Erwartet: Modus, Zustand `off`/…, Ist/Soll-Temperatur plausibel, „21 Programme (8/8/5)“. **Kein Steuerbefehl.** Schlägt der Login fehl: sofort stoppen und den Nutzer fragen (Kontosperre!).
- [ ] **Step 9: Lokaler Gesamtlauf** – `docker compose up -d`; `curl -s localhost:8085/healthz` → `{"ok":true}`; `docker compose run --rm sauna-bridge python -m sauna_bridge pair` → Code; mit `curl` koppeln und `GET /api/v1/status` → `StatusDTO` mit echten Werten. Danach `docker compose down`.
- [ ] **Step 10: `docs/deploy-synology.md`** (deutsch, Schritt für Schritt): Voraussetzung „Synology abgesichert (DSM aktuell, 2FA, keine Hintertür)“; Ordner `/volume1/docker/sauna-bridge` mit `.env`, `secrets/apns.p8`, `data/`; Projekt im Container Manager aus `docker-compose.yml`; DSM-Reverse-Proxy `https://sauna.jb23.myds.me:443` → `http://localhost:8085` (HSTS an, WebSocket nicht nötig); Let's-Encrypt-Zertifikat für `sauna.jb23.myds.me` und Zuordnung im Reverse-Proxy; Prüfen, dass Port 443 bereits weitergeleitet ist (Paperless) – keine neue Portfreigabe nötig; DSM-Firewall: 443 erlauben, 8085 **nicht** von außen; Test: `curl https://sauna.jb23.myds.me/healthz` und `/.well-known/apple-app-site-association`; erstes Gerät koppeln per `docker exec … python -m sauna_bridge pair`; APNs-Schlüssel (.p8) im Apple-Developer-Konto anlegen (Keys → Apple Push Notifications service), Key-ID und Team-ID in `.env`; Umstellen `APNS_ENV=production`, sobald die App per TestFlight statt Xcode installiert ist.
- [ ] **Step 11: Commit** – `git add -A && git commit -m "feat(bridge): container wiring, Docker image, live probe, Synology deployment guide"`

---

## Selbstprüfung (erledigt beim Schreiben)

- **Spec-Abdeckung:** Abfragetakt (T8) · Klafs-Sitzung/Sperrschutz (T4, T8) · Messwerte/Sitzungen (T5, T6) · Prognose (T7) · Live-Aktivität/Widgets/Mitteilungen (T14) · Start-Kontrolle mit einmaligem Retry (T13) · API-Tabelle §5.1 inkl. Programme, Badezeit, Licht (T12) · App-Schlüssel je Gerät, Koppeln per Code/QR, Widerruf, Protokoll je Gerät (T9, T12) · PIN-Vergleich lokal, Sperre, Challenge/Nonce (T10) · Passkeys je Person, AASA (T11) · Konfiguration per Env, Docker, Synology-Anleitung (T1, T15) · nur-lesende Live-Probe (T15).
- **Nicht in diesem Plan:** die App (zweiter Plan), das tatsächliche Einrichten auf der Synology (erst nach deren Absicherung, Anleitung liegt bei).
