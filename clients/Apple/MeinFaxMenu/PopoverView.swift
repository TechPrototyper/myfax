import AppKit
import MeinFaxKit
import MeinFaxUI
import SwiftUI

/// Inhalt des Menüleisten-Fensters, aufgebaut wie die Systemmenüs (WLAN, Batterie): Kopfzeile,
/// Abschnitte mit kleinen Überschriften, unten Befehle als Menüzeilen.
struct PopoverView: View {
    @Bindable var model: StatusModel
    var openControlCenter: () -> Void = {}
    var openSettings: () -> Void = {}
    var quit: () -> Void = {}

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            VStack(alignment: .leading, spacing: 12) {
                header
                if let sending = model.activity.sending { SendCard(sending: sending) }
                else if let result = model.activity.resultLamp(now: model.now) { ResultCard(state: result) }
                if model.receivingLamp { ReceiveCard(from: model.activity.lastReceivedFrom) }
                if let detail = model.detail { WarningLabel(detail).font(.callout) }
                if !model.lines.isEmpty { linesSection }
                if !model.recent.isEmpty { recentSection }
            }
            .padding(.horizontal, 14).padding(.top, 12).padding(.bottom, 10)
            Divider().padding(.horizontal, 14)
            VStack(spacing: 0) {
                MenuRow("Mein Fax öffnen", action: openControlCenter)
                    .disabled(!Self.controlCenterInstalled)
                    .help(Self.controlCenterInstalled ? "" : "Die App „Mein Fax“ ist nicht installiert.")
                MenuRow("Einstellungen …", shortcut: "⌘,", action: openSettings).keyboardShortcut(",")
                MenuRow("Mein Fax Status beenden", shortcut: "⌘Q", action: quit).keyboardShortcut("q")
            }
            .padding(5)
        }
        .frame(width: 320)
        .environment(\.locale, Locale(identifier: "de_DE"))
    }

    private var header: some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            ConnectivityDot(model.light)
            VStack(alignment: .leading, spacing: 1) {
                Text("Mein Fax").font(.headline)
                Text("\(model.title) · \(model.serverLabel)").font(.subheadline).foregroundStyle(.secondary)
            }
            Spacer()
            if model.unread > 0 {
                Label("\(model.unread)", systemImage: "tray.full.fill")
                    .font(.subheadline.weight(.medium)).foregroundStyle(.tint)
                    .help("\(model.unread) ungelesene Faxe")
                    .accessibilityLabel("\(model.unread) ungelesene Faxe")
            }
        }
        .accessibilityElement(children: .combine)
    }

    private var linesSection: some View {
        VStack(alignment: .leading, spacing: 6) {
            SectionTitle("Leitungen")
            ForEach(model.lines) { line in
                HStack {
                    Label {
                        Text(line.name)
                    } icon: {
                        if line.state == "unreachable" {
                            Image(systemName: "exclamationmark.triangle.fill").symbolRenderingMode(.multicolor)
                        } else {
                            Image(systemName: line.state == "busy" ? "phone.connection.fill" : "phone.fill").foregroundStyle(.secondary)
                        }
                    }
                    Spacer()
                    Text(Self.lineState(line)).foregroundStyle(.secondary)
                }
                .accessibilityElement(children: .combine)
            }
        }
    }

    static func lineState(_ l: Line) -> String {
        switch l.state {
        case "idle": l.queued > 0 ? "bereit · \(l.queued) wartend" : "bereit"
        case "busy": "belegt"
        default: "nicht erreichbar"
        }
    }

    private var recentSection: some View {
        VStack(alignment: .leading, spacing: 6) {
            SectionTitle("Zuletzt gesendet")
            ForEach(model.recent.prefix(5)) { job in JobRow(job: job, now: model.now) }
        }
    }

    static var controlCenterInstalled: Bool {
        NSWorkspace.shared.urlForApplication(withBundleIdentifier: "dev.meinfax.local.app") != nil
    }
}

/// Befehl im Stil einer Menüzeile: volle Breite, Hervorhebung unter dem Zeiger, Kurzbefehl rechts.
struct MenuRow: View {
    let title: String
    var shortcut: String?
    let action: () -> Void
    @State private var hovering = false
    @Environment(\.isEnabled) private var isEnabled

    init(_ title: String, shortcut: String? = nil, action: @escaping () -> Void) {
        self.title = title; self.shortcut = shortcut; self.action = action
    }

    var body: some View {
        Button(action: action) {
            HStack {
                Text(title)
                Spacer()
                if let shortcut { Text(shortcut).foregroundStyle(hovering && isEnabled ? AnyShapeStyle(Color(nsColor: .selectedMenuItemTextColor).opacity(0.8)) : AnyShapeStyle(.tertiary)) }
            }
            .padding(.horizontal, 9).padding(.vertical, 4)
            .frame(maxWidth: .infinity, minHeight: 24, alignment: .leading)
            .foregroundStyle(hovering && isEnabled ? AnyShapeStyle(Color(nsColor: .selectedMenuItemTextColor)) : AnyShapeStyle(.primary))
            .background(hovering && isEnabled ? AnyShapeStyle(Color(nsColor: .selectedContentBackgroundColor)) : AnyShapeStyle(.clear), in: RoundedRectangle(cornerRadius: 5, style: .continuous))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .opacity(isEnabled ? 1 : 0.4)
        .onHover { hovering = $0 }
    }
}
