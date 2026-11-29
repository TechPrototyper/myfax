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

/// Ausgeschriebene Fassung für VoiceOver („vor 5 Minuten“).
func relativeGermanSpoken(_ date: Date, now: Date) -> String {
    if abs(now.timeIntervalSince(date)) < 10 { return "gerade eben" }
    let f = RelativeDateTimeFormatter()
    f.locale = Locale(identifier: "de_DE")
    f.unitsStyle = .full
    f.dateTimeStyle = .numeric
    return f.localizedString(for: date, relativeTo: now)
}

/// „1 Seite“ / „3 Seiten“.
public func pagesGerman(_ n: Int) -> String { "\(n) \(n == 1 ? "Seite" : "Seiten")" }

/// Abschnittsüberschrift im Stil der Systemlisten (nicht in Großbuchstaben, als Überschrift für VoiceOver).
public struct SectionTitle: View {
    let text: String
    public init(_ text: String) { self.text = text }
    public var body: some View {
        Text(text).font(.subheadline.weight(.semibold)).foregroundStyle(.secondary)
            .accessibilityAddTraits(.isHeader)
    }
}

/// Warnhinweis mit dem gelben Systemdreieck; der Text bleibt in der Textfarbe lesbar.
public struct WarningLabel: View {
    let text: String
    public init(_ text: String) { self.text = text }
    public var body: some View {
        Label { Text(text).fixedSize(horizontal: false, vertical: true) } icon: {
            Image(systemName: "exclamationmark.triangle.fill").symbolRenderingMode(.multicolor)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Warnung: \(text)")
    }
}

/// Fehlermeldung mit rotem Systemsymbol.
public struct ErrorLabel: View {
    let text: String
    public init(_ text: String) { self.text = text }
    public var body: some View {
        Label { Text(text).fixedSize(horizontal: false, vertical: true) } icon: {
            Image(systemName: "exclamationmark.octagon.fill").foregroundStyle(.red)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Fehler: \(text)")
    }
}

// MARK: - Darstellung von Aufträgen (gemeinsam für Mac, Menüleiste und iOS)

public extension JobState {
    /// Gefülltes SF Symbol für den Zustand.
    var symbolName: String {
        switch self {
        case .ok: "checkmark.circle.fill"
        case .failed: "xmark.octagon.fill"
        case .running: "paperplane.circle.fill"
        case .queued: "clock.fill"
        case .held: "pause.circle.fill"
        case .cancelled, .expired: "slash.circle.fill"
        default: "questionmark.circle.fill"
        }
    }

    /// Semantische Systemfarbe; Zustände ohne Handlungsbedarf bleiben zurückhaltend.
    var tint: Color {
        switch self {
        case .ok: .green
        case .failed: .red
        case .running, .queued: .accentColor
        case .unknown: .orange
        default: .secondary
        }
    }
}

public extension Job {
    /// Überschrift eines Auftrags: Betreff oder „Fax an …“.
    var displayTitle: String { title.isEmpty ? "Fax an \(to)" : title }

    /// Zustand als eigenständige Zeile („Gesendet“, „Wartet auf den Versand“).
    var stateTitle: String {
        switch state {
        case .ok: "Gesendet"
        case .failed: failureKind == .afterConnect ? "Abgebrochen, Teilfax möglich" : "Fehlgeschlagen"
        case .running: "Wird gesendet"
        case .queued: "Wartet auf den Versand"
        case .held: "Zurückgehalten"
        case .cancelled: "Abgebrochen"
        case .expired: "Verfallen, nie gesendet"
        case .unknown: "Ausgang unklar"
        case .unrecognized: "Unbekannter Zustand"
        }
    }

    /// Kurzform für Listen („gesendet“, „wartet“).
    var stateShort: String {
        switch state {
        case .ok: "gesendet"
        case .failed: failureKind == .afterConnect ? "abgebrochen, Teilfax möglich" : "fehlgeschlagen"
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

public extension FaxEvent {
    /// Lesbarer Text für eine Zeile im Verlauf.
    var germanText: String {
        switch kind {
        case "job.submitted": return "Übergeben"
        case "job.started": return "Versuch \(data["attempt"]?.int ?? 1) gestartet"
        case "job.phase": return (phase?.germanLabel ?? "Phase") + (progress.map { " · \($0) %" } ?? "")
        case "job.retry": return "Wiederholung eingeplant"
        case "job.delayed": return "Verzögert: \(data["reason"]?.string ?? "Leitung nicht verfügbar")"
        case "job.finished": return "Beendet: \(Self.stateWord(data["state"]?.string))"
        case "job.state": return "Zustand: \(Self.stateWord(data["state"]?.string))"
        default: return kind
        }
    }

    private static func stateWord(_ raw: String?) -> String {
        switch raw.flatMap(JobState.init(rawValue:)) {
        case .ok: "gesendet"
        case .failed: "fehlgeschlagen"
        case .running: "wird gesendet"
        case .queued: "wartet"
        case .held: "zurückgehalten"
        case .cancelled: "abgebrochen"
        case .expired: "verfallen"
        case .unknown: "Ausgang unklar"
        default: raw ?? "–"
        }
    }
}

/// Zustandssymbol eines Auftrags, für VoiceOver ausgeblendet (der Text daneben trägt die Aussage).
public struct JobStateIcon: View {
    let state: JobState
    public init(_ state: JobState) { self.state = state }
    public var body: some View {
        Image(systemName: state.symbolName).foregroundStyle(state.tint).accessibilityHidden(true)
    }
}

public struct JobRow: View {
    let job: Job
    let now: Date
    public init(job: Job, now: Date) { self.job = job; self.now = now }

    public var body: some View {
        HStack(spacing: 10) {
            JobStateIcon(job.state).imageScale(.large).frame(minWidth: 22)
            VStack(alignment: .leading, spacing: 2) {
                Text(job.displayTitle).lineLimit(1)
                Text("an \(job.to) · \(job.stateShort)").font(.subheadline).foregroundStyle(.secondary).lineLimit(2)
            }
            Spacer(minLength: 8)
            Text(relativeGerman(job.createdDate, now: now)).font(.subheadline).foregroundStyle(.secondary)
                .monospacedDigit().layoutPriority(1)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(job.displayTitle)
        .accessibilityValue("an \(job.to), \(job.stateShort), \(relativeGermanSpoken(job.createdDate, now: now))")
    }
}

/// Zeile im Empfangsprotokoll; ungelesene Faxe tragen wie in Mail einen blauen Punkt.
public struct ReceivedRow: View {
    let fax: ReceivedFax
    let now: Date
    public init(fax: ReceivedFax, now: Date) { self.fax = fax; self.now = now }

    private var sender: String { fax.fromNumber.map { "Von \($0)" } ?? "Unbekannter Absender" }
    private var pages: String { fax.pages.map(pagesGerman) ?? "Seitenzahl unbekannt" }

    public var body: some View {
        HStack(spacing: 10) {
            Image(systemName: "circle.fill").font(.system(size: 9)).foregroundStyle(.tint)
                .opacity(fax.ack ? 0 : 1).accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text(sender).fontWeight(fax.ack ? .regular : .semibold).lineLimit(1)
                Text(pages).font(.subheadline).foregroundStyle(.secondary)
            }
            Spacer(minLength: 8)
            Text(relativeGerman(fax.date, now: now)).font(.subheadline).foregroundStyle(.secondary)
                .monospacedDigit().layoutPriority(1)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(sender)
        .accessibilityValue("\(fax.ack ? "" : "ungelesen, ")\(pages), \(relativeGermanSpoken(fax.date, now: now))")
    }
}

// MARK: - Live-Anzeigen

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

    private var statusText: String {
        sending.phase == .transmitting ? "\(sending.phase.germanLabel) · \(sending.progress) %" : sending.phase.germanLabel + " …"
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Label("Fax an \(sending.to ?? "…")", systemImage: "paperplane.fill").font(.headline)
                Spacer()
                if sending.attempt > 1 { Text("Versuch \(sending.attempt)").font(.subheadline).foregroundStyle(.secondary) }
            }
            HStack(spacing: 6) {
                ForEach(Array(steps.enumerated()), id: \.offset) { i, step in
                    StepDot(title: step.0, state: i < currentIndex ? .done : i == currentIndex ? .active : .todo)
                    if i < steps.count - 1 {
                        Capsule().fill(i < currentIndex ? AnyShapeStyle(.tint) : AnyShapeStyle(.quaternary)).frame(height: 2)
                    }
                }
            }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("Fortschritt")
            .accessibilityValue("Schritt \(currentIndex + 1) von \(steps.count): \(steps[currentIndex].0)")
            if sending.phase == .transmitting { ProgressBar(fraction: Double(sending.progress) / 100) }
            Text(statusText).font(.subheadline).foregroundStyle(.secondary).monospacedDigit()
        }
        .statusBox()
    }
}

extension View {
    /// Zurückhaltender Kasten für Live-Meldungen: semantische Füllfarbe des Systems (folgt Hell/Dunkel und
    /// „Kontrast erhöhen“), keine feste Farbe. Reines SwiftUI, weil GroupBox seinen Inhalt in den ohne
    /// Fenster gerenderten Vorschau-Bildern nicht zeichnet.
    func statusBox() -> some View {
        padding(10).frame(maxWidth: .infinity, alignment: .leading)
            .background(.fill.quaternary, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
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
                case .done: Image(systemName: "checkmark.circle.fill").foregroundStyle(.tint)
                case .active: Spinner()
                case .todo: Image(systemName: "circle").foregroundStyle(.tertiary)
                }
            }.frame(width: 18, height: 18)
            Text(title).font(.caption2).foregroundStyle(state == .todo ? .tertiary : .secondary)
        }.fixedSize()
    }
}

public struct ResultCard: View {
    let state: JobState
    public init(state: JobState) { self.state = state }
    public var body: some View {
        let ok = state == .ok
        Label { Text(ok ? "Fax gesendet" : "Fax fehlgeschlagen") } icon: {
            Image(systemName: ok ? "checkmark.circle.fill" : "xmark.octagon.fill").foregroundStyle(ok ? .green : .red)
        }
        .font(.headline).statusBox()
    }
}

public struct ReceiveCard: View {
    let from: String?
    public init(from: String?) { self.from = from }
    public var body: some View {
        Label { Text("Fax empfangen" + (from.map { " von \($0)" } ?? "")) } icon: {
            Image(systemName: "arrow.down.circle.fill").foregroundStyle(.tint)
        }
        .font(.headline).statusBox()
    }
}

/// Fortschrittsbalken in der Akzentfarbe. Reines SwiftUI, damit er auch in den ohne Fenster
/// gerenderten Vorschau-Bildern erscheint (die AppKit-Fortschrittsanzeige tut das nicht).
public struct ProgressBar: View {
    let fraction: Double
    public init(fraction: Double) { self.fraction = fraction }
    private var clamped: Double { min(max(fraction, 0), 1) }
    public var body: some View {
        GeometryReader { g in
            ZStack(alignment: .leading) {
                Capsule().fill(.quaternary)
                Capsule().fill(.tint).frame(width: max(6, g.size.width * clamped))
            }
        }
        .frame(height: 6)
        .accessibilityElement()
        .accessibilityLabel("Übertragung")
        .accessibilityValue("\(Int((clamped * 100).rounded())) Prozent")
    }
}

/// Kleiner drehender Bogen für den laufenden Schritt. Steht still, wenn „Bewegung reduzieren“ aktiv ist.
public struct Spinner: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    public init() {}
    public var body: some View {
        if reduceMotion {
            Image(systemName: "circle.dotted").foregroundStyle(.tint)
        } else {
            TimelineView(.animation) { ctx in
                let angle = (ctx.date.timeIntervalSinceReferenceDate.truncatingRemainder(dividingBy: 1)) * 360
                Circle().trim(from: 0, to: 0.72)
                    .stroke(.tint, style: StrokeStyle(lineWidth: 2.2, lineCap: .round))
                    .frame(width: 14, height: 14)
                    .rotationEffect(.degrees(angle))
            }
        }
    }
}

/// Ampelpunkt für den Verbindungszustand. Mit „Ohne Farbe unterscheiden“ trägt jede Stufe eine eigene Form.
public struct ConnectivityDot: View {
    let light: ConnectivityLight
    @Environment(\.accessibilityDifferentiateWithoutColor) private var differentiate
    public init(_ light: ConnectivityLight) { self.light = light }

    private var color: Color { switch light { case .green: .green; case .yellow: .yellow; case .red: .red } }
    private var symbol: String {
        guard differentiate else { return "circle.fill" }
        return switch light { case .green: "circle.fill"; case .yellow: "triangle.fill"; case .red: "square.fill" }
    }

    public var body: some View {
        // Haarlinie in der Textfarbe: hält Gelb auf hellem und Grün/Rot auf dunklem Grund erkennbar.
        Image(systemName: symbol).font(.system(size: 10)).foregroundStyle(color)
            .overlay { if !differentiate { Circle().strokeBorder(.primary.opacity(0.25), lineWidth: 0.5).padding(0.5) } }
            .accessibilityHidden(true)
    }
}
