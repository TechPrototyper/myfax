import Foundation
import MeinFaxKit
import Observation

/// Zustand der Menüleisten-App: pollt den Server (Gesundheit, Leitungen, Eingang, letzte Aufträge)
/// und folgt dem Ereignisstrom für Sende- und Empfangslampe.
@MainActor @Observable
public final class StatusModel {
    public var context: ServerContext?
    public var health: Health?
    public var lines: [Line] = []
    public var inboxes: [InboxStatus] = []
    public var recent: [Job] = []
    public var unread = 0
    public var activity = ActivityState()
    public var hasPolled = false
    public var errorText: String?
    public var blinkOn = false
    public var now = Date()

    @ObservationIgnored private let store: ContextStore
    @ObservationIgnored private let session: URLSession
    @ObservationIgnored public private(set) var client: FaxClient?
    @ObservationIgnored private var tasks: [Task<Void, Never>] = []

    public init(store: ContextStore = KeychainContextStore(), session: URLSession = .shared) {
        self.store = store
        self.session = session
    }

    // MARK: Abgeleitete Anzeige

    public var light: ConnectivityLight {
        guard context != nil else { return .red }
        if !hasPolled { return .yellow }                       // Verbindung wird aufgebaut
        return ConnectivityLight.from(health: health, lines: lines, inboxes: inboxes)
    }

    public var title: String {
        switch light {
        case .green: "Verbunden"
        case .yellow: hasPolled ? "Leitung belegt" : "Verbindung wird aufgebaut"
        case .red: "Nicht erreichbar"
        }
    }

    public var detail: String? {
        if context == nil { return "Kein Server eingerichtet. Öffnen Sie die Einstellungen." }
        if health == nil && hasPolled { return errorText ?? "Der Server antwortet nicht." }
        if let l = lines.first(where: { $0.state == "unreachable" }) { return "Leitung „\(l.name)“ nicht erreichbar." }
        if let i = inboxes.first(where: { $0.state == "error" }) { return i.lastError ?? "Faxeingang gestört." }
        return nil
    }

    public var sendingLamp: Bool { activity.sending != nil }
    public var receivingLamp: Bool { activity.receivingLamp(now: now) }
    public var serverLabel: String { context.map { $0.server.host() ?? $0.server.absoluteString } ?? "–" }

    // MARK: Lebenszyklus

    /// Kontext laden und Client bauen, ohne Schleifen zu starten (Tests rufen refresh()/consumeStream() selbst).
    public func prepare() {
        loadContext()
        client = context.map { FaxClient(context: $0, session: session) }
    }

    public func start() {
        stop()
        prepare()
        guard client != nil else { return }
        tasks = [
            Task { [weak self] in await self?.pollLoop() },
            Task { [weak self] in await self?.streamLoop() },
            Task { [weak self] in await self?.tickLoop() },
        ]
    }

    public func stop() {
        tasks.forEach { $0.cancel() }
        tasks = []
    }

    private func loadContext() {
        let env = ProcessInfo.processInfo.environment
        if let server = env["MEINFAX_SERVER"], let url = URL(string: server) {       // Entwicklung/Tests
            context = ServerContext(name: "env", server: url, token: env["MEINFAX_TOKEN"])
            return
        }
        context = (try? store.current()) ?? nil
    }

    public func apply(_ newContext: ServerContext) throws {
        try store.save(newContext)
        try store.setCurrent(name: newContext.name)
        hasPolled = false; health = nil; lines = []; inboxes = []; recent = []; errorText = nil
        activity = ActivityState()
        start()
    }

    // MARK: Schleifen

    private func pollLoop() async {
        while !Task.isCancelled {
            await refresh()
            try? await Task.sleep(for: .seconds(5))
        }
    }

    public func refresh() async {
        guard let client else { return }
        do {
            async let h = client.health()
            async let l = client.lines()
            async let i = client.inboxes()
            async let j = client.jobs({ var f = JobFilter(); f.limit = 6; return f }())
            async let r = client.received(unreadOnly: true, limit: 100)
            let (health, lines, inboxes, jobs, unread) = try await (h, l, i, j, r)
            self.health = health; self.lines = lines; self.inboxes = inboxes
            self.recent = jobs; self.unread = unread.count; self.errorText = nil
        } catch let e as APIError where e.isUnauthorized {
            fail("Anmeldung abgelehnt: Token prüfen.")
        } catch {
            fail((error as? LocalizedError)?.errorDescription ?? error.localizedDescription)
        }
        hasPolled = true
    }

    private func fail(_ text: String) {
        health = nil; lines = []; inboxes = []; errorText = text
    }

    private func streamLoop() async {
        while !Task.isCancelled {
            await consumeStream()                              // Verbindung weg: die Poll-Schleife meldet es
            try? await Task.sleep(for: .seconds(3))
        }
    }

    /// Ein Durchlauf des Ereignisstroms bis zu seinem Ende (nach Fehler oder Serverabbruch).
    public func consumeStream() async {
        guard let client else { return }
        let since = activity.lastEventID > 0 ? activity.lastEventID : nil
        do {
            for try await ev in client.eventStream(since: since) {
                activity.apply(ev)
                if ev.kind == "job.finished" || ev.kind == "fax.received" { await refresh() }
            }
        } catch {}
    }

    private func tickLoop() async {
        while !Task.isCancelled {
            now = Date()
            blinkOn.toggle()
            try? await Task.sleep(for: .milliseconds(500))
        }
    }
}

// MARK: - Vorschau-Szenarien (für Screenshots ohne Server)

extension StatusModel {
    public enum Scenario: String, CaseIterable {
        case idle, connecting, negotiating, transmitting, received, serverDown, lineBusy, noServer
    }

    public static func preview(_ s: Scenario) -> StatusModel {
        let m = StatusModel(store: InMemoryContextStore())
        if s != .noServer { m.context = ServerContext(name: "local", server: URL(string: "http://127.0.0.1:8765")!) }
        m.hasPolled = s != .connecting
        let now = Date()
        m.now = now
        let idle = Line.preview(state: s == .lineBusy ? "busy" : "idle")
        if s != .serverDown && s != .noServer && s != .connecting {
            m.health = Health(preview: now)
            m.lines = [idle]
            m.inboxes = [InboxStatus.preview]
            m.recent = Job.previewList(now: now)
        }
        if s == .serverDown { m.errorText = "Server 127.0.0.1 nicht erreichbar: Verbindung abgelehnt" }
        switch s {
        case .negotiating:  m.activity.sending = .init(jobID: "a", to: "040123456", attempt: 1, phase: .negotiating, progress: 0)
        case .transmitting: m.activity.sending = .init(jobID: "a", to: "040123456", attempt: 1, phase: .transmitting, progress: 62)
        case .connecting:   m.activity.sending = nil
        case .received:
            m.activity.lastReceivedAt = now.addingTimeInterval(-2)
            m.activity.lastReceivedFrom = "040777888"
            m.unread = 2
        case .lineBusy:
            m.activity.sending = .init(jobID: "a", to: "040123456", attempt: 1, phase: .waitingLine, progress: 0)
        default: break
        }
        return m
    }
}

private extension Health { init(preview now: Date) { self = try! JSONDecoder().decode(Health.self, from: Data(#"{"status":"ok","version":"0.1.0","time":\#(now.timeIntervalSince1970)}"#.utf8)) } }
private extension Line {
    static func preview(state: String) -> Line {
        try! JSONDecoder().decode(Line.self, from: Data(#"{"name":"fritzbox","type":"fritzbox","state":"\#(state)","detail":null,"running_job":null,"queued":0,"supports_abort":false,"default":true}"#.utf8))
    }
}
private extension InboxStatus {
    static var preview: InboxStatus {
        try! JSONDecoder().decode(InboxStatus.self, from: Data(#"{"name":"fritz-inbox","type":"fritz_smb","state":"ok","last_ok":null,"last_error":null,"stats":{},"delete_source":false,"sent_copies":"ignore"}"#.utf8))
    }
}
private extension Job {
    static func previewList(now: Date) -> [Job] {
        func job(_ id: String, _ state: String, _ to: String, _ title: String, ago: Double, kind: String? = nil) -> Job {
            let t = now.timeIntervalSince1970 - ago
            let fk = kind.map { "\"\($0)\"" } ?? "null"
            let json = #"{"id":"\#(id)","created":\#(t),"updated":\#(t),"state":"\#(state)","phase":null,"to":"\#(to)","title":"\#(title)","profile":"default","transport":"fritzbox","attempt":1,"pages":3,"priority":0,"send_at":null,"not_after":null,"next_try":null,"failure_kind":\#(fk),"error":null,"result":null,"spec":{"to":"\#(to)"}}"#
            return try! JSONDecoder().decode(Job.self, from: Data(json.utf8))
        }
        return [job("1", "ok", "040555123", "Schriftsatz an das Gericht", ago: 300),
                job("2", "failed", "040555999", "Stellungnahme", ago: 3600, kind: "after_connect"),
                job("3", "queued", "040111222", "Antrag auf Fristverlängerung", ago: 60),
                job("4", "ok", "0531555000", "Testseite", ago: 86400)]
    }
}
