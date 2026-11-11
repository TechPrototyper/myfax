import Foundation

// Diese Typen spiegeln die OpenAPI-Spezifikation des Servers (/openapi.json).
// Explizite CodingKeys statt keyDecodingStrategy: die automatische Umwandlung würde auch die
// Schlüssel freier Dictionaries (tags, result, data) verändern.

public enum JobState: String, Codable, Sendable, CaseIterable {
    case queued, held, running, ok, failed, cancelled, expired, unknown
    case unrecognized   // Wert einer neueren Serverversion

    public init(from decoder: Decoder) throws {
        let raw = try decoder.singleValueContainer().decode(String.self)
        self = JobState(rawValue: raw) ?? .unrecognized
    }

    public var isTerminal: Bool { [.ok, .failed, .cancelled, .expired, .unknown].contains(self) }
}

/// Live-Phase eines laufenden Auftrags (Lampen und Wartezustände).
public enum Phase: String, Codable, Sendable {
    case waitingLine = "waiting_line"     // Warte auf Verbindung/Leitung
    case connecting                       // Verbindungsaufbau
    case negotiating                      // Warte auf Abstimmung
    case transmitting                     // Senden
    case finished
    case unrecognized

    public init(from decoder: Decoder) throws {
        let raw = try decoder.singleValueContainer().decode(String.self)
        self = Phase(rawValue: raw) ?? .unrecognized
    }
}

public enum FailureKind: String, Codable, Sendable {
    case notConnected = "not_connected"     // nie verbunden: gefahrlos wiederholbar
    case afterConnect = "after_connect"     // Abbruch nach Verbindungsaufbau: Teilfax möglich
    case rejected, unknown
    case unrecognized

    public init(from decoder: Decoder) throws {
        let raw = try decoder.singleValueContainer().decode(String.self)
        self = FailureKind(rawValue: raw) ?? .unrecognized
    }
}

public struct CoverSpec: Codable, Sendable, Equatable {
    public var mode: String = "auto"          // auto | force | off
    public var subject = ""
    public var attn = ""
    public var ref = ""
    public var note = ""
    public var toName = ""
    public var confidential = true
    public init() {}
    enum CodingKeys: String, CodingKey { case mode, subject, attn, ref, note, toName = "to_name", confidential }
    public init(from d: Decoder) throws {
        let c = try d.container(keyedBy: CodingKeys.self)
        mode = try c.decodeIfPresent(String.self, forKey: .mode) ?? "auto"
        subject = try c.decodeIfPresent(String.self, forKey: .subject) ?? ""
        attn = try c.decodeIfPresent(String.self, forKey: .attn) ?? ""
        ref = try c.decodeIfPresent(String.self, forKey: .ref) ?? ""
        note = try c.decodeIfPresent(String.self, forKey: .note) ?? ""
        toName = try c.decodeIfPresent(String.self, forKey: .toName) ?? ""
        confidential = try c.decodeIfPresent(Bool.self, forKey: .confidential) ?? true
    }
}

public struct ScheduleSpec: Codable, Sendable, Equatable {
    public var sendAt: String?       // ISO 8601; ohne Offset: Zeitzone des Profils
    public var notAfter: String?
    public var window: String?       // "06:00-22:00"
    public init(sendAt: String? = nil, notAfter: String? = nil, window: String? = nil) {
        self.sendAt = sendAt; self.notAfter = notAfter; self.window = window
    }
    enum CodingKeys: String, CodingKey { case sendAt = "send_at", notAfter = "not_after", window }
}

public struct RetrySpec: Codable, Sendable, Equatable {
    public var max = 0
    public var intervalSeconds = 1200
    public var on: [FailureKind] = [.notConnected]
    public init() {}
    enum CodingKeys: String, CodingKey { case max, intervalSeconds = "interval_s", on }
    public init(from d: Decoder) throws {
        let c = try d.container(keyedBy: CodingKeys.self)
        max = try c.decodeIfPresent(Int.self, forKey: .max) ?? 0
        intervalSeconds = try c.decodeIfPresent(Int.self, forKey: .intervalSeconds) ?? 1200
        on = try c.decodeIfPresent([FailureKind].self, forKey: .on) ?? [.notConnected]
    }
}

public struct NotifySpec: Codable, Sendable, Equatable {
    public var type: String          // url | file | cmd
    public var target: String
    public var secret: String?       // vom Server beim Lesen maskiert ("***")
    public var on: [String]
    public init(type: String, target: String, secret: String? = nil,
                on: [String] = ["ok", "failed", "expired", "unknown"]) {
        self.type = type; self.target = target; self.secret = secret; self.on = on
    }
}

public struct JobSpec: Codable, Sendable, Equatable {
    public var to: String
    public var altNumbers: [String] = []
    public var profile = "default"
    public var fromNumber: String?
    public var fromName: String?
    public var transport: String?
    public var title = ""
    public var text: String?
    public var resolution: String?        // fine | standard
    public var cover = CoverSpec()
    public var schedule = ScheduleSpec()
    public var retry = RetrySpec()
    public var notify: [NotifySpec] = []
    public var tags: [String: String] = [:]
    public var meta: [String: JSONValue] = [:]
    public var report = "first-page"
    public var priority = 0
    public var hold = false
    public var dryRun = false
    public var idempotencyKey: String?

    public init(to: String) { self.to = to }

    enum CodingKeys: String, CodingKey {
        case to, altNumbers = "alt_numbers", profile, fromNumber = "from_number", fromName = "from_name",
             transport, title, text, resolution, cover, schedule, retry, notify, tags, meta, report,
             priority, hold, dryRun = "dry_run", idempotencyKey = "idempotency_key"
    }

    public init(from d: Decoder) throws {
        let c = try d.container(keyedBy: CodingKeys.self)
        to = try c.decode(String.self, forKey: .to)
        altNumbers = try c.decodeIfPresent([String].self, forKey: .altNumbers) ?? []
        profile = try c.decodeIfPresent(String.self, forKey: .profile) ?? "default"
        fromNumber = try c.decodeIfPresent(String.self, forKey: .fromNumber)
        fromName = try c.decodeIfPresent(String.self, forKey: .fromName)
        transport = try c.decodeIfPresent(String.self, forKey: .transport)
        title = try c.decodeIfPresent(String.self, forKey: .title) ?? ""
        text = try c.decodeIfPresent(String.self, forKey: .text)
        resolution = try c.decodeIfPresent(String.self, forKey: .resolution)
        cover = try c.decodeIfPresent(CoverSpec.self, forKey: .cover) ?? CoverSpec()
        schedule = try c.decodeIfPresent(ScheduleSpec.self, forKey: .schedule) ?? ScheduleSpec()
        retry = try c.decodeIfPresent(RetrySpec.self, forKey: .retry) ?? RetrySpec()
        notify = try c.decodeIfPresent([NotifySpec].self, forKey: .notify) ?? []
        tags = try c.decodeIfPresent([String: String].self, forKey: .tags) ?? [:]
        meta = try c.decodeIfPresent([String: JSONValue].self, forKey: .meta) ?? [:]
        report = try c.decodeIfPresent(String.self, forKey: .report) ?? "first-page"
        priority = try c.decodeIfPresent(Int.self, forKey: .priority) ?? 0
        hold = try c.decodeIfPresent(Bool.self, forKey: .hold) ?? false
        dryRun = try c.decodeIfPresent(Bool.self, forKey: .dryRun) ?? false
        idempotencyKey = try c.decodeIfPresent(String.self, forKey: .idempotencyKey)
    }
}

public struct Job: Codable, Sendable, Equatable, Identifiable {
    public let id: String
    public let created: Double
    public let updated: Double
    public let state: JobState
    public let phase: String?
    public let to: String
    public let title: String
    public let profile: String
    public let transport: String?
    public let attempt: Int
    public let pages: Int?
    public let priority: Int
    public let sendAt: Double?
    public let notAfter: Double?
    public let nextTry: Double?
    public let failureKind: FailureKind?
    public let error: String?
    public let result: [String: JSONValue]?
    public let spec: JobSpec

    enum CodingKeys: String, CodingKey {
        case id, created, updated, state, phase, to, title, profile, transport, attempt, pages, priority,
             sendAt = "send_at", notAfter = "not_after", nextTry = "next_try",
             failureKind = "failure_kind", error, result, spec
    }

    public var createdDate: Date { Date(timeIntervalSince1970: created) }
    public var livePhase: Phase? { phase.map { Phase(rawValue: $0) ?? .unrecognized } }
    public var reasonText: String? { result?["reason_text"]?.string }
    public var durationSeconds: Double? { result?["duration_s"]?.number }
}

public struct DryRun: Codable, Sendable, Equatable {
    public let state: String
    public let to: String
    public let fromNumber: String
    public let transport: String
    public let pages: Int
    public let coverAdded: Bool
    public let pdfBytes: Int
    public let faxBytesEstimate: Int?
    public let wouldSendAt: Double?
    public let warnings: [String]
    enum CodingKeys: String, CodingKey {
        case state, to, fromNumber = "from_number", transport, pages, coverAdded = "cover_added",
             pdfBytes = "pdf_bytes", faxBytesEstimate = "fax_bytes_estimate",
             wouldSendAt = "would_send_at", warnings
    }
}

/// Antwort von POST /v1/jobs: ein Auftrag oder (bei `dry_run`) ein Probelauf.
public enum SubmitResult: Sendable, Equatable {
    case job(Job)
    case dryRun(DryRun)
}

public struct Profile: Codable, Sendable, Equatable, Identifiable {
    public var name: String
    public var number: String
    public var displayName: String
    public var addressLines: [String]
    public var phone: String
    public var email: String
    public var timezone: String
    public var resolution: String
    public var coverNotice: String?
    public var transport: String?
    public var id: String { name }

    public init(name: String, number: String = "", displayName: String = "", addressLines: [String] = [],
                phone: String = "", email: String = "", timezone: String = "Europe/Berlin",
                resolution: String = "fine", coverNotice: String? = nil, transport: String? = nil) {
        self.name = name; self.number = number; self.displayName = displayName
        self.addressLines = addressLines; self.phone = phone; self.email = email
        self.timezone = timezone; self.resolution = resolution
        self.coverNotice = coverNotice; self.transport = transport
    }

    enum CodingKeys: String, CodingKey {
        case name, number, displayName = "display_name", addressLines = "address_lines", phone, email,
             timezone, resolution, coverNotice = "cover_notice", transport
    }
}

public struct FaxEvent: Codable, Sendable, Equatable, Identifiable {
    public let id: Int
    public let ts: Double
    public let jobId: String?
    public let kind: String
    public let data: [String: JSONValue]
    enum CodingKeys: String, CodingKey { case id, ts, jobId = "job_id", kind, data }
    public var date: Date { Date(timeIntervalSince1970: ts) }
    public var phase: Phase? { data["phase"]?.string.map { Phase(rawValue: $0) ?? .unrecognized } }
    public var progress: Int? { data["progress"]?.int }
}

public struct ReceivedFax: Codable, Sendable, Equatable, Identifiable {
    public let id: String
    public let ts: Double
    public let fromNumber: String?
    public let pages: Int?
    public let source: String?
    public let sha256: String?
    public let ack: Bool
    public let meta: [String: JSONValue]
    enum CodingKeys: String, CodingKey { case id, ts, fromNumber = "from_number", pages, source, sha256, ack, meta }
    public var date: Date { Date(timeIntervalSince1970: ts) }
}

public struct Line: Codable, Sendable, Equatable, Identifiable {
    public let name: String
    public let type: String
    public let state: String               // idle | busy | unreachable
    public let detail: JSONValue?
    public let runningJob: String?
    public let queued: Int
    public let supportsAbort: Bool
    public let isDefault: Bool
    public var id: String { name }
    enum CodingKeys: String, CodingKey {
        case name, type, state, detail, runningJob = "running_job", queued,
             supportsAbort = "supports_abort", isDefault = "default"
    }
}

public struct InboxStatus: Codable, Sendable, Equatable, Identifiable {
    public let name: String
    public let type: String
    public let state: String               // never | ok | error
    public let lastOk: Double?
    public let lastError: String?
    public let stats: [String: Int]
    public let deleteSource: Bool
    public let sentCopies: String
    public var id: String { name }
    enum CodingKeys: String, CodingKey {
        case name, type, state, lastOk = "last_ok", lastError = "last_error", stats,
             deleteSource = "delete_source", sentCopies = "sent_copies"
    }
}

public struct DoctorCheck: Codable, Sendable, Equatable, Identifiable {
    public let name: String
    public let ok: Bool
    public let detail: String?
    public var id: String { name }
}

public struct DoctorReport: Codable, Sendable, Equatable {
    public let ok: Bool
    public let checks: [DoctorCheck]
    public let lines: [Line]
}

public struct Health: Codable, Sendable, Equatable {
    public let status: String
    public let version: String
    public let time: Double
}

/// Gesamtzustand für das Menüleisten-Symbol: grün/gelb/rot.
public enum ConnectivityLight: Sendable, Equatable {
    case green      // Server erreichbar, alle Leitungen bereit
    case yellow     // wird aufgebaut / Leitung belegt / Server startet
    case red        // Server fehlt, Leitung oder Eingang nicht erreichbar

    public static func from(health: Health?, lines: [Line], inboxes: [InboxStatus]) -> ConnectivityLight {
        guard health != nil else { return .red }
        if lines.isEmpty || lines.contains(where: { $0.state == "unreachable" })
            || inboxes.contains(where: { $0.state == "error" }) { return .red }
        if lines.contains(where: { $0.state == "busy" }) { return .yellow }
        return .green
    }
}
