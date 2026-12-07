# Sauna-App – offene Punkte nach Tasks 1–11

Stand: Branch feat/sauna-app, alle Reviews abgeschlossen. Diese Punkte sind bewusst zurückgestellt.

## Für Task 12 (am Gerät, mit dem Nutzer)
- Echte Kopplung im Simulator/iPhone (früher T9 Schritt 3), danach Werte, Verlauf, Programme, Geräte prüfen (nur lesend).
- Bedeutung von `bathing_time.set` klären (App zeigt es als „Badezeit begrenzen“; Kachel ignoriert das Flag noch).
- Gesten am Gerät: Drehknopf-Drag im ScrollView, Tippen vs. langes Drücken auf Licht-Kachel.
- Live Activity: Layout ansehen (Ziel im erweiterten Zustand nur klein), Stop aus Dynamic Island bei gesperrtem Gerät, ob `pushToStartTokenUpdates` beim Neuabonnieren den Token erneut liefert.
- Widget mit laufendem Dienst, aber Klafs nicht erreichbar → muss „Stand HH:MM“ zeigen.
- Nach „Neu koppeln“ schlägt Face-ID-Start still fehl (alter Passkey gehört zur widerrufenen Geräte-Zeile) → Hinweis „Face ID bitte unter Mehr neu einrichten“ ergänzen.
- Echte Passkey-Zeremonie (Registrierung + Start) gegen den Dienst.

## Kleinere Verbesserungen (später)
- Face-ID-Einrichtung: PIN-Feld ohne Ziffernfilter/Längenprüfung.
- `saunabridge://start` bei bereits offenem Sheet / laufender Sauna.
- Fehlgeschlagener Token-Upload wird erst beim nächsten Kaltstart/Koppeln wiederholt.
- Stop auch auf der Sperrbildschirm-Live-Activity (bisher nur Dynamic Island erweitert).
- „Stand HH:MM“ ohne Datum; Chip „Aus · offline“ kommt nie vor; Antworten überlappender Befehle können in falscher Reihenfolge ankommen.
- Rundes Widget: leerer `accessibilityValue` kann VoiceOver-Wert verdecken.
- Code-Hygiene: doppelte Fehlertext-Zuordnung (ClientFailure vs. SaunaModel), Testlücken (Body-Keys der Steuer-Endpunkte, setMode-Debounce, `.unauthorized` in Settings/History), `StopSaunaIntent` in Kurzbefehlen sichtbar.
