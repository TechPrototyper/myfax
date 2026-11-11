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
        _status = State(initialValue: s)
        _send = State(initialValue: SendViewModel(status: s))
        switch ProcessInfo.processInfo.environment["MEINFAX_START_TAB"] {   // Entwicklerhilfe für Aufnahmen
        case "sent": _tab = State(initialValue: .sent)
        case "received": _tab = State(initialValue: .received)
        case "settings": _tab = State(initialValue: .settings)
        default: break
        }
    }

    var body: some Scene {
        WindowGroup {
            TabView(selection: $tab) {
                Tab("Senden", systemImage: "paperplane", value: AppTab.send) { SendScreen(status: status, send: send) }
                Tab("Gesendet", systemImage: "tray.and.arrow.up", value: AppTab.sent) { SentScreen(status: status) }
                Tab("Empfangen", systemImage: "tray.and.arrow.down", value: AppTab.received) { ReceivedScreen(status: status) }
                    .badge(status.unread)
                Tab("Einstellungen", systemImage: "gearshape", value: AppTab.settings) { SettingsScreen(status: status) }
            }
            .onOpenURL { url in
                // Dateien („Öffnen in“, Teilen) und meinfax://new?to=… füllen nur die Maske vor. Gesendet wird nie von selbst.
                if url.isFileURL { tab = .send; Task { await send.addFiles([url]) } }
                else if send.apply(url: url) { tab = .send }
            }
            .task { status.start() }
        }
    }
}
