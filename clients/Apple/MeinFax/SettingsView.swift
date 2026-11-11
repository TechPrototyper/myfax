import MeinFaxUI
import SwiftUI

struct SettingsView: View {
    @Bindable var status: StatusModel
    @State private var pdfServiceOn = PDFServiceInstaller.isInstalled()
    @State private var pdfServiceError: String?

    var body: some View {
        Form {
            ServerConnectionForm(model: status)
            Section("Druckdialog") {
                Toggle("„An Mein Fax senden“ im PDF-Menü des Druckdialogs anbieten", isOn: Binding(
                    get: { pdfServiceOn }, set: { set($0) }))
                Text("Im Druckdialog unter „PDF“ erscheint dann „An Mein Fax senden“. Die PDF öffnet sich hier in der Sendemaske.")
                    .font(.caption).foregroundStyle(.secondary)
                if let pdfServiceError { Text(pdfServiceError).font(.caption).foregroundStyle(.red) }
            }
        }
        .formStyle(.grouped)
        .frame(width: 520)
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
