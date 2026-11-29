import AppKit
import MeinFaxKit
import MeinFaxUI

/// Entwicklerhilfe: schreibt nur das eigene Fenster als PNG (kein Desktop, keine anderen Fenster) und beendet die App.
///   MEINFAX_SNAPSHOT_DIR=/pfad
///   MEINFAX_START_SECTION=send|sent|received|settings|help
///   MEINFAX_SELECT_FIRST=1 [MEINFAX_SELECT_INDEX=n]   Eintrag im Protokoll auswählen
///   MEINFAX_SCHEME=light|dark                          Erscheinungsbild der ganzen App (ohne Angabe: System)
///   MEINFAX_DEMO=1                                     Sendemaske mit Beispieldaten füllen (sendet nichts)
///   MEINFAX_SHOW_ADVANCED=1                            „Weitere Optionen“ aufklappen
///   MEINFAX_SNAPSHOT_NAME=name                         Dateiname ohne Endung (sonst der Abschnitt)
/// Zusätzlich entsteht menus.txt mit den Titeln der Menüleiste. Ohne MEINFAX_SNAPSHOT_DIR hat der Code keine Wirkung.
@MainActor
enum DevSnapshot {
    private static var env: [String: String] { ProcessInfo.processInfo.environment }

    static var directory: URL? { env["MEINFAX_SNAPSHOT_DIR"].map { URL(fileURLWithPath: $0) } }

    /// Setzt das Erscheinungsbild für die ganze App, bevor das erste Fenster entsteht. Nur am Fenster gesetzt
    /// folgten Seitenleiste und Symbolleiste weiter dem System (deshalb blieb „light“ früher dunkel).
    static func applyAppearance() {
        guard directory != nil else { return }
        switch env["MEINFAX_SCHEME"] {
        case "light": NSApp.appearance = NSAppearance(named: .aqua)
        case "dark": NSApp.appearance = NSAppearance(named: .darkAqua)
        default: break
        }
    }

    static func run(status: StatusModel, send: SendViewModel, nav: Navigation, openSettings: () -> Void, openHelp: () -> Void) async {
        guard let dir = directory else { return }
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        applyAppearance()
        let target = env["MEINFAX_START_SECTION"] ?? "send"
        if let main = NSApp.windows.first(where: { $0.identifier?.rawValue.contains("main") == true }) ?? NSApp.windows.first {
            main.setContentSize(NSSize(width: 1100, height: 720))
        }
        try? await Task.sleep(for: .seconds(2.0))
        if let s = AppSection(rawValue: target) { nav.section = s }
        if env["MEINFAX_SHOW_ADVANCED"] == "1" { nav.showAdvancedOptions = true }
        if env["MEINFAX_DEMO"] == "1" {
            send.recipientsText = "040 123456"
            send.draft.title = "Antrag auf Fristverlängerung"
            send.add(name: "Antrag auf Fristverlängerung.txt", data: Data("Beispieltext für die Vorschau.\n".utf8))
        }
        try? await Task.sleep(for: .seconds(1.5))
        if env["MEINFAX_SELECT_FIRST"] == "1" {
            if nav.section == .sent, let all = try? await status.client?.jobs(), !all.isEmpty {
                nav.selectedJob = all[min(Int(env["MEINFAX_SELECT_INDEX"] ?? "0") ?? 0, all.count - 1)].id
            }
            if nav.section == .received, let first = try? await status.client?.received(limit: 300).first { nav.selectedReceived = first.id }
            try? await Task.sleep(for: .seconds(2.0))
        }
        if target == "settings" { openSettings() }
        if target == "help" { openHelp() }
        try? await Task.sleep(for: .seconds(1.0))
        writeMenus(to: dir.appending(path: "menus.txt"))

        let win: NSWindow? = switch target {
        case "settings": NSApp.windows.first { $0.isVisible && $0.identifier?.rawValue.contains("Settings") == true }
            ?? NSApp.windows.first { $0.isVisible && $0.identifier?.rawValue.contains("main") != true && $0.canBecomeKey }
        case "help": NSApp.windows.first { $0.isVisible && $0.identifier?.rawValue.contains("help") == true }
        default: NSApp.windows.first { $0.identifier?.rawValue.contains("main") == true } ?? NSApp.windows.first { $0.isVisible }
        }
        if let win {
            if let screen = NSScreen.main { win.setFrameOrigin(NSPoint(x: screen.frame.minX + 80, y: screen.frame.maxY - win.frame.height - 120)) }
            // Nur nach vorn holen, nicht aktivieren: die Aufnahme darf dem Nutzer nicht den Tastaturfokus nehmen.
            win.orderFrontRegardless()
            try? await Task.sleep(for: .seconds(1.2))
            let name = env["MEINFAX_SNAPSHOT_NAME"] ?? target
            let task = Process()
            task.executableURL = URL(fileURLWithPath: "/usr/sbin/screencapture")
            task.arguments = ["-x", "-o", "-l", String(win.windowNumber), dir.appending(path: "\(name).png").path]
            try? task.run(); task.waitUntilExit()
        }
        NSApp.terminate(nil)
    }

    private static func writeMenus(to url: URL) {
        var lines: [String] = []
        for top in NSApp.mainMenu?.items ?? [] {
            lines.append(top.title)
            for item in top.submenu?.items ?? [] where !item.isSeparatorItem {
                let mods = item.keyEquivalentModifierMask
                let key = item.keyEquivalent.isEmpty ? "" : "  [" + (mods.contains(.shift) ? "⇧" : "") + (mods.contains(.option) ? "⌥" : "")
                    + (mods.contains(.control) ? "⌃" : "") + (mods.contains(.command) ? "⌘" : "") + item.keyEquivalent.uppercased() + "]"
                lines.append("    \(item.title)\(key)")
            }
        }
        try? lines.joined(separator: "\n").write(to: url, atomically: true, encoding: .utf8)
    }
}
