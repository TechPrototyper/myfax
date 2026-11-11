# Spike: eigene Reiter im Druckdialog (PDE) – Stand 11.11.2026, macOS 26.7.1, SDK 27.2

**Frage:** Kann "Mein Fax" als Drucker eigene Reiter (Print Dialog Extension, PDE) im Systemdruckdialog zeigen?

## Belegt
* Das SDK (macOS 27.2) enthält `PDEPluginInterface.h` mit den Protokollen `PDEPlugIn`/`PDEPanel`.
  Nicht als veraltet markiert, in macOS 13 modernisiert (`initWithBundle:`), nur auf iOS nicht verfügbar.
* Ein minimales Plugin (ein Panel mit Textfeld) baut, ist ad hoc signiert und **lädt für sich allein**
  (`+load` erscheint im Unified Log).
* Eine Testwarteschlange mit PPD und `*APDialogExtension: "~/Library/Printers/MeinFaxProbe/Probe.plugin"`
  wurde angelegt (`lpadmin` meldet: "Printer drivers are deprecated and will stop working in a future version
  of CUPS"). Der Druckdialog öffnet sich für diese Warteschlange.
* **Der Druckdialog lädt das Plugin nicht**: weder `+load` noch `initWithBundle:` noch `PDEPanelsForType:`
  erscheinen im Log (Positivkontrolle: direktes Laden loggt). Getestet mit Plugin im Benutzerordner.

## Offen
* Ob ein Plugin unter `/Library/Printers/…` (Systempfad, braucht sudo) geladen wird: `./run_probe.sh system`.
* Ob eine Developer-ID-Signatur nötig ist.

## Folgerungen
* Selbst wenn PDEs gingen: Eine PPD-Warteschlange wird von CUPS als veraltet gemeldet, und Optionen kämen nur
  über Job-Attribute zum Server (freie Texte wie die Faxnummer sind in PPD-Optionen nicht vorgesehen).
* **Tragfähiger Weg:** PDF-Dienst ("PDF ▾ → An Mein Fax senden", wie bei Deiner DEVONthink-Anbindung):
  Der Druckdialog übergibt die fertige PDF an die App, die alle Parameter in einer eigenen Oberfläche mit
  Reitern und "Diese Einstellung merken" abfragt. Kein Systemeingriff, kein Treiber, kein sudo für Nutzer.
