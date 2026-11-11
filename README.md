# MyFax

Containerisierbarer Faxserver mit Warteschlange, austauschbaren Transport-Treibern (zunächst
FRITZ!Box), REST/OpenAPI, Ereignisstrom (SSE) und einer Kommandozeile `fax` mit kubectl-artigen
Kontexten (lokale oder entfernte Instanz). Clients (Swift/macOS/iOS), MCP-Server, App Intents und
AppleScript sind in Planung und bauen auf derselben API auf.

**Stand 0.1 (Entwicklung):** Server, Queue, Mock- und FRITZ!Box-Transport, CLI, Tests. Der
FRITZ!Box-Transport ist aus einer produktiv genutzten Vorgängerlösung portiert, in dieser
Repository-Fassung aber noch **nicht gegen eine echte Box getestet** (siehe „Offen").

## Schnellstart (ohne Container)

```bash
python3.12 -m venv .venv && .venv/bin/pip install -e ".[dev]"
.venv/bin/faxd init ./myfax-data          # legt config.yaml an, gibt den Token aus
# config.yaml: Box-Adresse/Benutzer eintragen, Profil mit eigener Faxnummer setzen
.venv/bin/faxd run --config ./myfax-data/config.yaml
```

Zum Ausprobieren ohne Box einen Mock-Transport eintragen:

```yaml
transports:
  - {name: mock, type: mock, options: {step_delay_s: 0.5}}
default_transport: mock
```

```bash
fax config set-context local --server http://127.0.0.1:8765 --token <TOKEN> --use
fax profile set default --number 040123456 --display-name "Muster GmbH" --address-line "Muster GmbH"
fax send brief.pdf --to 040987654 --cover-ref "Az. 1/26" --wait
fax list; fax log -f; fax lines; fax doctor
```

## Container

```bash
docker build -t myfax .                        # schlank: PDF, Bilder, Text
docker build --target full -t myfax:full .     # + LibreOffice für Word/Excel/…
```

Siehe `compose.yaml`. Token und Box-Kennwort als Secret-Dateien (`file:/run/secrets/…`).
Die Box muss aus dem Container per HTTP erreichbar sein.

## Apple-Clients

`clients/MeinFaxKit` ist das gemeinsame Swift-Paket (API-Client, Modelle, Server-Kontexte mit
Schlüsselbund, Ereignisstrom, Ampellogik für das Menüleisten-Symbol). `cd clients/MeinFaxKit && swift test`
(Kit- und UI-Tests; 4 Integrationstests laufen gegen einen Server mit
`MYFAX_TEST_SERVER`/`MYFAX_TEST_TOKEN`). Die Fixtures unter `Tests/.../Fixtures` stammen aus dem echten
Server. Der Schlüsselbund-Speicher ist nicht automatisiert getestet.

### Menüleisten-App „Mein Fax Status“

`clients/Apple` (XcodeGen; das `.xcodeproj` wird erzeugt und nicht eingecheckt):

```bash
brew install xcodegen
cd clients/Apple && xcodegen generate
xcodebuild -project MeinFax.xcodeproj -scheme MeinFaxMenu -derivedDataPath build -destination 'platform=macOS' test
```

Ampel (grün/gelb/rot), Sende- und Empfangslampe, Sendeablauf in Schritten, Leitungen, letzte Aufträge,
Einstellungen (Server-Kontext im Schlüsselbund, Autostart). `MEINFAX_SERVER`/`MEINFAX_TOKEN` überschreiben
den Kontext (Entwicklung). `MEINFAX_PREVIEW_DIR=/pfad` rendert alle Zustände als PNG ohne Server.
Die Bundle-ID `dev.meinfax.local.*` ist **vorläufig** (Namensraum folgt mit dem Organisations-Account).
Signiert wird lokal ad hoc. Der Empfang erscheint erst nach Ende der Übertragung (die Box meldet ihn nicht früher).

### Hauptapp „Mein Fax“

Zweite Zielscheibe in `clients/Apple` (`xcodebuild … -scheme MeinFax`): Senden (Dateien ziehen, Empfänger,
Deckblatt, Zeitpunkt, Reiter mit „Diese Einstellung merken“), Versandprotokoll mit Verlauf und Beleg,
Empfangsprotokoll mit PDF-Vorschau. `meinfax://new?to=…&title=…&ref=…` füllt die Maske nur vor und sendet nie.
Geöffnete Dateien (Dock, „Öffnen mit“, PDF-Dienst) landen im Sendeformular. Aktenzeichen, Betreff, z. Hd. und
Webhook-Secret werden nie gemerkt. Entwicklerhilfe: `MEINFAX_SNAPSHOT_DIR` (nur mit entsperrter Sitzung nutzbar).

**Kurzbefehle und AppleScript:** „Faxstatus abfragen“, „Ungelesene Faxe zählen“, „Fax vorbereiten“ (öffnet nur die Maske) und
„Fax senden“ (legt den Auftrag angehalten an, fragt mit Empfänger und Seitenzahl nach, gibt erst nach „Senden“ frei; bei
Ablehnung oder fehlender Rückfrage wird der Auftrag verworfen). AppleScript: `fax status`, `count unread faxes`,
`prepare fax "040…" subject … reference … document …`, `send fax "040…" document … ` (Dialog, Standardknopf „Abbrechen“).

### iOS / iPadOS „Mein Fax“

Dritte Zielscheibe (`-scheme MeinFaxiOS`, Simulator: `-destination 'generic/platform=iOS Simulator'`): Senden (Datei auswählen,
Rückfrage vor dem Versand), Gesendet mit Verlauf und Beleg, Empfangen mit PDF-Ansicht und Teilen, Einstellungen. Gleiche Kit-Bausteine
wie am Mac. Im Simulator gegen den Mock-Server geprüft (Senden-Maske, Versandprotokoll); Empfang, Detailansicht und Versand
auf dem Gerät nicht geprüft; Gerätebau braucht ein Entwicklerteam. Kurzbefehle, Teilen-Erweiterung und Scan fehlen noch.

## Installer (macOS)

`installer/build-pkg.sh` baut `installer/out/MeinFax-<Version>.pkg` (beide Apps, universal, Release). Das Bauen braucht kein
`sudo`. Ohne Zertifikate ist das Paket **nicht signiert und nicht notarisiert** (macOS fragt beim Öffnen nach). Mit
Developer-ID-Zertifikaten: `APP_SIGN="Developer ID Application: …" PKG_SIGN="Developer ID Installer: …" installer/build-pkg.sh`;
Notarisierung danach mit `xcrun notarytool`. Die Installation selbst ist nicht ausgeführt worden. Der Faxserver ist nicht
Teil des Pakets (Container, siehe oben).

## MCP-Server (`fax-mcp`)

`pip install -e ".[mcp]"`, dann in der MCP-Konfiguration des Assistenten `fax-mcp` (stdio) eintragen; der Server-Kontext
kommt wie bei der CLI aus `~/.config/myfax/config.yaml` oder `MYFAX_SERVER`/`MYFAX_TOKEN`. Werkzeuge: `fax_status`,
`fax_list_jobs`, `fax_get_job`, `fax_list_received`, `fax_save_received`, `fax_mark_received_read`, `fax_prepare`,
`fax_hold`, `fax_cancel`. **Ein Modell sendet nie von selbst:** `fax_prepare` legt den Auftrag nur angehalten an.
`fax_release` gibt es nur mit `MYFAX_MCP_ALLOW_RELEASE=1` (oder `--allow-release`) und verlangt die Zielnummer als
Bestätigung. Dateien liest der Server nur aus Verzeichnissen in `MYFAX_MCP_ROOTS` (durch `:` getrennt); ohne die Variable
gehen nur Textfaxe.

## Bausteine

| Teil | Aufgabe |
|---|---|
| `core/service.py` | Operationskatalog: alle Funktionen des Servers; alle Schnittstellen sind Fassaden davor |
| `core/worker.py` | pro Transport (Leitung) ein Thread, ein Auftrag zur Zeit |
| `transports/` | `fritzbox` (SFF-Upload), `mock`; Treiber für Anbieter-APIs/Softfax geplant |
| `render/` | beliebige Eingaben → PDF, Deckblatt, Sendebericht |
| `server/app.py` | REST + SSE; Spezifikation unter `/openapi.json` |
| `cli/` | `fax` |

## Wichtige Regeln

* **Faxeingang löscht nichts, was nicht verifiziert kopiert ist.** Standard: Faxe bleiben auf der Box
  (`delete_source: false`). Mit `true` wird die Quelle erst nach SHA-256-Vergleich der abgelegten
  Kopie entfernt. Kopien gesendeter Faxe (`Send_…`) werden nie als Eingang importiert und standardmäßig
  nicht angefasst. Inhaltsgleiche Faxe mit verschiedenem Dateinamen bleiben getrennte Einträge.
* **Kein automatischer Wiederholungsversuch nach Verbindungsaufbau.** Ein Abbruch mitten in der
  Übertragung kann beim Empfänger ein Teilfax hinterlassen. Standard ist deshalb: Wiederholung nur
  bei `not_connected` (besetzt, keine Antwort, Transport weg). `--retry-on after_connect` ist
  ausdrückliches Opt-in.
* **Ausgang unklar (`unknown`) wird nie automatisch wiederholt**, auch nicht nach einem Neustart
  während der Übertragung. `fax resubmit --force` bestätigt das Risiko einer Doppelzustellung.
* **Zeitsperre im Server** (`--send-at`, `--not-after`, `--window`), nicht in Skripten.
* Das Aktenzeichen auf dem Deckblatt wird nie geraten.
* Sendebericht = Zugangsindiz, kein Zugangsbeweis.
* `cmd`-Hooks führen Programme auf dem Server aus und sind standardmäßig aus.

## Exit-Codes der CLI

`0` ok · `10` abgelehnt · `11` Server nicht erreichbar · `12` nie verbunden · `13` Abbruch nach
Verbindungsaufbau (Teilfax möglich) · `14` Ausgang unklar · `15` Wartezeit abgelaufen ·
`16` abgebrochen · `17` verfallen · `20` Eingabefehler · `21` nicht angemeldet

## Offen

* FRITZ!Box-Transport gegen echte Box prüfen, insbesondere die Abbildung der Box-Statuscodes auf
  Phasen und `--resolution standard`.
* Faxeingang (`receive/fritz_smb.py`): aus dem bewährten Puller portiert und mit Fake-Box getestet, gegen eine echte Box noch nicht.
* Transport-Treiber für Anbieter-APIs und Softfax (Asterisk/spandsp).
* DEVONthink-Auflösung im Client, Druckpfad (PDF-Dienst-Verknüpfung ist angelegt), Installer signieren/notarisieren, iOS: Teilen-Erweiterung, Scan, Kurzbefehle. Kurzbefehle und AppleScript sind gebaut; „Fax senden“ mit Rückfrage (Kurzbefehl und AppleScript) ist nur kompiliert, der Dialog nicht durchgespielt. Hauptapp (Senden, Versand- und Empfangsprotokoll) und MCP-Server sind gegen den Mock-Server geprüft, nicht gegen eine echte Box.
* Rechte, Lizenz und Herkunft: siehe `NOTICE.md`.
