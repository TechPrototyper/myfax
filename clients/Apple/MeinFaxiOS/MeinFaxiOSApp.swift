import MeinFaxKit
import MeinFaxUI
import SwiftUI

@main
struct MeinFaxiOSApp: App {
    @State private var status: StatusModel
    @State private var send: SendViewModel
    @State private var tab: AppTab = .send

    enum AppTab: Hashable { case send, sent, received, settings }

    init() {
        let s = StatusModel()
        let vm = SendViewModel(status: s)
        _status = State(initialValue: s)
        _send = State(initialValue: vm)
        // Entwicklerhilfen für Aufnahmen im Simulator. Ohne die Variablen ohne Wirkung; gesendet wird nie.
        let env = ProcessInfo.processInfo.environment
        switch env["MEINFAX_START_TAB"] {
        case "sent": _tab = State(initialValue: .sent)
        case "received": _tab = State(initialValue: .received)
        case "settings": _tab = State(initialValue: .settings)
        default: break
        }
        if env["MEINFAX_DEMO"] == "1" {
            vm.recipientsText = "040 123456"
            vm.draft.title = "Antrag auf Fristverlängerung"
            vm.add(name: "Antrag auf Fristverlängerung.txt", data: Data("Beispieltext für die Vorschau.\n".utf8))
        }
    }

    var body: some Scene {
        WindowGroup {
            // iPhone: Tab-Leiste des Systems. iPad: Tab-Leiste oben, auf Wunsch als Seitenleiste;
            // die Protokolle sind dort zweispaltig (NavigationSplitView).
            TabView(selection: $tab) {
                Tab("Senden", systemImage: "square.and.pencil", value: AppTab.send) { SendScreen(status: status, send: send) }
                Tab("Gesendet", systemImage: "paperplane", value: AppTab.sent) { SentScreen(status: status) }
                Tab("Empfangen", systemImage: "tray", value: AppTab.received) { ReceivedScreen(status: status) }
                    .badge(status.unread)
                Tab("Einstellungen", systemImage: "gear", value: AppTab.settings) { SettingsScreen(status: status) }
            }
            .tabViewStyle(.sidebarAdaptable)
            .environment(\.locale, Locale(identifier: "de_DE"))
            .onOpenURL { url in
                // Dateien („Öffnen in“, Teilen) und meinfax://new?to=… füllen nur die Maske vor. Gesendet wird nie von selbst.
                if url.isFileURL { tab = .send; Task { await send.addFiles([url]) } }
                else if send.apply(url: url) { tab = .send }
            }
            .task { status.start() }
        }
    }
}

/// Entwicklerhilfe: MEINFAX_SELECT_FIRST=1 wählt im Protokoll den ersten Eintrag (für Aufnahmen der Detailansicht).
enum DevFlags {
    static var selectFirst: Bool { ProcessInfo.processInfo.environment["MEINFAX_SELECT_FIRST"] == "1" }
}
