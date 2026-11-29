import MeinFaxKit
import MeinFaxUI
import SwiftUI

struct SettingsScreen: View {
    @Bindable var status: StatusModel
    var body: some View {
        NavigationStack {
            Form {
                Section("Verbindung") {
                    LabeledContent("Zustand") {
                        HStack(spacing: 6) { ConnectivityDot(status.light); Text(status.title) }
                    }
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel("Zustand")
                    .accessibilityValue(status.title)
                    LabeledContent("Server", value: status.serverLabel)
                    if let d = status.detail { WarningLabel(d) }
                }
                ServerConnectionForm(model: status)
                Section {
                } footer: {
                    Text("Gesendet wird nur nach Ihrer ausdrücklichen Bestätigung. Aktenzeichen, Betreff und z. Hd. werden nie gemerkt.")
                }
            }
            .navigationTitle("Einstellungen")
        }
    }
}
