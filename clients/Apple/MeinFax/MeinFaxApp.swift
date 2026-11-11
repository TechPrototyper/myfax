import AppKit
import MeinFaxKit
import MeinFaxUI
import SwiftUI

enum AppSection: String, CaseIterable, Identifiable {
    case send, sent, received
    var id: String { rawValue }
    var title: String { switch self { case .send: "Senden"; case .sent: "Gesendet"; case .received: "Empfangen" } }
    var symbol: String { switch self { case .send: "paperplane"; case .sent: "tray.and.arrow.up"; case .received: "tray.and.arrow.down" } }
}

@MainActor @Observable
final class Navigation {
    var section: AppSection = .send
    var selectedJob: String?
    var selectedReceived: String?
}

/// Nimmt Dateien an, die per Dock-Symbol, „Öffnen mit“ oder den PDF-Dienst des Druckdialogs kommen.
final class AppDelegate: NSObject, NSApplicationDelegate {
    @MainActor static var onOpen: (([URL]) -> Void)?
    @MainActor private static var pending: [URL] = []

    @MainActor static func deliver(_ urls: [URL]) {
        if let onOpen { onOpen(urls) } else { pending += urls }
    }
    @MainActor static func flush() { if !pending.isEmpty { let p = pending; pending = []; onOpen?(p) } }

    func application(_ application: NSApplication, open urls: [URL]) {
        Task { @MainActor in Self.deliver(urls.filter { $0.isFileURL }) }
    }
}

@main
struct MeinFaxApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var delegate
    @State private var status: StatusModel
    @State private var send: SendViewModel
    @State private var nav = Navigation()

    init() {
        let s = StatusModel()
        _status = State(initialValue: s)
        _send = State(initialValue: SendViewModel(status: s))
    }

    var body: some Scene {
        Window("Mein Fax", id: "main") {
            MainWindow(status: status, send: send, nav: nav)
                .onOpenURL { url in
                    // Mit onOpenURL liefert SwiftUI auch geöffnete Dateien (Dock, „Öffnen mit“, PDF-Dienst) hierher.
                    if url.isFileURL {
                        nav.section = .send
                        Task { await send.addFiles([url]) }
                    } else if send.apply(url: url) {
                        nav.section = .send
                    }
                }
                .task {
                    status.start()
                    AppDelegate.onOpen = { urls in
                        nav.section = .send
                        Task { await send.addFiles(urls) }
                    }
                    AppDelegate.flush()
                    await DevSnapshot.run(status: status, nav: nav)
                }
        }
        .defaultSize(width: 1040, height: 760)
        .commands {
            CommandGroup(replacing: .newItem) {
                Button("Neues Fax") { send.reset(); nav.section = .send }.keyboardShortcut("n")
            }
            CommandMenu("Fax") {
                Button("Senden") { Task { await send.send() } }.keyboardShortcut(.return, modifiers: .command)
                    .disabled(!send.canSend)
                Divider()
                ForEach(AppSection.allCases) { s in
                    Button(s.title) { nav.section = s }.keyboardShortcut(KeyEquivalent(Character(String(AppSection.allCases.firstIndex(of: s)! + 1))), modifiers: .command)
                }
            }
        }
        Settings { SettingsView(status: status) }
    }
}
