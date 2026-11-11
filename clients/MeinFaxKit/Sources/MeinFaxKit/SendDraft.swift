import Foundation

/// Reiter der Sendemaske. Jeder Reiter kann seine Werte als Standard merken ("Diese Einstellung merken").
public enum DraftTab: String, Codable, CaseIterable, Sendable, Identifiable {
    case cover, schedule, retry, notify, delivery
    public var id: String { rawValue }
    public var title: String {
        switch self {
        case .cover: "Deckblatt"
        case .schedule: "Zeitplan"
        case .retry: "Wiederholung"
        case .notify: "Benachrichtigung"
        case .delivery: "Qualität & Versand"
        }
    }
}

public struct CoverOptions: Codable, Equatable, Sendable {
    public enum Mode: String, Codable, CaseIterable, Sendable { case auto, force, off }
    public var mode: Mode = .auto
    public var subject = ""            // gilt nur für dieses Fax
    public var attn = ""               // z. Hd.: nur dieses Fax
    public var reference = ""          // Aktenzeichen: nur dieses Fax, wird nie geraten oder gemerkt
    public var recipientName = ""      // nur dieses Fax
    public var note = ""
    public var confidential = true
    public init() {}

    /// Was dauerhaft gemerkt werden darf. Betreff, Aktenzeichen, z. Hd. und Empfängername bleiben
    /// ausdrücklich draußen: ein gemerktes Aktenzeichen würde unbemerkt auf ein anderes Fax geraten.
    func forPersistence() -> CoverOptions {
        var c = CoverOptions(); c.mode = mode; c.note = note; c.confidential = confidential; return c
    }
}

public struct ScheduleOptions: Codable, Equatable, Sendable {
    public var sendAt: Date?
    public var notAfter: Date?
    public var windowEnabled = false
    public var windowStartMinutes = 6 * 60
    public var windowEndMinutes = 22 * 60
    public var hold = false
    public init() {}

    /// Absoluter Zeitpunkt gehört zu einem Fax; gemerkt werden nur Sendefenster und Zurückhalten.
    func forPersistence() -> ScheduleOptions {
        var s = ScheduleOptions(); s.windowEnabled = windowEnabled
        s.windowStartMinutes = windowStartMinutes; s.windowEndMinutes = windowEndMinutes; s.hold = hold
        return s
    }
}

public struct RetryOptions: Codable, Equatable, Sendable {
    public var extraAttempts = 0
    public var intervalMinutes = 20
    /// Nach Verbindungsaufbau wiederholen kann beim Empfänger Teilfaxe hinterlassen: nur auf ausdrückliche Wahl.
    public var retryAfterConnect = false
    public var retryUnknown = false
    public init() {}
}

public struct NotifyOptions: Codable, Equatable, Sendable {
    public var webhookURL = ""
    public var webhookSecret = ""      // wird nie gemerkt
    public var hookFile = ""
    public var events: Set<String> = ["ok", "failed", "expired", "unknown"]
    public init() {}
    func forPersistence() -> NotifyOptions { var n = self; n.webhookSecret = ""; return n }
}

public struct DeliveryOptions: Codable, Equatable, Sendable {
    public enum Report: String, Codable, CaseIterable, Sendable { case firstPage = "first-page", separate, off }
    public var resolution: String?     // nil = Profil
    public var priority = 0
    public var report: Report = .firstPage
    public var transport = ""
    public var profile = "default"
    public init() {}
}

public enum DraftIssue: Equatable, Sendable, CustomStringConvertible {
    case noRecipient
    case invalidNumber(String)
    case noContent
    case notAfterBeforeSend
    case windowHasNoLength
    case invalidWebhook(String)

    public var description: String {
        switch self {
        case .noRecipient: "Bitte mindestens eine Faxnummer eingeben."
        case .invalidNumber(let n): "„\(n)“ ist keine gültige Faxnummer."
        case .noContent: "Bitte eine Datei hinzufügen oder einen Text eingeben."
        case .notAfterBeforeSend: "„Verfällt nach“ liegt vor dem Sendezeitpunkt."
        case .windowHasNoLength: "Das Sendefenster hat die Länge null."
        case .invalidWebhook(let u): "Die Webhook-Adresse „\(u)“ ist ungültig."
        }
    }
}

/// Alles, was in der Sendemaske eingestellt wird; erzeugt die Serveraufträge (einer je Empfänger).
public struct SendDraft: Equatable, Sendable {
    public var recipients: [String] = []
    public var altNumbers: [String] = []
    public var title = ""
    public var text = ""
    public var fileCount = 0
    public var cover = CoverOptions()
    public var schedule = ScheduleOptions()
    public var retry = RetryOptions()
    public var notify = NotifyOptions()
    public var delivery = DeliveryOptions()
    public init() {}

    // MARK: Prüfung

    public static func isPlausibleNumber(_ raw: String) -> Bool {
        let s = raw.trimmingCharacters(in: .whitespaces)
        let digits = s.filter(\.isNumber)
        let allowed = s.allSatisfy { $0.isNumber || " +-/()".contains($0) }
        return allowed && (3...22).contains(digits.count) && !(s.contains("+") && !s.hasPrefix("+"))
    }

    static func isValidWebhook(_ s: String) -> Bool {
        guard let u = URL(string: s), let scheme = u.scheme?.lowercased(), ["http", "https"].contains(scheme),
              u.host() != nil else { return false }
        return true
    }

    public func issues() -> [DraftIssue] {
        var out: [DraftIssue] = []
        let rec = recipients.filter { !$0.trimmingCharacters(in: .whitespaces).isEmpty }
        if rec.isEmpty { out.append(.noRecipient) }
        for n in rec + altNumbers where !Self.isPlausibleNumber(n) { out.append(.invalidNumber(n)) }
        if fileCount == 0 && text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { out.append(.noContent) }
        if let a = schedule.notAfter, a <= (schedule.sendAt ?? Date()) { out.append(.notAfterBeforeSend) }
        if schedule.windowEnabled && schedule.windowStartMinutes == schedule.windowEndMinutes { out.append(.windowHasNoLength) }
        let hook = notify.webhookURL.trimmingCharacters(in: .whitespaces)
        if !hook.isEmpty, !Self.isValidWebhook(hook) { out.append(.invalidWebhook(hook)) }
        return out
    }

    /// Hinweise, die den Versand nicht verhindern, aber gelesen werden sollten.
    public func warnings() -> [String] {
        var w: [String] = []
        if retry.extraAttempts > 0 && retry.retryAfterConnect {
            w.append("Wiederholung nach Verbindungsaufbau kann beim Empfänger Teilfaxe hinterlassen.")
        }
        if retry.extraAttempts > 0 && retry.retryUnknown {
            w.append("Bei unklarem Ausgang wiederholen kann ein Fax doppelt zustellen.")
        }
        if recipients.count > 1 { w.append("Es werden \(recipients.count) getrennte Faxe gesendet.") }
        return w
    }

    // MARK: Aufträge

    public func specs(timeZone: TimeZone = .current, dryRun: Bool = false) throws -> [JobSpec] {
        if let first = issues().first { throw DraftSpecError.invalid(first) }
        let iso = ISO8601DateFormatter()
        iso.timeZone = timeZone
        iso.formatOptions = [.withInternetDateTime]
        return recipients.map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }.map { number in
            var s = JobSpec(to: number)
            s.altNumbers = altNumbers
            s.title = title
            s.text = text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? nil : text
            s.profile = delivery.profile.isEmpty ? "default" : delivery.profile
            s.transport = delivery.transport.isEmpty ? nil : delivery.transport
            s.resolution = delivery.resolution
            s.priority = delivery.priority
            s.report = delivery.report.rawValue
            s.hold = schedule.hold
            s.dryRun = dryRun
            s.cover.mode = cover.mode.rawValue
            s.cover.subject = cover.subject; s.cover.attn = cover.attn; s.cover.ref = cover.reference
            s.cover.note = cover.note; s.cover.toName = cover.recipientName; s.cover.confidential = cover.confidential
            s.schedule.sendAt = schedule.sendAt.map(iso.string)
            s.schedule.notAfter = schedule.notAfter.map(iso.string)
            if schedule.windowEnabled {
                s.schedule.window = Self.window(schedule.windowStartMinutes, schedule.windowEndMinutes)
            }
            s.retry.max = retry.extraAttempts
            s.retry.intervalSeconds = max(1, retry.intervalMinutes) * 60
            var on: [FailureKind] = [.notConnected]
            if retry.retryAfterConnect { on.append(.afterConnect) }
            if retry.retryUnknown { on.append(.unknown) }
            s.retry.on = on
            let events = notify.events.sorted()
            let hook = notify.webhookURL.trimmingCharacters(in: .whitespaces)
            if !hook.isEmpty {
                s.notify.append(NotifySpec(type: "url", target: hook, secret: notify.webhookSecret.isEmpty ? nil : notify.webhookSecret, on: events))
            }
            let file = notify.hookFile.trimmingCharacters(in: .whitespaces)
            if !file.isEmpty { s.notify.append(NotifySpec(type: "file", target: file, on: events)) }
            return s
        }
    }

    static func window(_ a: Int, _ b: Int) -> String {
        String(format: "%02d:%02d-%02d:%02d", a / 60, a % 60, b / 60, b % 60)
    }
}

public enum DraftSpecError: Error, Equatable, LocalizedError {
    case invalid(DraftIssue)
    public var errorDescription: String? { if case .invalid(let i) = self { i.description } else { nil } }
}

// MARK: - "Diese Einstellung merken"

public protocol DraftDefaultsStore: Sendable {
    func data(forKey key: String) -> Data?
    func set(_ data: Data?, forKey key: String)
}

public final class InMemoryDraftStore: DraftDefaultsStore, @unchecked Sendable {
    private let lock = NSLock()
    private var values: [String: Data] = [:]
    public init() {}
    public func data(forKey key: String) -> Data? { lock.withLock { values[key] } }
    public func set(_ data: Data?, forKey key: String) { lock.withLock { values[key] = data } }
    public var keys: [String] { lock.withLock { values.keys.sorted() } }
}

public struct UserDefaultsDraftStore: DraftDefaultsStore {
    nonisolated(unsafe) private let defaults: UserDefaults
    public init(defaults: UserDefaults = .standard) { self.defaults = defaults }
    public func data(forKey key: String) -> Data? { defaults.data(forKey: key) }
    public func set(_ data: Data?, forKey key: String) {
        if let data { defaults.set(data, forKey: key) } else { defaults.removeObject(forKey: key) }
    }
}

public enum DraftMemory {
    static func key(_ tab: DraftTab) -> String { "meinfax.draft.\(tab.rawValue)" }

    /// Entwurf mit den gemerkten Reiter-Werten; `remembered` = Reiter mit gesetztem Häkchen.
    public static func load(from store: DraftDefaultsStore) -> (draft: SendDraft, remembered: Set<DraftTab>) {
        var d = SendDraft()
        var flags: Set<DraftTab> = []
        let dec = JSONDecoder()
        func read<T: Decodable>(_ tab: DraftTab, _ type: T.Type) -> T? {
            store.data(forKey: key(tab)).flatMap { try? dec.decode(T.self, from: $0) }
        }
        if let v = read(.cover, CoverOptions.self) { d.cover = v; flags.insert(.cover) }
        if let v = read(.schedule, ScheduleOptions.self) { d.schedule = v; flags.insert(.schedule) }
        if let v = read(.retry, RetryOptions.self) { d.retry = v; flags.insert(.retry) }
        if let v = read(.notify, NotifyOptions.self) { d.notify = v; flags.insert(.notify) }
        if let v = read(.delivery, DeliveryOptions.self) { d.delivery = v; flags.insert(.delivery) }
        return (d, flags)
    }

    /// Speichert die Reiter mit Häkchen; Reiter ohne Häkchen verlieren ihren gemerkten Wert (zurück auf Werkseinstellung).
    public static func persist(_ draft: SendDraft, remembered: Set<DraftTab>, to store: DraftDefaultsStore) {
        let enc = JSONEncoder()
        func write<T: Encodable>(_ tab: DraftTab, _ value: T) {
            store.set(remembered.contains(tab) ? try? enc.encode(value) : nil, forKey: key(tab))
        }
        write(.cover, draft.cover.forPersistence())
        write(.schedule, draft.schedule.forPersistence())
        write(.retry, draft.retry)
        write(.notify, draft.notify.forPersistence())
        write(.delivery, draft.delivery)
    }
}
