import MeinFaxUI
import SwiftUI

struct SettingsView: View {
    @Bindable var status: StatusModel
    @State private var pdfServiceOn = PDFServiceInstaller.isInstalled()
    @State private var pdfServiceError: String?

    var body: some View {
        TabView {
            Tab("Server", systemImage: "network") {
                Form { ServerConnectionForm(model: status) }.formStyle(.grouped)
            }
            Tab("Drucken", systemImage: "printer") {
                Form {
                    Section("Druckdialog") {
                        Toggle(isOn: Binding(get: { pdfServiceOn }, set: { set($0) })) {
                            Text("„An Mein Fax senden“ im PDF-Menü anbieten")
                            Text("Im Druckdialog erscheint unter „PDF“ der Eintrag „An Mein Fax senden“. Die PDF-Datei wird in die Sendemaske gelegt, gesendet wird erst nach Ihrem Klick auf „Senden“.")
                        }
                        if let pdfServiceError { ErrorLabel(pdfServiceError) }
                    }
                }.formStyle(.grouped)
            }
        }
        .scenePadding(.bottom)
        .frame(width: 520)
        .fixedSize(horizontal: false, vertical: true)
        .environment(\.locale, Locale(identifier: "de_DE"))
    }

    private func set(_ on: Bool) {
        do {
            if on { try PDFServiceInstaller.install() } else { try PDFServiceInstaller.uninstall() }
            pdfServiceError = nil
        } catch { pdfServiceError = error.localizedDescription }
        pdfServiceOn = PDFServiceInstaller.isInstalled()
    }
}

/// Der PDF-Dienst des Druckdialogs ist ein Alias auf die App in ~/Library/PDF Services
/// (derselbe Mechanismus wie bei „Save PDF to DEVONthink“). Kein Systemeingriff, kein sudo.
enum PDFServiceInstaller {
    static let linkName = "An Mein Fax senden"

    static func directory(home: URL = FileManager.default.homeDirectoryForCurrentUser) -> URL {
        home.appending(path: "Library/PDF Services", directoryHint: .isDirectory)
    }

    static func isInstalled(home: URL = FileManager.default.homeDirectoryForCurrentUser,
                            appURL: URL = Bundle.main.bundleURL) -> Bool {
        let link = directory(home: home).appending(path: linkName)
        guard let dest = try? FileManager.default.destinationOfSymbolicLink(atPath: link.path) else { return false }
        return URL(fileURLWithPath: dest).standardizedFileURL == appURL.standardizedFileURL
    }

    static func install(home: URL = FileManager.default.homeDirectoryForCurrentUser,
                        appURL: URL = Bundle.main.bundleURL) throws {
        let dir = directory(home: home)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let link = dir.appending(path: linkName)
        if (try? link.checkResourceIsReachable()) != nil || (try? FileManager.default.destinationOfSymbolicLink(atPath: link.path)) != nil {
            try FileManager.default.removeItem(at: link)
        }
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: appURL)
    }

    static func uninstall(home: URL = FileManager.default.homeDirectoryForCurrentUser) throws {
        let link = directory(home: home).appending(path: linkName)
        guard (try? FileManager.default.destinationOfSymbolicLink(atPath: link.path)) != nil else { return }
        try FileManager.default.removeItem(at: link)
    }
}
