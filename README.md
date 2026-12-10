# Saunameister

Eine iPhone-App für Klafs-Saunen mit WLAN-Modul (Klafs „Sauna App“) und ein kleiner Dienst,
der die Sauna für die App beobachtet und steuert.

Die App ist ein privates Projekt und nicht von Klafs.

<table>
  <tr>
    <td><img src="docs/screenshots/sauna-heizt.png" width="250" alt="Sauna heizt auf"></td>
    <td><img src="docs/screenshots/sauna-aus.png" width="250" alt="Sauna aus, Infrarot gewählt"></td>
    <td><img src="docs/screenshots/verlauf.png" width="250" alt="Verlauf der Saunagänge"></td>
  </tr>
  <tr>
    <td align="center">Aufheizen mit Zieltemperatur</td>
    <td align="center">Start mit Face ID</td>
    <td align="center">Verlauf</td>
  </tr>
  <tr>
    <td><img src="docs/screenshots/saunagang.png" width="250" alt="Temperaturkurve eines Saunagangs"></td>
    <td><img src="docs/screenshots/programme.png" width="250" alt="Programme"></td>
    <td><img src="docs/screenshots/mitteilungen.png" width="250" alt="Einstellungen für Mitteilungen"></td>
  </tr>
  <tr>
    <td align="center">Temperaturkurve</td>
    <td align="center">Programme</td>
    <td align="center">Mitteilungen</td>
  </tr>
</table>

Die Bilder zeigen Demo-Daten. `app/SaunaUITests/ScreenshotUITests.swift` erzeugt sie neu
(siehe Kommentar dort).

## Aufbau

```
iPhone-App ──HTTPS──▶ sauna-bridge (Docker, z. B. auf einer Synology) ──▶ Klafs-Cloud
     ▲                        │
     └──── Apple Push ◀───────┘
```

- **`app/`**: iOS-App (SwiftUI, iOS 26) mit Widgets und Live-Aktivität.
  - Die Logik liegt im Swift-Paket `app/SaunaKit`.
  - Das Xcode-Projekt entsteht mit XcodeGen aus `app/project.yml`.
- **`bridge/`**: sauna-bridge, ein FastAPI-Dienst in Python 3.13.
  - Er meldet sich mit einem Klafs-Konto an und fragt den Saunastatus regelmäßig ab.
  - Er führt den Verlauf der Saunagänge und schickt Mitteilungen über Apple Push.
  - Er bietet der App eine JSON-API.
- **`docs/`**: Betriebsanleitung für die Synology (`deploy-synology.md`) sowie Entwurf und
  Umsetzungspläne (`docs/superpowers/`).

## Sicherheit

- **Kopplung:** Ein Gerät koppelt sich einmalig per QR-Code mit dem Dienst und bekommt dabei ein
  eigenes Token.
- **Passkey:** Das Starten der Sauna verlangt zusätzlich einen Passkey (Face ID).
- **Zugangsdaten:** Die Klafs-Zugangsdaten und der APNs-Schlüssel liegen nur auf dem Server in
  der `.env` bzw. in `secrets/`. Beides steht nicht im Repo.

## Dienst (bridge)

Lokal entwickeln und testen:

```sh
cd bridge
uv sync
uv run pytest
```

Für den Betrieb `bridge/.env.example` nach `bridge/.env` kopieren und ausfüllen, dann:

```sh
docker compose up -d --build
```

Befehle im Container (`python -m sauna_bridge …`):

| Befehl | Zweck |
|---|---|
| `serve` | API auf Port 8080 |
| `pair` | Einmal-Code für ein neues Gerät |
| `probe` | Nur lesende Prüfung: eine Klafs-Anmeldung, Status und Programme |
| `test-push` | Test-Mitteilung an alle gekoppelten Geräte |

Hinweis: Klafs sperrt das Konto nach drei fehlgeschlagenen Anmeldungen.

## App

Voraussetzungen: Xcode 26 und [XcodeGen](https://github.com/yonaskolb/XcodeGen).

```sh
cd app
xcodegen generate
open Sauna.xcodeproj
```

Die Tests der Logik laufen ohne Xcode-Projekt:

```sh
cd app/SaunaKit
swift test
```

Einstellungen für einen anderen Betreiber:

- **Adresse des Dienstes:** `app/SaunaKit/Sources/SaunaKit/SaunaConfig.swift`.
- **Bundle-ID, Team und Associated Domain:** `app/project.yml`.

`app/Scripts/testflight.sh` lädt einen Build zu TestFlight hoch.
