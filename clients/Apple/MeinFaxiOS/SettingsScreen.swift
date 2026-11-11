import MeinFaxKit
import MeinFaxUI
import SwiftUI

struct SettingsScreen: View {
    @Bindable var status: StatusModel
    var body: some View {
        NavigationStack {
            Form {
                ServerConnectionForm(model: status)
                Section("Zustand") {
                    LabeledContent("Verbindung", value: status.title)
                    if let d = status.detail { Text(d).font(.callout).foregroundStyle(.secondary) }
                    LabeledContent("Server", value: status.serverLabel)
                }
                Section {
                    Text("Aktenzeichen, Betreff und z. Hd. werden nie gemerkt. Gesendet wird nur nach ausdrücklicher Bestätigung.").font(.footnote).foregroundStyle(.secondary)
                }
            }
            .navigationTitle("Einstellungen")
        }
    }
}
