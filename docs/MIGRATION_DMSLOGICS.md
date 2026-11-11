# Plan: MyFax als Faxkanal von dmsLogics

Stand 11.11.2026. Entwurf zur Entscheidung, **nichts davon ist umgesetzt**. Das laufende System (Fax-Puller, `fax_send`
im ocr-worker, Ordner `dmslogics-ausgang/fax/senden`) bleibt unverändert, solange die Abbruchkriterien unten nicht
erfüllt sind. Grundsatz: Never change a running system. Jede Phase ist einzeln umkehrbar, und bis zur Phase 4 sendet
ausschließlich das alte System echte Faxe.

## 1. Ziel

1. MyFax löst den heutigen Fax-Code in cayadown/dmsLogics (Puller, Sender, Deckblatt, Sendebericht) als eigenständigen,
   getesteten Dienst ab.
2. dmsLogics und MyFax sind in beide Richtungen verbunden. Das nützt beiden Seiten:
   * **dmsLogics bekommt** einen Faxkanal mit Warteschlange, Zeitsperre, Wiederholregeln, Alternativnummern, Live-Status und
     sauberer Teilfax-Semantik, statt eigenen Faxcode zu pflegen.
   * **MyFax bekommt** Akten, Empfänger und Aktenzeichen als Quelle für die Sendemaske und das Faxarchiv als Senke. MyFax
     wird damit auch ohne dmsLogics nutzbar (Standalone), mit dmsLogics aber deutlich mehr wert. Der Connector ist als
     Schnittstelle gebaut, DEVONthink oder ein anderes DMS ließen sich später genauso anbinden.

## 2. Ist-Stand (aus FAX_KANAL.md, Memory, Code)

Eingang: Box 6660 Cable → SMB → `fax_puller.py` (Pod) → `dmslogics-scans/fax/` → `scan_intake` (channel=fax, Richtung immer Eingang)
→ DocumentIngestWorkflow. Box-Kopien gesendeter Faxe (`Send_…`) gehen seit 27.10. nach `fax-gesendet/`.
Ausgang: Datei `fax/senden/<Titel>_<Zielnummer>.pdf` → `FaxSendWorkflow` → Deckblatt (Erkennung/Erzeugung) → `FritzFax`-Upload →
Sendebericht als Seite 1 → `outgoing_documents` (doc_type fax) → `fax/versendet|fehler`. Aktenzuordnung der Ausgangspost
geschieht von Hand.
Betriebsregeln, die heute in Köpfen und Skripten stecken: eine Datei zur Zeit, Zeitsperre, Teile ≤ 8 Seiten, bei Abbruch
andere Nummer des Gerichts, 20-Minuten-Wiederholung, Konvolute nie als Ganzes.

## 3. Funktionsabgleich

| Heute (cayadown) | MyFax | Lücke |
|---|---|---|
| FRITZ!Box-Upload, Status, Abbruchcodes | `transports/fritzbox.py` (portiert) | **nie gegen echte Box getestet**, Statuscode-Abbildung offen |
| Zielnummer aus Dateiname | `to` im JobSpec, Ordner-Adapter fehlt | Drop-Ordner-Adapter bauen (Phase 2) |
| Deckblatt erkennen/erzeugen | `render/cover` (Seite 1 allein, lokale Zeit, typografische Anführungszeichen geprüft) | die drei bekannten Macken sind im neuen Code nicht vorhanden |
| Sendebericht als Seite 1 + SHA | `render/` Sendebericht (`first-page`/`separate`/`off`) | Feldgleichheit mit `metadata.fax.sendebericht` prüfen |
| keine Wiederholung nach Verbindung | Standard im Server, Opt-in `after_connect` | deckt sich |
| 20-Minuten-Wiederholung bis OK | `retry` (max, interval, on) | deckt sich, mit Zeitsperre |
| Alternativnummer des Gerichts von Hand | `alt_numbers` im JobSpec | Fallback-Logik prüfen: Wechsel erst nach Abbruch beider Versuche? |
| Konvolut in Teile ≤ 8 Seiten von Hand | **fehlt** | Funktion `split_pages` (max. Seiten je Fax, Zusatzzeile „Teil 2 von 3“) |
| eine Datei zur Zeit | ein Auftrag je Leitung | deckt sich, einfacher |
| Zeitsperre im Skript | `schedule` (send_at/not_after/window) im Server | deckt sich |
| Eingang per SMB-Puller | `receive/fritz_smb.py` | nur mit Fake-Box getestet |
| Ausgangspost, Dokumentpipeline (OCR, DT, Embeddings, Twenty) | – | bleibt Aufgabe von dmsLogics |

## 4. Zielbild

```
                 ┌──────────── dmsLogics ────────────┐
 Akten, Empfänger│ cayadown-MCP / Storage            │ Ausgangspost, Eingang, Fristen
        ▲        └──────▲───────────────────▲────────┘        ▲
        │ lesen         │ schreiben         │ Ordner/API      │
   ┌────┴───────────────┴───────────────────┴───────┐         │
   │  MyFax-Server: DMS-Connector (Plug-in)         │─────────┘
   │  Warteschlange · Transport (FRITZ!Box) · Regeln │
   └───────▲───────────────────────────┬────────────┘
           │ REST/SSE/MCP              │ SMB/HTTP
   Apps, CLI, Kurzbefehle, MCP-Assistent   FRITZ!Box
```

### 4.1 Lesen (dmsLogics → MyFax)

* Empfängerverzeichnis (Name, Faxnummern inkl. Alternativnummer, Notiz „bricht bei > 8 Seiten ab“) als Auswahl in der Sendemaske
  und für `alt_numbers`.
* Akten und Vorgänge zur Auswahl; die Aktenzeichen der gewählten Akte stehen zur Auswahl bereit, sie werden **nie ungefragt
  gesetzt**. Das Aktenzeichen auf dem Deckblatt bleibt eine Entscheidung der Nutzerin oder des Nutzers.
* Fristen der Akte neben der Sendemaske (reine Anzeige).
* Verlauf je Akte: bisherige Faxe mit Beleg.

### 4.2 Schreiben (MyFax → dmsLogics)

* Auftrag beendet → Ausgangspost-Eintrag `doc_type=fax` mit Beleg (Sendebericht + gesendete Fassung), `metadata.fax.sendebericht`
  (SHA-256, Zeiten, Seiten, CAPI-Grund), Verknüpfung mit Akte und Vorgang, wenn bei der Übergabe angegeben.
* Eingang: empfangene Faxe kommen weiter als Datei in `dmslogics-scans/fax/` (bewährter Weg, `scan_intake` bleibt zuständig)
  oder später über die API; die Zuordnung zur Akte macht weiter das Regelwerk.
* Schreibzugriff auf dmsLogics **nur über dessen eigene Schnittstellen** (MCP/API/Ordner). Kein direkter Datenbankzugriff, keine
  Löschungen in `documents` (caya-guard).

### 4.3 Wer löst den Versand aus?

* **Stufe A (kompatibel):** MyFax überwacht einen eigenen Ordner mit demselben Vertrag wie heute (`<Titel>_<Nummer>.pdf`).
  dmsLogics muss nichts ändern.
* **Stufe B (Ziel):** dmsLogics-Kanal `fax_myfax` ruft die REST-API (`POST /v1/jobs`, Idempotenzschlüssel = outgoing_id) und
  hört auf den Ereignisstrom oder einen Webhook. Der Faxcode im ocr-worker entfällt.

## 5. Phasen

Jede Phase hat ein Ergebnis, ein Go/No-Go und einen Rückweg. Bereitstellungen im Cluster macht Tim (Flux, Gitea); ich
bereite Änderungen und Befehle vor.

### Phase 0: Absichern, ohne Eingriff (MyFax-Seite, 1–2 Tage)
* Box-Transport gegen die echte Box **nur lesend** prüfen (Login, Leitungsstatus, Erreichbarkeit vom Mac). Kein Fax.
* Lücke `split_pages` (und Zusatzzeile Teil x von y) bauen; Fallback-Logik für `alt_numbers` mit Tests.
* Contract-Tests gegen aufgezeichnete Antworten der Box (Statuscodes, Abbruchfälle 13057/13077, „FAXSEND_CONNECTED“).
* **Go:** alle Tests grün, Box-Lesezugriff bestätigt. Rückweg: entfällt, nichts verändert.

### Phase 1: Schattenbetrieb Eingang (2 Wochen)
* MyFax-Server im Cluster (Namespace `myfax`, eigener Pod, kein Zugriff auf `dmslogics`-Daten). Liest die Box **parallel**
  mit `delete_source: false`, schreibt in einen eigenen Ordner `myfax-schatten/fax/`. Der Puller bleibt Besitzer von `dmslogics-scans/fax/`.
* Täglicher Abgleich: gleiche Dateien, gleiche SHA-256, gleiche Zeitstempel, gleiche Absender wie der Puller.
* **Go:** 100 % Übereinstimmung über 14 Tage, mindestens ein echter Eingang jeder Art (kurz, lang, anonym).
  **No-Go/Rückweg:** Pod abschalten; nichts am Produktionspfad geändert.

### Phase 2: Connector lesend, Apps (parallel zu 1)
* Connector „dmsLogics lesen“: Empfänger, Akten, Aktenzeichen, Fristen über die vorhandene MCP-Schnittstelle (nur Leserechte,
  eigener Token). Anzeige in Mac-App, iOS-App und CLI.
* Drop-Ordner-Adapter (Stufe A), zunächst **gegen den Testordner** und den Mock-Transport.
* **Go:** Maske zeigt Akten und Empfänger korrekt; kein Schreibzugriff nötig. Rückweg: Connector abschalten.

### Phase 3: Sendetest mit Testgegenstelle (1 Woche)
* Zugriff auf die Box teilen sich zwei Sender nicht: MyFax sendet **nur in definierten Zeitfenstern**, in denen das alte System
  nichts sendet (Absprache, kein gleichzeitiger Versand; die Box weist sonst mit „nicht in Ruhe“ ab). Technisch: in
  `dmslogics-ausgang/fax/senden` darf währenddessen nichts liegen, MyFax prüft das vor dem Start nicht selbst, deshalb
  **Handsteuerung durch Tim**, kein Automatismus.
* Nur neutrale Testseiten an die Testgegenstelle simple-fax (0531 49059113); 3-, 8- und 23-seitige Testfaxe, Teilung,
  Wiederholung, Abbruch durch Auflegen. Sendebericht und Beleg mit dem alten System vergleichen.
* **Go:** 10 Testfaxe, Verhalten der Fehlerfälle wie erwartet (kein Auto-Retry nach Verbindung, Teilfax-Hinweis sichtbar).
  Rückweg: MyFax-Sendeleitung deaktivieren (`transports` leeren).

### Phase 4: Schreiben nach dmsLogics (Ausgangspost)
* Connector „dmsLogics schreiben“: Ausgangspost-Eintrag mit Beleg, Akten-/Vorgangs-Verknüpfung. Zuerst gegen eine Test-Akte,
  dann gegen die echte; **kein Löschen**, nur Anlegen und Verknüpfen.
* Doppelte Einträge ausschließen: Idempotenzschlüssel (`outgoing_id`/Auftrags-ID), Prüfung vor dem Anlegen.
* **Go:** zehn Testfaxe erzeugen je genau einen Ausgangspost mit Beleg, richtiger Akte, richtiger SHA-256.
  Rückweg: Connector abschalten, Belege liegen weiter im MyFax-Archiv.

### Phase 5: Umschalten des Ausgangs (Entscheidung, kein Automatismus)
* Voraussetzung: Phasen 0–4 grün **und** kein laufendes Verfahren, das auf einen Fristlauf per Fax angewiesen ist, in den
  nächsten Tagen (Terminierung mit Tim, kein Wechsel vor einer Frist).
* Stufe B in dmsLogics: Kanal `fax_myfax` hinter einem **Schalter pro Auftrag** (Standard: altes System). Erste echte Faxe
  bewusst an unkritische Empfänger, danach Gerichte.
* Das alte `fax/senden` bleibt vollständig eingerichtet und ein Umschalten zurück ist eine Konfigurationsänderung.
* **Go/No-Go je Woche:** keine ungeklärten Ausgänge, keine Doppelzustellung, Belege vollständig.

### Phase 6: Eingang übernehmen, Altsystem zurückbauen
* Puller abschalten, MyFax übernimmt den Eingang mit `delete_source: false`, später `true` (nur nach SHA-geprüfter Kopie).
  Altcode bleibt im Repository (Tag), wird aber nicht mehr ausgerollt. Die vier Testseiten-Dubletten vom 20.10. werden **nicht**
  gelöscht (caya-guard).

## 6. Risiken und Gegenmaßnahmen

| Risiko | Gegenmaßnahme |
|---|---|
| Transport nie gegen echte Box getestet | Phase 0 und 3, Schattenbetrieb, Rückweg ohne Datenverlust |
| zwei Sender an einer Box | getrennte Zeitfenster, Handsteuerung in Phase 3, später ein Sender |
| Wächter caya-guard bei Löschungen in `documents` | MyFax löscht dort nie; nur Anlegen/Verknüpfen |
| Deploy über Flux/Gitea (Klassifikatorsperre „Production Deploy“) | Manifeste vorbereiten, Rollout durch Tim |
| falsche kubectl-Kontexte (geostack statt matrix) | im Plan: vor jedem Befehl `kubectl config current-context` = `admin@matrix` |
| Zeitsperre/Fristen: Fax geht zu früh oder zu spät | Zeitsperre im Server, Phase 5 nicht vor Fristen |
| Doppelzustellung bei unklarem Ausgang | Status `unknown` wird nie automatisch wiederholt; Idempotenzschlüssel |
| Gegenstelle bricht ab (VG-Nummern) | `alt_numbers`, `split_pages`, Wiederholregel, Mail-Rückfall als Hinweis im Beleg |
| Rechte am Code, Lizenz IPPFritzFax | vor jeder Veröffentlichung klären (NOTICE.md); für den privaten Eigenbetrieb unkritisch |
| Aktenzeichen falsch zugeordnet | nur Vorschlag, nie automatisch auf das Deckblatt |

## 7. Schnittstellen und Datenzuordnung

| MyFax | dmsLogics |
|---|---|
| Job-ID | `outgoing_documents.metadata.myfax_job_id` (Idempotenz) |
| `to`, `alt_numbers` | `recipient` (Name, Faxnummern) |
| Sendebericht-Felder | `metadata.fax.sendebericht` (Ergebnis, Zeiten, Dauer, Seiten, CAPI-Grund, SHA-256) |
| Beleg-PDF | Datei der Ausgangspost (`/documents/outgoing/<id>.pdf`) |
| Akte/Vorgang | `link_document_to_case(doc_kind='outgoing', case_id, vorgang_id)` |
| Empfangenes Fax | Datei nach `dmslogics-scans/fax/` (channel=fax) |
| Fristen (nur lesen) | `list_fristen` je Akte |

Authentifizierung: eigener, minimal berechtigter Zugang für MyFax (lesend, in Phase 4 zusätzlich Anlegen/Verknüpfen von Ausgangspost).
Secrets nur als Kubernetes-Secret, nie in Logs oder Konfigurationsdateien im Repository.

## 8. Aufwand (grobe Schätzung)

Phase 0: 1–2 Tage · Phase 1: 1 Tag Aufbau + 2 Wochen Beobachtung · Phase 2: 3–4 Tage · Phase 3: 1 Woche Test ·
Phase 4: 3–4 Tage · Phase 5: laufend nach Terminlage · Phase 6: 1 Tag. Reine Entwicklung etwa 2 bis 3 Wochen, Kalenderzeit durch die
Beobachtungsphasen eher 6 bis 8 Wochen.

## 9. Entscheidungspunkte für Tim

1. Soll Phase 0 (lesender Boxtest vom Mac aus) starten? Das braucht nur Ihr Go für den Lesezugriff und die Zugangsdaten aus dem Secret
   (Kennwort wird nie angezeigt).
2. Zeitfenster für Phase 3 und ein Stichtag, vor dem keine Umschaltung stattfindet.
3. Stufe B in cayadown: gleiche Codebasis (Repo `cayadown`, Branch main) oder ein getrennter Branch mit Flux-Freigabe?
4. Eigener Namespace `myfax` im Cluster `matrix` oder zunächst nur der Mac als Host (Container lokal)?
5. Verhalten bei zwei Gegenstellennummern (alt/neu): automatischer Wechsel nach dem ersten Abbruch oder nur auf Zuruf?

## 10. Abbruchkriterien

Der Plan wird gestoppt, wenn (a) der Boxtest in Phase 0/3 Unterschiede zum Altsystem zeigt, die nicht binnen einer Woche erklärt
sind, (b) ein ungeklärter Ausgang oder eine Doppelzustellung auftritt, oder (c) ein laufendes Verfahren den Wechsel nicht zulässt.
Dann bleibt alles beim heutigen System, ohne Nacharbeit.
