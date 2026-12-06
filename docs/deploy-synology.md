# Sauna-Bridge auf der Synology DS923+ betreiben

Diese Anleitung bringt die Sauna-Bridge als Docker-Container auf die Synology und macht sie
über `https://sauna.jb23.myds.me` für die App erreichbar. Sie setzt DSM 7.2 mit dem Paket
**Container Manager** voraus.

Überblick:

```
iPhone ──HTTPS 443──▶ Router ──▶ DSM-Reverse-Proxy (sauna.jb23.myds.me)
                                        │ http://localhost:8085
                                        ▼
                               Container „sauna-bridge“ (Port 8080)
                                        │
                                        ├──▶ Klafs-Cloud (sauna-app-19.klafs.com)
                                        └──▶ Apple Push (api.push.apple.com)
```

---

## 0. Voraussetzung: Synology abgesichert

Erst einrichten, wenn die Synology abgesichert ist:

- DSM und alle Pakete aktuell (Systemsteuerung → Aktualisieren & Wiederherstellen).
- 2-Faktor-Anmeldung für alle Administratorkonten aktiv, Standardkonto `admin` deaktiviert.
- Keine Hintertür: keine unbekannten Benutzer, Aufgaben (Aufgabenplaner), Pakete oder
  Portfreigaben; SSH nur bei Bedarf einschalten.
- Automatische Sperre (Systemsteuerung → Sicherheit → Schutz) ist aktiv.

Die Bridge kann die Sauna einschalten. Wer die Synology übernimmt, kann das auch.

---

## 1. APNs-Schlüssel bei Apple anlegen

Ohne diesen Schlüssel läuft die Bridge auch, nur ohne Mitteilungen, Live-Aktivität und
Widget-Aktualisierung (im Protokoll steht dann eine Warnung).

1. <https://developer.apple.com/account> → **Certificates, Identifiers & Profiles** → **Keys** → **+**.
2. Name z. B. `sauna-bridge`, Haken bei **Apple Push Notifications service (APNs)**, weiter,
   **Register**.
3. **Download** der Datei `AuthKey_XXXXXXXXXX.p8`. Das geht nur **einmal**, also sicher
   aufbewahren (Passwortmanager).
4. Notieren:
   - **Key ID** (10 Zeichen, steht auf der Seite und im Dateinamen) → `APNS_KEY_ID`
   - **Team ID** (oben rechts im Developer-Konto) → `APPLE_TEAM_ID` (Standard im Code:
     `QTL44NY26P`; nur eintragen, wenn sie abweicht)

---

## 2. Ordner auf der Synology anlegen

Mit der File Station unter dem freigegebenen Ordner `docker`:

```
/volume1/docker/sauna-bridge/
├── Dockerfile
├── docker-compose.yml
├── .dockerignore
├── pyproject.toml
├── uv.lock
├── sauna_bridge/          (Quellcode)
├── .env                   (Zugangsdaten, siehe Schritt 3)
├── secrets/
│   └── apns.p8            (der Schlüssel aus Schritt 1, umbenannt)
└── data/                  (Datenbank, leer anlegen)
```

1. Den Inhalt des Ordners `bridge/` aus dem Repository nach `/volume1/docker/sauna-bridge/`
   kopieren (ohne `.venv/`, `tests/`, `data/`, `secrets/`, `.env`).
2. Ordner `secrets` und `data` anlegen.
3. `AuthKey_XXXXXXXXXX.p8` als `secrets/apns.p8` ablegen.
   **Wichtig:** Die Datei muss vor dem ersten `docker compose`-Befehl (Schritt 4a) da sein.
   Fehlt sie, legt Docker an ihrer Stelle einen leeren *Ordner* `apns.p8` an. Dann Projekt
   stoppen, Ordner löschen, Datei ablegen.

### Berechtigungen

Der Container läuft als Benutzer `bridge` mit **UID 1000**, nicht als root. DSM-Benutzer
haben UIDs ab 1026, deshalb einmal per SSH (Systemsteuerung → Terminal & SNMP → SSH
aktivieren, danach wieder aus):

```sh
cd /volume1/docker/sauna-bridge
sudo chown -R 1000:1000 data
sudo chown 1000:1000 secrets/apns.p8
sudo chmod 700 data
sudo chmod 400 secrets/apns.p8
sudo chmod 600 .env
```

`.env` liest Docker selbst (als root) ein, der Container braucht darauf keinen Zugriff.

---

## 3. `.env` anlegen

Vorlage ist `.env.example`. Als `.env` speichern und ausfüllen (mit dem Texteditor-Paket
oder per SSH mit `vi`). **Nie** in Git einchecken und nicht per Mail/Chat verschicken.

```ini
KLAFS_USERNAME=…              # Klafs-App-Benutzername
KLAFS_PASSWORD=…              # Klafs-App-Passwort
KLAFS_PIN=…                   # Start-PIN der Sauna (dieselbe wie am Bedienteil/in der Klafs-App)
KLAFS_SAUNA_ID=               # leer lassen: wird beim ersten Login ermittelt
APNS_KEY_ID=XXXXXXXXXX        # aus Schritt 1
APNS_ENV=sandbox              # sandbox, solange die App aus Xcode installiert ist
APPLE_TEAM_ID=                # leer = QTL44NY26P
TIMEZONE=Europe/Berlin
```

**Sonderzeichen:** Enthält ein Wert ein `$` (häufig im Passwort), den ganzen Wert in
**einfache** Anführungszeichen setzen, z. B. `KLAFS_PASSWORD='ab$cd'`. Sonst kann Docker
Compose `$cd` als Variable auslegen und ein verfälschtes Passwort an Klafs schicken – das
zählt als Fehlversuch. Einfache Anführungszeichen schaden auch ohne `$` nicht.

Leer lassen, weil `docker-compose.yml` sie fest setzt: `DB_PATH` (`/data/bridge.db`) und
`APNS_KEY_PATH` (`/run/secrets/apns.p8`). Werte unter `environment:` in der Compose-Datei
haben Vorrang vor der `.env`.

> **Achtung Kontosperre:** Klafs sperrt das Konto nach **3 fehlgeschlagenen Anmeldungen**.
> Benutzername und Passwort deshalb vorher in der Klafs-App prüfen. Die Bridge versucht nach
> einem abgelehnten Login **nicht** weiter, bis der Container neu gestartet wird. Jeder
> Neustart und jeder `probe`-Aufruf ist aber ein neuer Anmeldeversuch: Nach einer
> abgelehnten Anmeldung **weder neu starten noch erneut `probe` ausführen**, bevor das
> Passwort in `.env` korrigiert ist.

### Zeitzone (`TZ` und `TIMEZONE`)

- `TZ=Europe/Berlin` setzt die Compose-Datei. Das wirkt nur auf die Uhrzeiten im
  Container-Protokoll.
- `TIMEZONE` (Standard `Europe/Berlin`) bestimmt, in welcher Zeitzone die Bridge Uhrzeiten
  an die App gibt (Startzeit, „gültig bis“ beim Koppeln, Sperrzeiten). Intern speichert sie
  alles in UTC, die Sommerzeit-Umstellung ist also unkritisch.
- Beide auf demselben Wert lassen. `TZ` nicht zusätzlich in die `.env` schreiben, die
  Compose-Datei überschreibt es ohnehin.

---

## 4. Klafs-Anmeldung prüfen, dann Projekt anlegen

Erst prüfen, dass die Klafs-Anmeldung klappt, **dann** das Projekt anlegen und starten. Der
Container Manager startet das Projekt nämlich gleich beim Anlegen, und jeder Start meldet
sich bei Klafs an. Mit falschen Zugangsdaten wäre so schon ein Fehlversuch verbraucht.

### 4a. Image bauen und `probe` ausführen (Projekt noch nicht angelegt)

Per SSH im Projektordner:

```sh
cd /volume1/docker/sauna-bridge
sudo docker compose build
sudo docker compose run --rm sauna-bridge python -m sauna_bridge probe
```

Der `probe`-Befehl meldet sich genau **einmal** an, liest nur (kein Steuerbefehl) und beendet
sich wieder. `docker compose run` startet dabei nicht den Dienst selbst.

- **Erfolg:** Ausgabe mit Modus, Zustand, Ist/Soll-Temperatur und z. B.
  `21 Programme (8/8/5)`. Weiter mit 4b.
- **`Klafs-Anmeldung fehlgeschlagen: Benutzername oder Passwort abgelehnt`:** **Nicht**
  erneut `probe` ausführen und nichts starten. Zuerst Benutzername und Passwort in der
  Klafs-App prüfen, `.env` korrigieren (an `$` denken, siehe Schritt 3), erst dann `probe`
  noch einmal. Klafs sperrt nach 3 Fehlversuchen.
- **`Konto gesperrt (Sicherheitskontrolle)`:** In der Klafs-App entsperren, erst dann
  `probe` wiederholen.
- **`Klafs nicht erreichbar …`:** Netzwerk/DNS der Synology oder eine Klafs-Störung
  (z. B. Wartungsseite). Später erneut versuchen; das ist kein Fehlversuch bei der Anmeldung.

### 4b. Projekt im Container Manager anlegen

Erst nach einem erfolgreichen `probe`:

1. **Container Manager** → **Projekt** → **Erstellen**.
2. Projektname: `sauna-bridge`, Pfad: `/volume1/docker/sauna-bridge`.
3. Quelle: **Vorhandene docker-compose.yml verwenden**. Der Inhalt wird angezeigt.
4. Web-Portal (Web Station) **nicht** einrichten, weiter, **Fertig**.

Der Container Manager verwendet bzw. baut das Image **`sauna-bridge`** und startet den
Container **`sauna-bridge`**. `platform: linux/amd64` passt zur DS923+ (AMD Ryzen R1600).
Im Protokoll (Schritt 10) darf danach keine Zeile `Klafs-Anmeldung abgelehnt …` stehen.

### Netzwerk: Standard-Bridge, nicht macvlan

Auf der Synology läuft bereits ein **Pi-hole** im **macvlan**-Netz. Die Sauna-Bridge gehört
**nicht** in dieses Netz:

- Compose legt für das Projekt ein eigenes Bridge-Netz an (`sauna-bridge_default`). Das so
  lassen, kein `network_mode` und kein `networks:` ergänzen.
- Mit macvlan könnte der DSM-Reverse-Proxy den Container nicht über `localhost:8085`
  erreichen (macvlan trennt Host und Container voneinander), und der Container bekäme eine
  eigene IP im Heimnetz, die niemand braucht.
- Der Port ist nur an `127.0.0.1:8085` gebunden. Aus dem Heimnetz und dem Internet ist die
  Bridge also nur über den Reverse-Proxy erreichbar. Prüfen, dass Port 8085 auf der
  Synology noch frei ist.
- Falls die Synology selbst den Pi-hole als DNS nutzt: `klafs.com` und `push.apple.com`
  dürfen dort nicht geblockt sein.

---

## 5. Zertifikat für `sauna.jb23.myds.me`

Ein **neues** Let's-Encrypt-Zertifikat für einen einzelnen Hostnamen holt DSM über die
HTTP-Prüfung (HTTP-01). Dafür muss **Port 80** aus dem Internet die Synology erreichen, beim
Ausstellen **und bei jeder Erneuerung** (etwa alle 60–90 Tage). In diesem Netz ist nur Port
443 weitergeleitet. Deshalb zuerst nach einem Wildcard-Zertifikat schauen.

### 5a. Vorhandenes Wildcard-Zertifikat `*.jb23.myds.me` prüfen (bevorzugt)

1. **Systemsteuerung** → **Sicherheit** → **Zertifikat**.
2. Die Zertifikate durchsehen (anklicken bzw. Details/Bearbeiten öffnen) und prüfen, ob eines
   `*.jb23.myds.me` enthält, als Name oder als *Subject Alternative Name*.
   Für Synology-DDNS-Namen (`…myds.me`, `…synology.me`) kann DSM ein solches
   Wildcard-Zertifikat über eine DNS-Prüfung bei Synology ausstellen; dafür ist kein Port 80
   nötig. Oft entsteht es schon beim Einrichten des DDNS-Namens.
3. **Vorhanden:** Es deckt `sauna.jb23.myds.me` bereits ab. Kein neues Zertifikat anlegen,
   nur in Schritt 6 dem Reverse-Proxy-Eintrag zuordnen. DSM erneuert es selbst.

### 5b. Kein Wildcard-Zertifikat vorhanden

**Variante 1 (empfohlen): Wildcard anfordern.** **Systemsteuerung** → **Sicherheit** →
**Zertifikat** → **Hinzufügen** → **Neues Zertifikat hinzufügen** → **Zertifikat von
Let's Encrypt abrufen**, Domainname `jb23.myds.me`. Bietet der Dialog für den
Synology-DDNS-Namen eine Wildcard- bzw. Platzhalter-Option an, diese wählen. Die genaue
Beschriftung und Stelle hängt vom DSM-Stand ab; je nach Version ist die Option auch beim
DDNS-Eintrag unter **Systemsteuerung** → **Externer Zugriff** → **DDNS** zu finden.
Danach wie in 5a prüfen, dass `*.jb23.myds.me` im Zertifikat steht.

**Variante 2: Einzelzertifikat über Port 80.** Nur wenn kein Wildcard möglich ist:

1. Im Router Port **80** auf die Synology weiterleiten und in der DSM-Firewall erlauben,
   und zwar **dauerhaft**, weil jede Erneuerung ihn wieder braucht. Das ist zusätzliche
   Angriffsfläche; Schritt 0 gilt hier besonders.
2. **Zertifikat** → **Hinzufügen** → **Neues Zertifikat hinzufügen** → **Zertifikat von
   Let's Encrypt abrufen**, Domainname `sauna.jb23.myds.me`, E-Mail angeben, **Fertig**.
   (Auch das Erweitern des Zertifikats für `jb23.myds.me` um `sauna.jb23.myds.me` als
   *Subject Alternative Name* läuft über diese HTTP-Prüfung und braucht Port 80.)

Bleibt Port 80 zu, scheitert die Erneuerung nach rund drei Monaten, und die App kann die
Bridge dann nicht mehr erreichen.

Die Zuordnung zum Reverse-Proxy folgt in Schritt 6.

---

## 6. DSM-Reverse-Proxy einrichten

1. **Systemsteuerung** → **Anmeldeportal** → **Erweitert** → **Reverse Proxy** → **Erstellen**.
2. Beschreibung: `sauna-bridge`
3. **Quelle**
   - Protokoll: `HTTPS`
   - Hostname: `sauna.jb23.myds.me`
   - Port: `443`
   - **HSTS aktivieren**: an
4. **Ziel**
   - Protokoll: `HTTP`
   - Hostname: `localhost`
   - Port: `8085`
5. Unter **Benutzerdefinierte Kopfzeile** nichts eintragen; **WebSocket wird nicht
   benötigt**. Speichern.
6. **Systemsteuerung** → **Sicherheit** → **Zertifikat** → **Einstellungen**: beim Dienst
   `sauna.jb23.myds.me` (Reverse-Proxy) das Zertifikat aus Schritt 5 auswählen (das
   Wildcard-Zertifikat `*.jb23.myds.me` bzw. das neue Einzelzertifikat) → **OK**.

Die Bridge wertet die `X-Forwarded-*`-Kopfzeilen des Reverse-Proxys aus. Das ist sicher,
weil nur der Reverse-Proxy auf der Synology selbst Port 8085 erreicht.

---

## 7. Router und DSM-Firewall

- **Router:** Port 443 ist bereits für Paperless auf die Synology weitergeleitet. Prüfen,
  dass das so ist; **keine neue Portfreigabe** anlegen (Ausnahme: Port 80, falls in
  Schritt 5b Variante 2 gewählt). Port 8085 **niemals** weiterleiten.
- **DSM-Firewall** (Systemsteuerung → Sicherheit → Firewall): HTTPS (443) erlauben,
  8085 **nicht** von außen freigeben. (Durch die Bindung an `127.0.0.1` ist 8085 ohnehin nur
  lokal erreichbar; die Firewall-Regel ist die zweite Absicherung.)

---

## 8. Testen

Vom Mac oder iPhone **außerhalb** des Heimnetzes (z. B. Mobilfunk):

```sh
curl https://sauna.jb23.myds.me/healthz
# {"ok":true}

curl https://sauna.jb23.myds.me/.well-known/apple-app-site-association
# JSON mit "webcredentials" und der App-ID QTL44NY26P.de.jb23.sauna
```

Aus dem Heimnetz darf die Bridge direkt **nicht** erreichbar sein:

```sh
curl --max-time 5 http://<IP-der-Synology>:8085/healthz
# muss fehlschlagen (Verbindung abgelehnt / Zeitüberschreitung)
```

Im Container Manager zeigt der Container nach etwa einer halben Minute den Status
**fehlerfrei** (Docker-`HEALTHCHECK` gegen `/healthz`).

---

## 9. Erstes Gerät koppeln

Per SSH:

```sh
sudo docker exec -it sauna-bridge python -m sauna_bridge pair
```

Ausgabe: ein einmaliger Code mit Ablaufzeit und ein QR-Code im Terminal. In der App
„Koppeln“ wählen und den QR-Code scannen oder den Code eintippen. Weitere Geräte lassen sich
danach direkt aus der App heraus koppeln.

---

## 10. Protokolle lesen

- **Container Manager** → **Container** → `sauna-bridge` → **Details** → Registerkarte
  **Protokoll**. (Oder **Projekt** → `sauna-bridge` → **Protokoll**.)
- Per SSH: `sudo docker logs --tail 200 -f sauna-bridge`

Worauf achten:

| Meldung | Bedeutung |
|---|---|
| `Konfigurationsfehler: Missing required environment variables …` | `.env` fehlt oder ist unvollständig. Der Container startet dann immer wieder neu (`restart: unless-stopped`). Projekt stoppen, `.env` korrigieren, Projekt starten. |
| `APNS_KEY_PATH/APNS_KEY_ID not set: push notifications are disabled` | Kein APNs-Schlüssel konfiguriert (Schritt 1/3). |
| `APNs key could not be loaded …` | `secrets/apns.p8` fehlt, ist ein Ordner oder für UID 1000 nicht lesbar (Schritt 2). |
| `Klafs-Anmeldung abgelehnt (bad_credentials) – keine weiteren Anmeldeversuche bis zum Neustart. …` | Klafs hat Benutzername/Passwort abgelehnt. Die Bridge meldet sich nicht mehr an. **Nicht** neu starten und kein `probe`, bevor das Passwort korrigiert ist (Kontosperre nach 3 Fehlversuchen): Zugangsdaten in der Klafs-App prüfen, `.env` korrigieren (`$` → einfache Anführungszeichen, Schritt 3), dann Projekt stoppen und starten. |
| `Klafs-Konto gesperrt (account_locked, Sicherheitskontrolle) – …` | Klafs hat das Konto gesperrt. In der Klafs-App entsperren, dann Projekt neu starten. |
| `Klafs-Server nicht erreichbar (…) – neuer Versuch mit Wartezeit.` | Klafs-Cloud, Internet oder DNS gestört (auch bei einer Klafs-Wartungsseite). Die Bridge versucht es selbst wieder, mit wachsender Pause bis 5 min. Nichts tun. |
| `Verbindung zu Klafs wieder in Ordnung.` | Nach einer der Störungen oben läuft wieder alles. |
| `GET /healthz … 200` | Docker-Healthcheck, normal. |

Die Bridge schreibt keine Passwörter, PINs oder vollständigen Push-Tokens ins Protokoll.
Bei einer abgelehnten Klafs-Anmeldung kommt zusätzlich eine Mitteilung aufs iPhone.

---

## 11. Auf Produktion umstellen (TestFlight)

Solange die App aus **Xcode** installiert ist, gilt `APNS_ENV=sandbox`. Sobald sie per
**TestFlight** (oder App Store) installiert ist:

1. In `.env` `APNS_ENV=production` setzen.
2. Container Manager → **Projekt** → `sauna-bridge` → **Stoppen**, dann **Starten**.
   (Die `.env` wird nur beim Start gelesen.)
3. Die App einmal öffnen, damit sie ihre neuen Push-Tokens an die Bridge meldet.

---

## Wartung

- **Update:** neuen Stand von `bridge/` in den Projektordner kopieren (`.env`, `data/`,
  `secrets/` bleiben), dann Container Manager → **Projekt** → `sauna-bridge` → **Aktion** →
  **Erstellen** (Image neu bauen) und neu starten.
- **Sicherung:** `data/bridge.db` (Messwerte, Sitzungen, gekoppelte Geräte, Passkeys) mit
  Hyper Backup sichern. `.env` und `secrets/apns.p8` separat im Passwortmanager.
- **Gerät verloren:** in der App unter „Geräte“ widerrufen.
- **Klafs-Konto gesperrt:** in der Klafs-App entsperren, danach Projekt neu starten.
