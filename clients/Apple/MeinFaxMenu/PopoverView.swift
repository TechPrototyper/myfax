import AppKit
import MeinFaxKit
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

struct SectionTitle: View {
    let text: String
    init(_ text: String) { self.text = text }
    var body: some View { Text(text).font(.caption.weight(.semibold)).foregroundStyle(.secondary).textCase(.uppercase) }
}

struct JobRow: View {
    let job: Job
    let now: Date

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: symbol).foregroundStyle(color).frame(width: 18)
            VStack(alignment: .leading, spacing: 0) {
                Text(job.title.isEmpty ? "an \(job.to)" : job.title).lineLimit(1)
                Text("an \(job.to) · \(stateText)").font(.caption).foregroundStyle(.secondary)
            }
            Spacer()
            Text(job.createdDate, format: .relative(presentation: .numeric, unitsStyle: .abbreviated))
                .font(.caption).foregroundStyle(.tertiary)
        }.font(.callout)
    }

    private var symbol: String {
        switch job.state {
        case .ok: "checkmark.circle.fill"
        case .failed: "xmark.octagon.fill"
        case .running: "paperplane.fill"
        case .queued: "clock.fill"
        case .held: "pause.circle.fill"
        case .cancelled, .expired: "slash.circle.fill"
        default: "questionmark.circle.fill"
        }
    }
    private var color: Color {
        switch job.state {
        case .ok: .green
        case .failed: .red
        case .running, .queued: .blue
        case .unknown: .orange
        default: .secondary
        }
    }
    private var stateText: String {
        switch job.state {
        case .ok: "gesendet"
        case .failed: job.failureKind == .afterConnect ? "abgebrochen, Teilfax möglich" : "fehlgeschlagen"
        case .running: "wird gesendet"
        case .queued: "wartet"
        case .held: "zurückgehalten"
        case .cancelled: "abgebrochen"
        case .expired: "verfallen"
        case .unknown: "Ausgang unklar"
        case .unrecognized: "–"
        }
    }
}

/// Sendeablauf in Schritten: Verbindung → Abstimmung → Senden → Fertig.
struct SendCard: View {
    let sending: ActivityState.Sending
    private let steps: [(String, Phase)] = [("Verbindung", .connecting), ("Abstimmung", .negotiating),
                                            ("Senden", .transmitting), ("Fertig", .finished)]

    private var currentIndex: Int {
        switch sending.phase {
        case .waitingLine, .connecting: 0
        case .negotiating: 1
        case .transmitting: 2
        case .finished: 3
        case .unrecognized: 0
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Image(systemName: "paperplane.fill").foregroundStyle(.orange)
                Text("Sende an \(sending.to ?? "…")").font(.callout.weight(.semibold))
                Spacer()
                if sending.attempt > 1 { Text("Versuch \(sending.attempt)").font(.caption).foregroundStyle(.secondary) }
            }
            HStack(spacing: 6) {
                ForEach(Array(steps.enumerated()), id: \.offset) { i, step in
                    StepDot(title: step.0, state: i < currentIndex ? .done : i == currentIndex ? .active : .todo)
                    if i < steps.count - 1 { Rectangle().fill(i < currentIndex ? Color.green : Color.secondary.opacity(0.3)).frame(height: 2) }
                }
            }
            if sending.phase == .transmitting {
                VStack(alignment: .leading, spacing: 4) {
                    Text("\(sending.phase.germanLabel) · \(sending.progress) %").font(.caption)
                    ProgressBar(fraction: Double(sending.progress) / 100)
                }
            } else {
                Text(sending.phase.germanLabel + " …").font(.caption).foregroundStyle(.secondary)
            }
        }
        .padding(12)
        .background(.orange.opacity(0.10), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
    }
}

struct StepDot: View {
    enum S { case done, active, todo }
    let title: String
    let state: S
    var body: some View {
        VStack(spacing: 3) {
            ZStack {
                switch state {
                case .done: Image(systemName: "checkmark.circle.fill").foregroundStyle(.green)
                case .active: Spinner()
                case .todo: Image(systemName: "circle").foregroundStyle(.secondary.opacity(0.5))
                }
            }.frame(width: 18, height: 18)
            Text(title).font(.system(size: 9)).foregroundStyle(state == .todo ? .tertiary : .secondary)
        }.fixedSize()
    }
}

struct ResultCard: View {
    let state: JobState
    var body: some View {
        let ok = state == .ok
        Label(ok ? "Fax gesendet" : "Fax fehlgeschlagen", systemImage: ok ? "checkmark.circle.fill" : "xmark.octagon.fill")
            .font(.callout.weight(.semibold)).foregroundStyle(ok ? .green : .red)
            .padding(12).frame(maxWidth: .infinity, alignment: .leading)
            .background((ok ? Color.green : Color.red).opacity(0.10), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
    }
}

struct ReceiveCard: View {
    let from: String?
    var body: some View {
        Label("Fax empfangen" + (from.map { " von \($0)" } ?? ""), systemImage: "arrow.down.circle.fill")
            .font(.callout.weight(.semibold)).foregroundStyle(.blue)
            .padding(12).frame(maxWidth: .infinity, alignment: .leading)
            .background(.blue.opacity(0.10), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
    }
}

/// Reiner SwiftUI-Balken (rendert überall gleich, auch in Vorschau-Bildern).
struct ProgressBar: View {
    let fraction: Double
    var body: some View {
        GeometryReader { g in
            ZStack(alignment: .leading) {
                Capsule().fill(.secondary.opacity(0.2))
                Capsule().fill(.orange).frame(width: max(6, g.size.width * min(max(fraction, 0), 1)))
            }
        }.frame(height: 6)
    }
}

/// Kleiner drehender Bogen für den laufenden Schritt.
struct Spinner: View {
    var body: some View {
        TimelineView(.animation) { ctx in
            let angle = (ctx.date.timeIntervalSinceReferenceDate.truncatingRemainder(dividingBy: 1)) * 360
            Circle().trim(from: 0, to: 0.72)
                .stroke(.orange, style: StrokeStyle(lineWidth: 2.2, lineCap: .round))
                .frame(width: 14, height: 14)
                .rotationEffect(.degrees(angle))
        }
    }
}
