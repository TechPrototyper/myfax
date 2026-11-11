import AppKit
import MeinFaxKit
import MeinFaxUI

/// Entwicklerhilfe: schreibt den Fensterinhalt als PNG, ohne Bildschirmzugriff und unabhängig vom Desktop.
///   MEINFAX_SNAPSHOT_DIR=/pfad  MEINFAX_START_SECTION=send|sent|received  MEINFAX_SELECT_FIRST=1
/// Ohne diese Variable hat der Code keine Wirkung.
@MainActor
enum DevSnapshot {
    static var directory: URL? {
        ProcessInfo.processInfo.environment["MEINFAX_SNAPSHOT_DIR"].map { URL(fileURLWithPath: $0) }
    }

    static func run(status: StatusModel, nav: Navigation) async {
        guard let dir = directory else { return }
        let env = ProcessInfo.processInfo.environment
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        try? await Task.sleep(for: .seconds(2.5))
        if let name = env["MEINFAX_START_SECTION"], let s = AppSection(rawValue: name) { nav.section = s }
        try? await Task.sleep(for: .seconds(1.5))
        if env["MEINFAX_SELECT_FIRST"] == "1" {
            if nav.section == .sent, let all = try? await status.client?.jobs(), !all.isEmpty { nav.selectedJob = all[min(Int(env["MEINFAX_SELECT_INDEX"] ?? "0") ?? 0, all.count - 1)].id }
            if nav.section == .received, let first = try? await status.client?.received(limit: 1).first { nav.selectedReceived = first.id }
            try? await Task.sleep(for: .seconds(1.5))
        }
        let scheme = env["MEINFAX_SCHEME"] == "light" ? NSAppearance.Name.aqua : .darkAqua
        for w in NSApp.windows { w.appearance = NSAppearance(named: scheme) }
        try? await Task.sleep(for: .seconds(0.6))
        if let win = NSApp.windows.first(where: { $0.title == "Mein Fax" }) {
            // Fenster auf den Bildschirm holen und nur dieses Fenster aufnehmen (kein Desktop, keine anderen Fenster).
            if let screen = NSScreen.main { win.setFrameOrigin(NSPoint(x: screen.frame.minX + 80, y: screen.frame.maxY - win.frame.height - 120)) }
            win.makeKeyAndOrderFront(nil)
            NSApp.activate(ignoringOtherApps: true)
            try? await Task.sleep(for: .seconds(1.0))
            let out = dir.appending(path: "\(nav.section.rawValue).png").path
            let task = Process()
            task.executableURL = URL(fileURLWithPath: "/usr/sbin/screencapture")
            task.arguments = ["-x", "-o", "-l", String(win.windowNumber), out]
            try? task.run(); task.waitUntilExit()
        }
        NSApp.terminate(nil)
    }
}
