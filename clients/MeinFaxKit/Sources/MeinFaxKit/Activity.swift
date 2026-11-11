import Foundation

public extension Phase {
    /// Anzeigetext für Sende-Wartezustände.
    var germanLabel: String {
        switch self {
        case .waitingLine: "Warte auf Verbindung"
        case .connecting: "Verbindung wird aufgebaut"
        case .negotiating: "Warte auf Abstimmung"
        case .transmitting: "Sende"
        case .finished: "Fertig"
        case .unrecognized: "Arbeite"
        }
    }
}

/// Live-Zustand aus dem Ereignisstrom: Sendelampe, Empfangslampe, letztes Ergebnis.
/// Reine Wertlogik ohne UI und ohne Netz -- Menüleiste, App, Intents und iOS nutzen dasselbe.
public struct ActivityState: Sendable, Equatable {
    public struct Sending: Sendable, Equatable {
        public var jobID: String
        public var to: String?
        public var attempt: Int
        public var phase: Phase
        public var progress: Int
        public init(jobID: String, to: String? = nil, attempt: Int = 1, phase: Phase = .waitingLine, progress: Int = 0) {
            self.jobID = jobID; self.to = to; self.attempt = attempt; self.phase = phase; self.progress = progress
        }
    }

    public struct Finished: Sendable, Equatable {
        public var jobID: String
        public var state: JobState
        public var at: Date
        public var failureKind: FailureKind?
        public init(jobID: String, state: JobState, at: Date, failureKind: FailureKind? = nil) {
            self.jobID = jobID; self.state = state; self.at = at; self.failureKind = failureKind
        }
    }

    public var sending: Sending?
    public var lastFinished: Finished?
    public var lastReceivedAt: Date?
    public var lastReceivedFrom: String?
    public var lastEventID = 0

    public init() {}

    public mutating func apply(_ ev: FaxEvent) {
        lastEventID = max(lastEventID, ev.id)
        switch ev.kind {
        case "job.started":
            guard let id = ev.jobId else { return }
            sending = Sending(jobID: id, to: ev.data["to"]?.string, attempt: ev.data["attempt"]?.int ?? 1,
                              phase: .waitingLine, progress: 0)
        case "job.phase":
            guard var s = sending, s.jobID == ev.jobId, let p = ev.phase else { return }
            s.phase = p
            // Ein Fortschrittswert gehört nur zur Übertragung; beim Wechsel der Phase zurücksetzen.
            s.progress = ev.progress ?? (p == .transmitting ? s.progress : 0)
            sending = s
        case "job.finished":
            let state = ev.data["state"]?.string.flatMap { JobState(rawValue: $0) } ?? .unrecognized
            if sending?.jobID == ev.jobId { sending = nil }
            if let id = ev.jobId {
                let kind = ev.data["failure_kind"]?.string.flatMap { FailureKind(rawValue: $0) }
                lastFinished = Finished(jobID: id, state: state, at: ev.date, failureKind: kind)
            }
        case "job.retry", "job.delayed":
            if sending?.jobID == ev.jobId { sending = nil }
        case "fax.received":
            lastReceivedAt = ev.date
            lastReceivedFrom = ev.data["from"]?.string
        default:
            break
        }
    }

    /// Empfangslampe: leuchtet kurz nach dem Eingang eines Faxes. (Die Box meldet den Empfang erst nach
    /// Ende der Übertragung; ein laufender Empfang ist nicht sichtbar.)
    public func receivingLamp(now: Date = Date(), hold: TimeInterval = 8) -> Bool {
        guard let t = lastReceivedAt else { return false }
        return now.timeIntervalSince(t) < hold
    }

    /// Ergebnislampe nach dem Senden: grün (ok) oder rot (alles andere Endgültige), kurz sichtbar.
    public func resultLamp(now: Date = Date(), hold: TimeInterval = 8) -> JobState? {
        guard let f = lastFinished, now.timeIntervalSince(f.at) < hold else { return nil }
        return f.state
    }
}
