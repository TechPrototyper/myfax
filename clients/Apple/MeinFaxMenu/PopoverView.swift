import AppKit
import MeinFaxKit
import MeinFaxUI
import SwiftUI

struct PopoverView: View {
    @Bindable var model: StatusModel
    var openControlCenter: () -> Void = {}
    var openSettings: () -> Void = {}
    var quit: () -> Void = {}

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            header
            if let sending = model.activity.sending { SendCard(sending: sending) }
            else if let result = model.activity.resultLamp(now: model.now) { ResultCard(state: result) }
            if model.receivingLamp { ReceiveCard(from: model.activity.lastReceivedFrom) }
            if let detail = model.detail { Text(detail).font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true) }
            if !model.lines.isEmpty { linesSection }
            if !model.recent.isEmpty { recentSection }
            Divider()
            footer
        }
        .padding(16)
        .frame(width: 360)
        .environment(\.locale, Locale(identifier: "de_DE"))
    }

    private var header: some View {
        HStack(spacing: 10) {
            Circle().fill(Color(nsColor: StatusIcon.color(for: model.light))).frame(width: 12, height: 12)
                .overlay(Circle().strokeBorder(.black.opacity(0.2), lineWidth: 0.5))
            VStack(alignment: .leading, spacing: 1) {
                Text("Mein Fax").font(.headline)
                Text("\(model.title) · \(model.serverLabel)").font(.subheadline).foregroundStyle(.secondary)
            }
            Spacer()
            if model.unread > 0 {
                Label("\(model.unread)", systemImage: "tray.full.fill").font(.callout.weight(.medium))
                    .padding(.horizontal, 8).padding(.vertical, 3)
                    .background(.blue.opacity(0.15), in: Capsule()).foregroundStyle(.blue)
                    .help("\(model.unread) ungelesene Faxe")
            }
        }
    }

    private var linesSection: some View {
        VStack(alignment: .leading, spacing: 6) {
            SectionTitle("Leitungen")
            ForEach(model.lines) { line in
                HStack {
                    Image(systemName: line.state == "unreachable" ? "exclamationmark.triangle.fill" : "phone.fill")
                        .foregroundStyle(line.state == "unreachable" ? .red : line.state == "busy" ? .orange : .green)
                        .frame(width: 18)
                    Text(line.name)
                    Spacer()
                    Text(Self.lineState(line)).foregroundStyle(.secondary)
                }.font(.callout)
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

    private var footer: some View {
        HStack {
            Button("Mein Fax öffnen", action: openControlCenter).buttonStyle(.borderedProminent)
                .disabled(!Self.controlCenterInstalled)
                .help(Self.controlCenterInstalled ? "" : "Die App „Mein Fax“ ist noch nicht installiert.")
            Spacer()
            Button("Einstellungen…", action: openSettings)
            Button("Beenden", action: quit)
        }
        .controlSize(.regular)
    }

    static var controlCenterInstalled: Bool {
        NSWorkspace.shared.urlForApplication(withBundleIdentifier: "dev.meinfax.local.app") != nil
    }
}

