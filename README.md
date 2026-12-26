# 🎙️ Mitschrift

Sprache und Audiodateien in Text umwandeln – im Bordeaux-Stil, für **Mac** und **Android**.
Kostenlos, ohne Werbung, ohne Konto. Die Erkennung übernimmt die Spracherkennung, die schon im Gerät steckt
(Apple auf dem Mac, Google auf dem Handy) – wenn möglich ganz offline.

## Herunterladen
Unter **Releases** liegen immer die neuesten Dateien:

| Datei | Für |
|---|---|
| `Mitschrift.dmg` | Mac (Apple-Chip und Intel), macOS 12 oder neuer |
| `Mitschrift-Mac.zip` | Mac, falls die DMG nicht will |
| `Mitschrift.apk` | Android 6 und neuer (Audiodateien ab Android 13) |

## Was es kann
- **Diktieren**: aufs Mikrofon tippen, sprechen, der Text erscheint live (ohne Dauer-Piepen: Medien- und Systemton sind währenddessen stumm)
- **Audiodateien umwandeln**: Sprachnachrichten, Aufnahmen, MP3, M4A, WAV …
  - Android: auch direkt aus WhatsApp & Co. über **Teilen → Mitschrift**
  - Mac: auch über **Öffnen mit → Mitschrift** im Finder oder ⌘O
- **Genaue Erkennung für Gespräche (Mac)**: lädt beim ersten Umwandeln nach Rückfrage einmalig etwa 490 MB und läuft dann
  ganz auf dem Mac (Parakeet v3 über sherpa-onnx; Deutsch, Englisch, Französisch, Spanisch, Italienisch, Niederländisch, Polnisch)
- Text bearbeiten, **kopieren**, **teilen**, als `.txt` **speichern**
- **Frühere Mitschriften** bleiben auf dem Gerät gespeichert
- 11 Sprachen, „offline“-Schalter, „jeder Satz in neue Zeile“

## Erster Start
**Mac:** Die App ist nicht bei Apple registriert. Beim ersten Öffnen:
*Systemeinstellungen → Datenschutz & Sicherheit → „Dennoch öffnen“.*
Danach fragt der Mac einmal nach Mikrofon und Spracherkennung – beides erlauben.
Falls die Erkennung nicht startet: *Systemeinstellungen → Tastatur → Diktat* einschalten.

**Android:** APK öffnen und Installation aus dieser Quelle erlauben. Beim ersten Diktat das Mikrofon erlauben.
Für Offline-Erkennung: *Einstellungen → Google → Spracheingabe → Offline-Spracherkennung → Deutsch* laden.

## Aufbau
- `web/index.html` – gemeinsame Oberfläche für beide Apps
- `mac/` – Mac-App (Swift, WKWebView, Speech-Framework)
- `android/` – Android-App (Java, WebView, SpeechRecognizer)
- `tools/make_icons.py` – zeichnet das App-Symbol
- `.github/workflows/build.yml` – baut bei jedem Push DMG + APK und legt ein Release an
