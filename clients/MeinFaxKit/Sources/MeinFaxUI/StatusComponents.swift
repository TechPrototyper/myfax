import Foundation
import MeinFaxKit
import SwiftUI

/// Relative Zeitangabe auf Deutsch („vor 5 Min.“). Unter zehn Sekunden: „gerade eben“ (auch bei
/// minimal in der Zukunft liegenden Zeiten durch Uhrenabweichung zwischen Server und Gerät).
public func relativeGerman(_ date: Date, now: Date = Date()) -> String {
    if abs(now.timeIntervalSince(date)) < 10 { return "gerade eben" }
    let f = RelativeDateTimeFormatter()
    f.locale = Locale(identifier: "de_DE")
    f.unitsStyle = .short
    f.dateTimeStyle = .numeric
    return f.localizedString(for: date, relativeTo: now)
}

public struct SectionTitle: View {
    let text: String
    public init(_ text: String) { self.text = text }
    public var body: some View { Text(text).font(.caption.weight(.semibold)).foregroundStyle(.secondary).textCase(.uppercase) }
}


public struct JobRow: View {
    let job: Job
    let now: Date
    public init(job: Job, now: Date) { self.job = job; self.now = now }

    public var body: some View {
        HStack(spacing: 8) {
            Image(systemName: symbol).foregroundStyle(color).frame(width: 18)
            VStack(alignment: .leading, spacing: 0) {
                Text(job.title.isEmpty ? "an \(job.to)" : job.title).lineLimit(1)
                Text("an \(job.to) · \(stateText)").font(.caption).foregroundStyle(.secondary)
            }
            Spacer()
            Text(relativeGerman(job.createdDate, now: now)).font(.caption).foregroundStyle(.tertiary)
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
public struct SendCard: View {
    let sending: ActivityState.Sending
    public init(sending: ActivityState.Sending) { self.sending = sending }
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

    public var body: some View {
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

public struct StepDot: View {
    public enum S: Sendable { case done, active, todo }
    let title: String
    let state: S
    public init(title: String, state: S) { self.title = title; self.state = state }
    public var body: some View {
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

public struct ResultCard: View {
    let state: JobState
    public init(state: JobState) { self.state = state }
    public var body: some View {
        let ok = state == .ok
        Label(ok ? "Fax gesendet" : "Fax fehlgeschlagen", systemImage: ok ? "checkmark.circle.fill" : "xmark.octagon.fill")
            .font(.callout.weight(.semibold)).foregroundStyle(ok ? .green : .red)
            .padding(12).frame(maxWidth: .infinity, alignment: .leading)
            .background((ok ? Color.green : Color.red).opacity(0.10), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
    }
}

public struct ReceiveCard: View {
    let from: String?
    public init(from: String?) { self.from = from }
    public var body: some View {
        Label("Fax empfangen" + (from.map { " von \($0)" } ?? ""), systemImage: "arrow.down.circle.fill")
            .font(.callout.weight(.semibold)).foregroundStyle(.blue)
            .padding(12).frame(maxWidth: .infinity, alignment: .leading)
            .background(.blue.opacity(0.10), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
    }
}

/// Reiner SwiftUI-Balken (rendert überall gleich, auch in Vorschau-Bildern).
public struct ProgressBar: View {
    let fraction: Double
    public init(fraction: Double) { self.fraction = fraction }
    public var body: some View {
        GeometryReader { g in
            ZStack(alignment: .leading) {
                Capsule().fill(.secondary.opacity(0.2))
                Capsule().fill(.orange).frame(width: max(6, g.size.width * min(max(fraction, 0), 1)))
            }
        }.frame(height: 6)
    }
}

/// Kleiner drehender Bogen für den laufenden Schritt.
public struct Spinner: View {
    public init() {}
    public var body: some View {
        TimelineView(.animation) { ctx in
            let angle = (ctx.date.timeIntervalSinceReferenceDate.truncatingRemainder(dividingBy: 1)) * 360
            Circle().trim(from: 0, to: 0.72)
                .stroke(.orange, style: StrokeStyle(lineWidth: 2.2, lineCap: .round))
                .frame(width: 14, height: 14)
                .rotationEffect(.degrees(angle))
        }
    }
}
