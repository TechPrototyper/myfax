import MeinFaxKit
import MeinFaxUI
import SwiftUI

struct MainWindow: View {
    @Bindable var status: StatusModel
    @Bindable var send: SendViewModel
    @Bindable var nav: Navigation
    @Environment(\.openSettings) private var openSettings
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        NavigationSplitView {
            List(AppSection.allCases, selection: Binding(get: { nav.section }, set: { nav.section = $0 ?? .send })) { s in
                Label(s.title, systemImage: s.symbol)
                    .badge(s == .received ? status.unread : 0)
                    .tag(s)
            }
            .navigationSplitViewColumnWidth(min: 180, ideal: 210, max: 280)
            .safeAreaInset(edge: .bottom, spacing: 0) { ConnectionFooter(status: status) }
        } detail: {
            switch nav.section {
            case .send: SendView(status: status, vm: send, nav: nav)
            case .sent: SentLogView(status: status, nav: nav)
            case .received: ReceivedLogView(status: status, nav: nav)
            }
        }
        .navigationTitle(nav.section.title)
        .frame(minWidth: 860, minHeight: 560)
        .environment(\.locale, Locale(identifier: "de_DE"))
        .task { await DevSnapshot.run(status: status, send: send, nav: nav, openSettings: { openSettings() }, openHelp: { openWindow(id: "help") }) }
    }
}

/// Verbindungszustand am Fuß der Seitenleiste.
struct ConnectionFooter: View {
    @Bindable var status: StatusModel

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            ConnectivityDot(status.light)
            VStack(alignment: .leading, spacing: 1) {
                Text(status.title).font(.callout)
                Text(status.detail ?? status.serverLabel).font(.caption).foregroundStyle(.secondary).lineLimit(3)
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 16).padding(.vertical, 10)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Verbindung")
        .accessibilityValue("\(status.title), \(status.detail ?? "Server \(status.serverLabel)")")
    }
}
