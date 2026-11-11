import MeinFaxKit
import MeinFaxUI
import SwiftUI

struct MainWindow: View {
    @Bindable var status: StatusModel
    @Bindable var send: SendViewModel
    @Bindable var nav: Navigation

    var body: some View {
        NavigationSplitView {
            List(AppSection.allCases, selection: Binding(get: { nav.section }, set: { nav.section = $0 ?? .send })) { s in
                Label(s.title, systemImage: s.symbol)
                    .badge(s == .received ? status.unread : 0)
                    .tag(s)
            }
            .navigationSplitViewColumnWidth(min: 180, ideal: 200, max: 240)
            .safeAreaInset(edge: .bottom) { ConnectionFooter(status: status) }
        } detail: {
            switch nav.section {
            case .send: SendView(status: status, vm: send, nav: nav)
            case .sent: SentLogView(status: status, nav: nav)
            case .received: ReceivedLogView(status: status, nav: nav)
            }
        }
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                Button("Neues Fax", systemImage: "square.and.pencil") { send.reset(); nav.section = .send }
            }
        }
        .navigationTitle("Mein Fax")
        .frame(minWidth: 860, minHeight: 600)
        .environment(\.locale, Locale(identifier: "de_DE"))
    }
}

struct ConnectionFooter: View {
    @Bindable var status: StatusModel
    var body: some View {
        HStack(spacing: 8) {
            Circle().fill(color).frame(width: 9, height: 9)
            VStack(alignment: .leading, spacing: 0) {
                Text(status.title).font(.callout)
                Text(status.serverLabel).font(.caption).foregroundStyle(.secondary)
            }
            Spacer()
        }
        .padding(.horizontal, 14).padding(.vertical, 10)
        .help(status.detail ?? "")
    }

    private var color: Color {
        switch status.light { case .green: .green; case .yellow: .yellow; case .red: .red }
    }
}
