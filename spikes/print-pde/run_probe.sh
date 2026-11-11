#!/bin/bash
# Reproduziert den PDE-Spike. Legt eine TEST-Warteschlange "MeinFaxProbe" an und entfernt sie danach wieder.
#   ./run_probe.sh user     Plugin unter ~/Library/Printers (ohne sudo)
#   ./run_probe.sh system   Plugin unter /Library/Printers/MeinFaxProbe (sudo-Abfrage)
# Ergebnis: Zeile "bundle +load" im Unified Log = das Druckdialog-System hat das Plugin geladen.
set -euo pipefail
cd "$(dirname "$0")"
MODE="${1:-user}"
SDKFW="$(xcrun --sdk macosx --show-sdk-path)/System/Library/Frameworks/ApplicationServices.framework/Versions/A/Frameworks"
B=build/Probe.plugin
rm -rf build; mkdir -p $B/Contents/MacOS build
cat > $B/Contents/Info.plist <<'PL'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
<key>CFBundleIdentifier</key><string>dev.meinfax.local.probe</string>
<key>CFBundleName</key><string>Probe</string><key>CFBundleExecutable</key><string>Probe</string>
<key>CFBundlePackageType</key><string>BNDL</string><key>CFBundleVersion</key><string>1</string>
<key>NSPrincipalClass</key><string>MFPlugin</string><key>PMSandboxCompatiblePDEs</key><true/>
</dict></plist>
PL
clang -bundle -fobjc-arc -arch arm64 -mmacosx-version-min=26.0 -F"$SDKFW" -framework Cocoa \
  -framework ApplicationServices -o $B/Contents/MacOS/Probe probe.m
codesign -s - --force $B >/dev/null
swiftc -O harness.swift -o build/harness 2>/dev/null
if [ "$MODE" = system ]; then
  DEST=/Library/Printers/MeinFaxProbe; sudo mkdir -p "$DEST"; sudo rm -rf "$DEST/Probe.plugin"; sudo cp -R $B "$DEST/"
else
  DEST="$HOME/Library/Printers/MeinFaxProbe"; mkdir -p "$DEST"; rm -rf "$DEST/Probe.plugin"; cp -R $B "$DEST/"
fi
sed "s#^\*APDialogExtension:.*#*APDialogExtension: \"$DEST/Probe.plugin\"#" probe.ppd > build/probe.ppd
lpadmin -p MeinFaxProbe -E -v socket://127.0.0.1:9 -P build/probe.ppd
trap 'lpadmin -x MeinFaxProbe || true' EXIT
T0=$(date '+%Y-%m-%d %H:%M:%S')
timeout 25 ./build/harness MeinFaxProbe >/dev/null 2>&1 || true
sleep 1
echo "--- Unified Log seit $T0 (leer = Plugin wurde NICHT geladen):"
/usr/bin/log show --start "$T0" --style compact --predicate 'eventMessage CONTAINS "MeinFaxPDE"' | grep -v -e "log run noninteractively" -e "^Timestamp" -e "^Filtering" || true
[ "$MODE" = system ] && echo "Aufraeumen: sudo rm -rf /Library/Printers/MeinFaxProbe"
