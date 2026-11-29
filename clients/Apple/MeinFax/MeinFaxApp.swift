import AppKit
import MeinFaxKit
import MeinFaxUI
import SwiftUI

enum AppSection: String, CaseIterable, Identifiable {
    case send, sent, received
    var id: String { rawValue }
    var title: String { switch self { case .send: "Senden"; case .sent: "Gesendet"; case .received: "Empfangen" } }
    var symbol: String { switch self { case .send: "square.and.pencil"; case .sent: "paperplane"; case .received: "tray" } }
    var shortcut: KeyEquivalent { switch self { case .send: "1"; case .sent: "2"; case .received: "3" } }
}

@MainActor @Observable
final class Navigation {
    var section: AppSection = .send
    var selectedJob: String?
    var selectedReceived: String?
    /// Öffnet den Dateidialog der Sendemaske (Ablage > Dateien hinzufügen …, ⌘O).
    var importingFiles = false
    var showAdvancedOptions = false
    var showJobInspector = true
}

/// Nimmt Dateien an, die per Dock-Symbol, „Öffnen mit“ oder den PDF-Dienst des Druckdialogs kommen.
final class AppDelegate: NSObject, NSApplicationDelegate {
    @MainActor static var onOpen: (([URL]) -> Void)?
    @MainActor private static var pending: [URL] = []

    @MainActor static func deliver(_ urls: [URL]) {
        if let onOpen { onOpen(urls) } else { pending += urls }
    }
    @MainActor static func flush() { if !pending.isEmpty { let p = pending; pending = []; onOpen?(p) } }

    func applicationWillFinishLaunching(_ notification: Notification) {
        Task { @MainActor in DevSnapshot.applyAppearance() }
    }

    func application(_ application: NSApplication, open urls: [URL]) {
        Task { @MainActor in Self.deliver(urls.filter { $0.isFileURL }) }
    }

    /// Ein-Fenster-App: Schließen des Fensters beendet die App nicht (wie Mail), das Dock-Symbol holt es zurück.
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }
}

@main
struct MeinFaxApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var delegate
    @Environment(\.openWindow) private var openWindow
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
                }
        }
        .defaultSize(width: 1100, height: 720)
        .windowResizability(.contentMinSize)
        .commands {
            // Ablage
            CommandGroup(replacing: .newItem) {
                Button("Neues Fax") { send.reset(); nav.section = .send }.keyboardShortcut("n")
                Button("Dateien hinzufügen …") { nav.section = .send; nav.importingFiles = true }.keyboardShortcut("o")
            }
            // Darstellung
            SidebarCommands()
            CommandGroup(before: .sidebar) {
                ForEach(AppSection.allCases) { s in
                    Button(s.title) { nav.section = s }.keyboardShortcut(s.shortcut, modifiers: .command)
                }
                Divider()
                Button(nav.showJobInspector ? "Informationen ausblenden" : "Informationen einblenden") { nav.showJobInspector.toggle() }
                    .keyboardShortcut("i", modifiers: [.control, .command])
                    .disabled(nav.section != .sent)
            }
            CommandMenu("Fax") {
                Button(send.sendTitle) { Task { await send.send() } }
                    .keyboardShortcut(.return, modifiers: .command)
                    .disabled(!send.canSend || nav.section != .send)
            }
            // Hilfe
            CommandGroup(replacing: .help) {
                Button("Mein Fax-Hilfe") { openWindow(id: "help") }.keyboardShortcut("?")
            }
        }

        Window("Mein Fax-Hilfe", id: "help") { HelpView() }
            .windowResizability(.contentSize)
            .defaultPosition(.center)

        Settings { SettingsView(status: status) }
    }
}

extension SendViewModel {
    /// Beschriftung der Sendetaste und des Menübefehls.
    var sendTitle: String {
        let n = currentDraft.recipients.count
        return n > 1 ? "\(n) Faxe senden" : (currentDraft.schedule.sendAt != nil ? "Einplanen" : "Senden")
    }
}

/// Kurze Hilfe im Fenster (Menü „Hilfe“). Ohne Hilfebuch zeigt macOS sonst nur „Hilfe nicht verfügbar“.
struct HelpView: View {
    var body: some View {
        Form {
            Section("Senden") {
                Text("Ziehen Sie Dateien in das Fenster oder wählen Sie „Ablage > Dateien hinzufügen …“. Tragen Sie die Faxnummer ein und klicken Sie auf „Senden“.")
                Text("Gesendet wird nur, wenn Sie es ausdrücklich auslösen. Links der Form „meinfax://…“ und geöffnete Dateien füllen die Maske nur vor.")
                Text("Betreff, Aktenzeichen, z. Hd. und das Webhook-Secret gelten nur für ein Fax und werden nie gemerkt.")
            }
            Section("Tastaturkurzbefehle") {
                LabeledContent("Neues Fax", value: "⌘N")
                LabeledContent("Dateien hinzufügen", value: "⌘O")
                LabeledContent("Senden", value: "⌘↩")
                LabeledContent("Senden, Gesendet, Empfangen", value: "⌘1, ⌘2, ⌘3")
                LabeledContent("Einstellungen", value: "⌘,")
            }
            Section("Protokolle") {
                Text("„Gesendet“ zeigt jeden Auftrag mit Verlauf und Beleg. Der Sendebericht ist ein Zugangsindiz, kein Zugangsbeweis.")
                Text("„Empfangen“ zeigt eingegangene Faxe. Ein Fax gilt als gelesen, sobald Sie es öffnen.")
            }
        }
        .formStyle(.grouped)
        .frame(width: 480)
        .fixedSize(horizontal: false, vertical: true)
        .environment(\.locale, Locale(identifier: "de_DE"))
    }
}
