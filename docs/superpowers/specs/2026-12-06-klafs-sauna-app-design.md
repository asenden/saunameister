# Klafs Sauna – eigene iPhone-App mit Synology-Begleitdienst

Stand: 2026-12-06 · Status: Entwurf zur Freigabe

## 1. Absicht und Warum

Der Nutzer hat eine Klafs-Sauna mit WLAN-Modul. Die offizielle Bedienung ist eine
Web-App (`https://sauna-app-19.klafs.com`), die nicht für Mobilgeräte gemacht ist,
altmodisch wirkt und – das größte Ärgernis – **keine laufenden Werte zeigt**: Man sieht
nicht, wie die Temperatur steigt, wie feucht es ist und wie lange das Programm noch läuft.

Gewünscht ist eine **native iPhone-App nach den aktuellen Apple-Gestaltungsrichtlinien
(iOS 26 „Liquid Glass“)**, mit der man
- die Sauna im Überblick sieht (Ist-/Solltemperatur, Feuchte, Status, Restzeit),
- Modus, Solltemperatur, Feuchte-/IR-Stufe, Badezeit und Licht einstellt,
- startet (jetzt oder zu einer Uhrzeit) und stoppt,
- und **ohne die App zu öffnen** in Dynamic Island, auf dem Sperrbildschirm und in Widgets
  verfolgt, wie die Sauna aufheizt – inkl. Mitteilung „Sauna bereit“.

Erfolg = Die Familie benutzt die Klafs-Web-App im Alltag nicht mehr.

## 2. Ziele, Nicht-Ziele, Anti-Ziele

**Ziele (Version 1)**
- Native SwiftUI-App für **iPhone und iPad** (eine App), Liquid-Glass-Optik, deutsch.
- **Die ganze Familie** bedient die Sauna, jede Person mit eigenen Geräten (siehe §5.3).
- Vollständige Alltagsbedienung (siehe §6).
- Live-Aktivität (Dynamic Island + Sperrbildschirm), Home- und Sperrbildschirm-Widgets,
  Mitteilungen – aktualisiert, auch wenn die App geschlossen ist.
- Verlauf jedes Saunagangs mit Kurve; Prognose „bereit ca. HH:MM“, gelernt aus eigenen Aufheizvorgängen.
- Starten nur mit Face ID (Passkey) oder Sauna-PIN.

**Nicht-Ziele (bewusst später oder nie)**
- Apple Watch, Siri/Kurzbefehle, wiederkehrende Zeitpläne („jeden Freitag 18 Uhr“), englische Oberfläche.
- Aufguss (`StartInfusion`) – die Sauna hat vermutlich keine Aufguss-Automatik.
- Sauna umbenennen, Klafs-Sprache/Standby-Zeit, Klafs-Profil/Passwort, mehrere Saunen, Farblicht.
- App-Store-Veröffentlichung.
- Lokale Steuerung ohne Klafs-Cloud (Ansatz von `ha-klafs-local`).

**Anti-Ziele (wäre ein Fehlschlag, selbst wenn es technisch läuft)**
- Die Sauna lässt sich ohne Face ID/PIN starten – über App, Widget oder den aus dem Internet erreichbaren Dienst.
- Stoppen ist je blockiert (durch Abfrage, Sperre, Ausfall eines Prüfschritts).
- Das Klafs-Konto wird durch automatische Fehl-Logins gesperrt (Klafs sperrt nach 3 Fehlversuchen).
- Live-Anzeige zeigt veraltete Werte, ohne dass man es merkt.

## 3. Rahmenbedingungen

- **Klafs-API ist inoffiziell** (per Reverse Engineering ermittelt, Anhang A). Kann sich ändern.
  Klafs liefert keine Push-Nachrichten – Werte gibt es nur per Abfrage.
- **iOS lässt geschlossene Apps praktisch nicht im Hintergrund laufen.** Live-Aktivität und Widgets
  müssen deshalb per Apple-Push (APNs) von außen aktualisiert werden → Begleitdienst nötig.
- **Begleitdienst läuft als Docker-Container auf der Synology des Nutzers.** Die Synology ist aus
  dem Internet erreichbar; HTTPS über den DSM-Reverse-Proxy mit Let's-Encrypt-Zertifikat;
  Freigabe Port 443 in Router und DSM-Firewall (Anleitung gehört zur Lieferung).
- **Werkzeuge:** Xcode ist installiert (26.3); aktuell ist Xcode 27 / iOS 27. Läuft das iPhone
  auf iOS 27, wird Xcode 27 zum Installieren gebraucht. Ein bezahltes Apple-Developer-Konto mit
  Entwicklungs- und Distributionszertifikat ist vorhanden (Team-ID laut Distributionszertifikat vermutlich `QTL44NY26P`) → APNs-Schlüssel, Associated Domains, TestFlight möglich.
- **Sicherheit Fernstart:** Klafs erlaubt Fernstart nur mit Sicherheitseinrichtung an der Sauna
  (Sicherheitskontaktschalter über dem Ofen, BONATHERM oder Schlüsselschalter). Die offizielle App
  startet bei dieser Sauna bereits per PIN – die eigene App ersetzt diese Einrichtung nicht und darf
  sie nicht umgehen; sie schickt dieselben Befehle wie die Klafs-App.

## 4. Ansätze

| Ansatz | Kurzbeschreibung | Abwägung |
|---|---|---|
| 1 · Nur App | App fragt Klafs selbst ab | Einfach, nichts zu betreiben – aber Widgets nur alle 15–30 min, Live-Aktivität friert ein, sobald die App zu ist. Löst das Kernärgernis nicht. |
| **2 · App + Begleitdienst (gewählt)** | Dienst auf der Synology fragt Klafs ab, schickt APNs-Pushes, steuert die Sauna im Auftrag der App | Live-Werte überall, Verlauf und Prognose möglich, Klafs-Zugangsdaten nur an einer Stelle. Preis: Dienst muss laufen; ist die Synology aus, geht die App nicht (Notfall: Klafs-Web-App / Bedienteil). |
| 3 · Lokales Protokoll | WLAN-Modul auf eigenen Server umleiten (`ha-klafs-local`) | Ohne Cloud, aber Klafs-App geht dann nicht mehr, nur an einer Anlage getestet, braucht ebenfalls einen Server. Verworfen. |

**Entscheidung des Nutzers:** Ansatz 2. Zusätzlich vom Nutzer entschieden: Der Dienst **darf die
Sauna einschalten** – abgesichert per Passkey (Face ID) oder PIN, „so wie die Klafs-App auch“.

## 5. Architektur

```
 iPhone-App (SwiftUI)  ──HTTPS──►  Synology: sauna-bridge (Docker)  ──HTTPS──►  Klafs-Cloud
  + Widgets                         · Klafs-Login & Abfrage                       sauna-app-19.klafs.com
  + Live-Aktivität   ◄──APNs──────  · SQLite: Messwerte, Sitzungen
                                    · APNs-Versand
                                    · Passkey-Prüfung (WebAuthn)
```

- **Die App spricht nur mit dem Dienst, nie direkt mit Klafs** (Nutzer-Entscheidung). Klafs-Zugangsdaten
  und Klafs-PIN liegen nur auf der Synology.
- Der Dienst ist der einzige Klafs-Client → keine Konflikte durch parallele Klafs-Sitzungen.

### 5.1 Begleitdienst `sauna-bridge`

**Abfragetakt**
- Sauna aus: alle 2–3 min `GetData` (erkennt Starts am Bedienteil, in der Klafs-App, per Vorwahlzeit).
- Sauna läuft (`isPoweredOn` oder `opStatus` ∈ {1,2,3}): alle 30 s.
- Nach jedem eigenen Befehl sofort einmal abfragen und an die App zurückgeben.

**Klafs-Sitzung**
- Login einmal, Cookie `.ASPXAUTH` halten. Bei `LoginRequired: true` / 401 / Umleitung auf
  `/Account/Login`: **ein** erneuter Login. Schlägt er wegen falscher Zugangsdaten fehl, **keine
  weiteren Versuche** (Kontosperre droht) – Zustand „Klafs-Login fehlgeschlagen“ an die App melden.
  Netzwerkfehler: Wiederholung mit wachsendem Abstand (Netzfehler zählen nicht als Fehl-Login).

**Datenhaltung (SQLite im Docker-Volume)**
- Jede Messung: Zeit, Modus, Ist-/Solltemperatur, Feuchte, opStatus, isPoweredOn, isReadyForUse, Restzeit, isConnected.
- Sitzung („Saunagang“) = von Start (Ein) bis Aus; Kennzahlen: Modus, Aufheizdauer bis „bereit“, Höchsttemperatur, Dauer.
- Aufbewahrung: Messwerte unbegrenzt (Datenmenge klein); Bereinigung ist Sache des Bauenden.

**Prognose „bereit ca. HH:MM“**
- Aus den letzten ~10 vollständigen Aufheizvorgängen desselben Modus: Minuten pro Kelvin in 5-K-Bändern (Median),
  wie in `ha-klafs-local`. Bis genügend Daten da sind: lineare Fortschreibung der letzten 10 min.
- Ohne verlässliche Prognose wird keine Uhrzeit angezeigt (lieber nichts als falsch).

**Pushes (APNs, Token-basiert mit .p8-Schlüssel)**
- **Live-Aktivität:** Start per *push-to-start*, sobald der Dienst Heizen erkennt (egal wer gestartet hat);
  Aktualisierung bei Temperaturänderung ≥ 1 K, spätestens jede Minute; Priorität 5 für Routine, 10 für
  Statuswechsel (bereit, aus, Fehler); `stale-date` setzen, damit veraltete Werte als solche erkennbar sind;
  Ende, wenn die Sauna aus ist.
- **Widgets:** Neu laden anstoßen, wenn sich etwas Sichtbares ändert (WidgetKit-Push-Updates, falls in der
  Ziel-iOS-Version verfügbar; sonst stille Push-Nachricht + Timeline-Reload; der Bauende prüft das gegen die aktuelle Doku).
- **Mitteilungen:** „Sauna ist bereit“ (mit Aufheizdauer) · „Start nicht angekommen“ (3 min nach Start kein
  Heizen → einmal erneut senden, dann melden; Hinweis auf Schlüsselschalter) · „Temperatur steigt nicht“
  (15 min Heizen ohne Anstieg) · „WLAN-Modul offline, während die Sauna läuft“ · „Klafs-Login fehlgeschlagen“.
  Jede Mitteilungsart in der App abschaltbar.

**Schnittstelle für die App (HTTPS, JSON)**

| Zweck | Schutz |
|---|---|
| Gerät koppeln / Push-Tokens melden (Geräte-, push-to-start-, Aktivitäts-Token) | App-Schlüssel |
| Status lesen (inkl. Prognose, Verbindungsstatus Dienst↔Klafs, Alter der Daten) | App-Schlüssel |
| Sitzungsliste, Kurve einer Sitzung | App-Schlüssel |
| Programme lesen/anlegen/umbenennen/löschen/auswählen | App-Schlüssel |
| Modus, Solltemperatur, Feuchte-Stufe, IR-Stufe, Badezeit, Startzeit, Licht/Sunset (an/aus, Helligkeit) | App-Schlüssel |
| **Stoppen** | App-Schlüssel – nie mehr, nie gesperrt |
| **Starten** (jetzt oder mit Uhrzeit) | App-Schlüssel **plus** Passkey-Bestätigung **oder** Sauna-PIN |
| Passkey registrieren | App-Schlüssel + einmal Sauna-PIN |
| `/.well-known/apple-app-site-association` | öffentlich (nötig für Passkeys) |

- **App-Schlüssel:** langer Zufallswert, beim Koppeln einmal übertragen und in der App im Schlüsselbund gespeichert.
  Koppeln: Der Dienst zeigt beim ersten Start im lokalen Netz eine Einrichtungsseite mit QR-Code (Adresse + Schlüssel),
  die App scannt ihn. *(Vorschlag; Details Sache des Bauenden.)*
- **Passkey:** Der Dienst ist WebAuthn-„Relying Party“ für seine Domain; die App nutzt die System-Passkey-Abfrage
  (Face ID). Bei gültiger Bestätigung sendet der Dienst `StartCabin` mit der auf der Synology hinterlegten Klafs-PIN.
- **PIN-Weg:** Nutzer tippt die Sauna-PIN; der Dienst **vergleicht sie mit der auf der Synology hinterlegten PIN** und sendet
  `StartCabin` nur bei Übereinstimmung – eine falsche PIN geht nie an Klafs (es ist unbekannt, ob falsche PINs bei Klafs
  zur Kontosperre zählen). 5 falsche PINs → Starten 15 min gesperrt (Stoppen bleibt möglich). *(Entscheidung des Designers.)*
- Starten nur mit frischer, einmaliger Anfrage (Zeitstempel/Nonce), damit eine abgefangene Anfrage nicht wiederholt werden kann.

**Konfiguration** (Umgebungsvariablen / Docker-Secrets, nie im Image): Klafs-Benutzer, -Passwort, -PIN, Sauna-ID
(automatisch ermittelbar), APNs-Schlüssel (.p8, Key-ID, Team-ID, Bundle-ID), öffentliche Domain.

**Adresse:** voraussichtlich `https://sauna.jb23.myds.me` (Unteradressen von `jb23.myds.me` lösen bereits auf;
`paperless.jb23.myds.me` läuft so über den DSM-Reverse-Proxy auf 443). Wird fest in die App eingebaut (Associated Domains,
Passkeys) – **vor dem Bau der App endgültig festlegen und testen.**

**Voraussetzung:** Die Synology war bis 2026-12-06 kompromittiert (Hintertür `query_api.cgi`, DSM 7.2.1 Update 5).
Der Dienst mit Klafs-Zugangsdaten wird erst installiert, wenn DSM aktualisiert und die Synology gehärtet ist.

**Lieferung:** `docker-compose.yml` für den Synology Container Manager, Schritt-für-Schritt-Anleitung für
Reverse-Proxy, Zertifikat, Portfreigabe und Firewall-Regel. Einrichtung entweder durch den Nutzer oder per
SSH-Zugang mit Schlüssel, den der Nutzer bereitstellt (keine Passwörter im Chat).

### 5.3 Mehrere Personen und Geräte (Nutzer-Entscheidung: ganze Familie, iPhones und iPads)

- **Jedes Gerät hat einen eigenen App-Schlüssel**, einzeln widerrufbar. Der Dienst führt eine Geräteliste
  (Name, Person, zuletzt gesehen); in „Mehr“ sieht man alle Geräte und kann eines entfernen.
- **Koppeln:** Ein bereits gekoppeltes Gerät (oder die Einrichtungsseite des Dienstes im Heimnetz) zeigt einen
  einmaligen, kurz gültigen QR-Code; das neue Gerät scannt ihn. *(Vorschlag; Details Sache des Bauenden.)*
- **Passkeys je Person/Gerät**, jeweils mit der Sauna-PIN einmal bestätigt registriert.
- **Pushes an alle gekoppelten Geräte**: Live-Aktivität, Widgets und Mitteilungen erscheinen auf allen Geräten.
  Mitteilungs-Einstellungen gelten **je Gerät**.
- Alle Geräte haben dieselben Rechte (keine Rollen in Version 1). Im Protokoll des Dienstes steht, welches Gerät gestartet/gestoppt hat.

### 5.2 App (iPhone und iPad)

- SwiftUI, iOS/iPadOS 26+ (Liquid Glass), iPhone und iPad, nur Deutsch. Auf dem iPad dieselben Bildschirme, großzügiger
  angeordnet (Layout Sache des Bauenden). Ziele: App, Widget-Erweiterung (Widgets + Live-Aktivität).
- Hintergrund: dunkel, mit modusabhängigem Farbverlauf; Bedienelemente als Liquid Glass (System-Glas-Effekte nutzen,
  nicht nachbauen).
- Tableiste (schwebend, Glas): **Sauna · Verlauf · Programme · Mehr**.
- Installation: direkt per Xcode auf das iPhone des Nutzers (bezahltes Konto → 1 Jahr gültig) oder TestFlight.

## 6. Bildschirme (vom Nutzer anhand von Entwürfen freigegeben)

### 6.1 Sauna (Hauptbildschirm) – Richtung „A · Ring“

- Kopf: Modusname groß, Status-Chip (Aus · online / Heizt auf / Bereit / Offline / Vorwahl HH:MM).
- Modusleiste (Glas, segmentiert): **Sauna · Sanarium · Infrarot**.
- Ring (Thermostat-Bogen): Bogen füllt sich von Ist- bis Solltemperatur; Mitte groß Isttemperatur, darunter
  „Ziel X°“ (Sanarium zusätzlich Luftfeuchte), darunter „bereit ca. HH:MM“ bzw. „✓ seit N min bereit“.
  Solltemperatur: Punkt am Ring ziehen oder −/+ tippen.
- Modusabhängig darunter:
  | Modus | Temperaturbereich | Extra-Regler | Farbwelt |
  |---|---|---|---|
  | Sauna | 10–100 °C | – | warm Orange |
  | Sanarium | 40–75 °C | Feuchte-Stufe 1–10 (Punktleiste) | Türkis → Orange |
  | Infrarot | 20–65 °C | IR-Intensität 1–10 (Punktleiste) | Rot/Magenta |
- Badezeit: Die App zeigt und ändert die bei Klafs gespeicherte Badezeit (`SetBathingTime`) nur, wenn der Nutzer sie
  antippt – keine eigenen Standardwerte, kein automatisches Überschreiben bei Moduswechsel oder Start. *(Entscheidung des Designers.)*
- Glas-Kacheln: Restzeit bzw. Badezeit (antippen = ändern), Licht, Sunset (antippen = an/aus,
  gedrückt halten = Helligkeit 1–10).
- Hauptknopf: aus → **„Starten · Face ID“** mit Option „Start um …“; an → **„Stoppen“** (rot, ohne Rückfrage).
- Datenalter sichtbar machen, wenn Werte älter als ~2 min sind (z. B. „Stand 17:52“).

### 6.2 Verlauf
Liste der Saunagänge (Datum, Modus, Aufheizdauer, Höchsttemperatur); Detail = ganze Kurve mit Soll-Linie.
Beginnt mit dem ersten Saunagang nach Inbetriebnahme des Dienstes.

### 6.3 Programme
Die in der Klafs-Cloud gespeicherten Programme (derzeit 21), gruppiert nach Sauna/Sanarium/Infrarot.
Antippen übernimmt die Werte in den Hauptbildschirm (Start erfolgt dort). Anlegen (aus aktuellen Einstellungen),
Umbenennen, Löschen – über die Klafs-Befehle, damit Programme mit Klafs-App und Bedienteil gleich bleiben.

### 6.4 Mehr
Verbindung zum Dienst (Adresse, Status, neu koppeln), Face ID/Passkey einrichten, Mitteilungen je Art an/aus,
Hinweis-/Sicherheitstext.

### 6.5 Dynamic Island & Sperrbildschirm (Live-Aktivität)
- Kompakt: Sauna-Symbol (Modusfarbe) links, Isttemperatur rechts. Minimal: Symbol bzw. kleiner Ring.
- Ausgeklappt: „Sauna · heizt auf“, „bereit ca. HH:MM“, Ist/Soll groß, Fortschrittsbalken zur Solltemperatur,
  Feuchte, Restzeit, **Stopp-Taste** (App Intent → Dienst; Stoppen braucht keine Bestätigung).
- Sperrbildschirm: Ist/Soll, Mini-Aufheizkurve mit gestrichelter Prognose, Fortschrittsbalken.
- Nach „bereit“: Anzeige wechselt zu „Bereit · Restzeit“. Ende, wenn aus.

### 6.6 Widgets
- Klein (läuft): Ring + Temperatur + „bereit HH:MM“. Klein (aus): Temperatur, „Aus · Ziel X°“, Taste „Starten“ →
  öffnet die App, Start nur nach Face ID (kein Start direkt aus dem Widget).
- Mittel: Werte links, Aufheizkurve rechts.
- Sperrbildschirm (rund): Ring mit Temperatur.

## 7. Bekannte Unsicherheiten (vom Bauenden zu klären, gefahrlos)

- Bedeutung von `currentHumidity` (in Sauna-Modus 0; in Sanarium vermutlich % rF) und `statusCode` vs. `opStatus`.
- Laut anderer Quelle liefert Klafs bei ausgeschalteter Sauna teils 141 °C als Platzhalter → Werte > 120 °C verwerfen.
- Lebensdauer der Klafs-Sitzung; Verhalten von `SetSelectedTime` + `StartCabin(time_selected=true)` (Vorwahl).
- Format der Klafs-Antworten auf Steuerbefehle (`Success`, `ErrorMessage`) – mit harmlosen Befehlen (Licht) zuerst testen.
- Synology ist eine **DS923+ (x86_64, AMD Ryzen)** mit Container Manager → `linux/amd64`-Image.
- **Tests gegen die echte Sauna:** keine Start-Befehle ohne ausdrückliche Zustimmung des Nutzers im Moment des Tests.

## 8. Dem Bauenden überlassen

Programmiersprache/Framework des Dienstes (Vorschlag: Python + FastAPI + SQLite, ein Container), Projektstruktur,
Datenbankschema, genaue API-Pfade, Fehlermeldungstexte, Animationen, App-Symbol.

---

## Anhang A – Klafs-Cloud-Protokoll (ermittelt am 2026-12-06)

Quelle: Web-App-Code (`/SaunaApp`, `/Scripts/iw.global.js`), Repos `dobermai/sauna`, `richardthibault/klafs-homeassistant`,
Live-Abfrage mit dem Konto des Nutzers (nur lesend).

**Basis:** `https://sauna-app-19.klafs.com` · Header `X-Requested-With: XMLHttpRequest`.

**Login:** `GET /Account/Login` (Cookies holen), dann `POST /Account/Login`,
`application/x-www-form-urlencoded`: `UserName`, `Password`, `RememberMe=false`
(+ `__RequestVerificationToken`, falls im Formular vorhanden – derzeit nicht). Erfolg = Cookie `.ASPXAUTH`,
Weiterleitung auf `/SaunaApp`. Fehltexte: „Ungültige Anmeldung“/„Invalid login“; „Sicherheitskontrolle“ = Konto gesperrt.
**Nach 3 Fehlversuchen sperrt Klafs das Konto.**

**Sauna-ID:** aus `/SaunaApp/ChangeSettings` (Zeile `tr.iw-sauna-webgrid-row-style`, Feld `saunaId`)
bzw. im JS von `/SaunaApp`. Sauna des Nutzers: `00000000-0000-4000-8000-000000000001` („Sauna 1“).

**Status:** `GET /SaunaApp/GetData?id=<saunaId>` → JSON (Beispiel vom 2026-12-06):
```json
{"saunaId":"00000000-…","saunaSelected":true,"sanariumSelected":false,"irSelected":false,
 "selectedSaunaTemperature":80,"selectedSanariumTemperature":60,"selectedIrTemperature":45,
 "selectedHumLevel":0,"selectedIrLevel":0,"selectedHour":17,"selectedMinute":48,
 "isConnected":true,"isPoweredOn":false,"isReadyForUse":false,"currentTemperature":46,"currentHumidity":0,
 "statusCode":0,"statusMessage":null,"showRemainingBathingTime":false,"remainingBathingHours":0,"remainingBathingMinutes":0,
 "currentHumidityStatus":0,"currentTemperatureStatus":0,"selectedMode":1,"selectedTemperature":80,
 "lightIsOn":false,"lightBrightness":10,"colorLightIsOn":false,"sunsetIsOn":false,"sunsetBrightness":3,
 "colorLightBrightness":0,"colorLightColor":0,"colorLightMode":0,"colorLightScene":0,"haveColorLightScene":false,
 "haveLiftLight":false,"colorLightColorKnown":false,"opStatus":0,"timeSelected":false,"bathingTimeSelected":false,
 "selectedBathingTimeHours":2,"selectedBathingTimeMinutes":15,"supportedProtocolVersion":1.09,
 "Success":true,"LoginRequired":false,"ErrorMessageHeader":"Fehler","ErrorMessage":""}
```
`opStatus`: 0 aus · 1 Vorwahl/geplant · 2 heizt · 3 bereit (laut `dobermai/sauna`).

**Befehle:** `POST /SaunaApp/<Befehl>`, `application/json; charset=utf-8`, Feld `id` = Sauna-ID:

| Befehl | Nutzdaten | Hinweis |
|---|---|---|
| `StartCabin` | `pin`, `time_selected` (bool), `sel_hour`, `sel_min` | PIN = Sauna-/Geräte-PIN; Vorwahl: vorher `SetSelectedTime` |
| `StopCabin` | – | keine PIN |
| `SetMode` | `selected_mode` 1 Sauna · 2 Sanarium · 3 IR | |
| `ChangeTemperature` | `temperature` | Bereiche s. §6.1 |
| `ChangeHumLevel` | `level` 1–10 | Sanarium |
| `ChangeIRLevel` | `level` 1–10 | Infrarot |
| `SetSelectedTime` | `time_set` (bool), `hours`, `minutes` | Startzeit-Vorwahl |
| `SetBathingTime` | `bathing_time_set` (bool), `hours`, `minutes` | |
| `LightChange` | `light_id` 1 Haupt · 2 Farbe · 3 Sunset, `on_off`, `brightness` 1–10, `color`, `switch_on_off` | Sauna hat Haupt- und Sunset-Licht, kein Farblicht |
| `FavoriteSelected` | `temp`, `hum_level`, `ir_level` | Programm übernehmen |
| `AddFavorite` | `name`, `description`, `mode`, `temperature`, `ir_level`, `hum_level`, `bathing_time_set`, `bathing_hours`, `bathing_minutes`, `have_light`, `light_on`, `light_brightness`, `have_colorlight`, `colorlight_on`, `color`, `colorlight_brightness`, `have_sunset`, … | vollständige Feldliste aus `/SaunaApp`-JS übernehmen |
| `ChangeFavorite` | `favorite_id`, `name` | umbenennen |
| `DeleteFavorite` | `favorite_id` | |
| `StartInfusion` | `infusion_mode` = 10 | nicht genutzt |
| `UpdateSauna`, `PostSettingsChange` | Name / Sprache, Standby | nicht genutzt |

**Programme:** stehen nicht in `GetData`, sondern als versteckte Felder im HTML von `GET /SaunaApp`
(je Programm ein Container mit `id` = Programm-GUID und `fav.Name`, `fav.SelectedTemperature`,
`fav.SelectedHumLevel`, `fav.SelectedIrLevel`, `fav.IsDefaultProgram`, Licht-, Sunset-, Badezeitfelder).
Derzeit 21 Programme (8 Sauna, 8 Sanarium, 5 Infrarot). Zuordnung zum Modus aus der umgebenden Liste
(`#iw-sauna-favorites`, `#iw-sanarium-favorites`, `#iw-ir-favorites`).
