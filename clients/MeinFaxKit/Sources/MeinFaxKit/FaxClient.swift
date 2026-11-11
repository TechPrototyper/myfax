import Foundation

public struct APIError: Error, LocalizedError, Sendable, Equatable {
    public let status: Int
    public let message: String
    public var errorDescription: String? { "\(message) (HTTP \(status))" }
    public var isUnauthorized: Bool { status == 401 }
}

public enum FaxClientError: Error, LocalizedError, Sendable, Equatable {
    case unreachable(String)
    case invalidResponse
    public var errorDescription: String? {
        switch self {
        case .unreachable(let m): "Server nicht erreichbar: \(m)"
        case .invalidResponse: "Ungültige Antwort des Servers"
        }
    }
}

public struct JobFilter: Sendable {
    public var states: [JobState] = []
    public var to: String?
    public var tag: String?
    public var since: Date?
    public var limit = 50
    public var offset = 0
    public init() {}
}

public struct UploadFile: Sendable {
    public var name: String
    public var data: Data
    public var contentType: String
    public init(name: String, data: Data, contentType: String = "application/octet-stream") {
        self.name = name; self.data = data; self.contentType = contentType
    }
}

public enum JobFileKind: String, Sendable { case archive, report, prepared }

/// Client für die MyFax-API. Alle Apple-Clients (Menüleiste, "Mein Fax", Intents, Druckpfad)
/// sprechen über diesen Typ mit dem Server.
public struct FaxClient: Sendable {
    public let baseURL: URL
    public let token: String?
    let session: URLSession

    public init(baseURL: URL, token: String?, session: URLSession = .shared) {
        self.baseURL = baseURL; self.token = token; self.session = session
    }

    public init(context: ServerContext, session: URLSession = .shared) {
        self.init(baseURL: context.server, token: context.token, session: session)
    }

    // MARK: Grundlagen

    func makeRequest(_ method: String, _ path: String, query: [URLQueryItem] = [],
                     timeout: TimeInterval = 30) -> URLRequest {
        var comps = URLComponents(url: baseURL.appending(path: path), resolvingAgainstBaseURL: false)!
        if !query.isEmpty { comps.queryItems = query }
        var req = URLRequest(url: comps.url!, timeoutInterval: timeout)
        req.httpMethod = method
        if let token { req.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization") }
        return req
    }

    func perform(_ req: URLRequest) async throws -> Data {
        let data: Data, resp: URLResponse
        do { (data, resp) = try await session.data(for: req) }
        catch let e as URLError { throw FaxClientError.unreachable(e.localizedDescription) }
        guard let http = resp as? HTTPURLResponse else { throw FaxClientError.invalidResponse }
        guard (200..<300).contains(http.statusCode) else {
            throw APIError(status: http.statusCode, message: Self.errorMessage(from: data))
        }
        return data
    }

    static func errorMessage(from data: Data) -> String {
        guard let obj = try? JSONDecoder().decode([String: JSONValue].self, from: data) else {
            return String(decoding: data.prefix(300), as: UTF8.self)
        }
        if let m = obj["error"]?.string { return m }
        if let d = obj["detail"] {
            if let s = d.string { return s }
            if let enc = try? JSONEncoder().encode(d) { return String(decoding: enc, as: UTF8.self) }
        }
        return "Fehler"
    }

    func get<T: Decodable>(_ path: String, query: [URLQueryItem] = [], as: T.Type = T.self) async throws -> T {
        try JSONDecoder().decode(T.self, from: await perform(makeRequest("GET", path, query: query)))
    }

    func post<T: Decodable>(_ path: String, query: [URLQueryItem] = [], as: T.Type = T.self) async throws -> T {
        try JSONDecoder().decode(T.self, from: await perform(makeRequest("POST", path, query: query)))
    }

    // MARK: System

    public func health() async throws -> Health { try await get("/v1/health") }
    public func lines() async throws -> [Line] { try await get("/v1/lines") }
    public func inboxes() async throws -> [InboxStatus] { try await get("/v1/inboxes") }
    public func doctor() async throws -> DoctorReport { try await get("/v1/doctor") }

    // MARK: Aufträge

    public func jobs(_ filter: JobFilter = JobFilter()) async throws -> [Job] {
        var q = [URLQueryItem(name: "limit", value: String(filter.limit)),
                 URLQueryItem(name: "offset", value: String(filter.offset))]
        if !filter.states.isEmpty {
            q.append(URLQueryItem(name: "state", value: filter.states.map(\.rawValue).joined(separator: ",")))
        }
        if let to = filter.to { q.append(URLQueryItem(name: "to", value: to)) }
        if let tag = filter.tag { q.append(URLQueryItem(name: "tag", value: tag)) }
        if let since = filter.since { q.append(URLQueryItem(name: "since", value: String(since.timeIntervalSince1970))) }
        return try await get("/v1/jobs", query: q)
    }

    public func job(_ id: String) async throws -> Job { try await get("/v1/jobs/\(id)") }

    /// Sendet einen Auftrag. Mit `spec.dryRun == true` kommt ein Probelauf zurück.
    public func submit(_ spec: JobSpec, files: [UploadFile] = []) async throws -> SubmitResult {
        var body = MultipartBody()
        body.field("spec", String(decoding: try JSONEncoder().encode(spec), as: UTF8.self))
        for f in files { body.file("files", filename: f.name, contentType: f.contentType, f.data) }
        body.finish()
        var req = makeRequest("POST", "/v1/jobs", timeout: 120)
        req.setValue(body.contentType, forHTTPHeaderField: "Content-Type")
        req.httpBody = body.data
        let data = try await perform(req)
        struct Probe: Decodable { let state: String }
        let dec = JSONDecoder()
        if try dec.decode(Probe.self, from: data).state == "dry_run" {
            return .dryRun(try dec.decode(DryRun.self, from: data))
        }
        return .job(try dec.decode(Job.self, from: data))
    }

    public func hold(_ id: String) async throws -> Job { try await post("/v1/jobs/\(id)/hold") }
    public func release(_ id: String) async throws -> Job { try await post("/v1/jobs/\(id)/release") }
    public func cancel(_ id: String) async throws -> Job { try await post("/v1/jobs/\(id)/cancel") }

    public func resubmit(_ id: String, force: Bool = false) async throws -> Job {
        try await post("/v1/jobs/\(id)/resubmit", query: [URLQueryItem(name: "force", value: force ? "true" : "false")])
    }

    public func file(_ id: String, kind: JobFileKind = .archive) async throws -> Data {
        try await perform(makeRequest("GET", "/v1/jobs/\(id)/files/\(kind.rawValue)", timeout: 120))
    }

    // MARK: Stammdaten

    public func profiles() async throws -> [Profile] { try await get("/v1/profiles") }
    public func profile(_ name: String) async throws -> Profile { try await get("/v1/profiles/\(name)") }

    public func save(profile: Profile) async throws -> Profile {
        var req = makeRequest("PUT", "/v1/profiles/\(profile.name)")
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.httpBody = try JSONEncoder().encode(profile)
        return try JSONDecoder().decode(Profile.self, from: try await perform(req))
    }

    // MARK: Empfang

    public func received(unreadOnly: Bool = false, limit: Int = 50) async throws -> [ReceivedFax] {
        var q = [URLQueryItem(name: "limit", value: String(limit))]
        if unreadOnly { q.append(URLQueryItem(name: "ack", value: "false")) }
        return try await get("/v1/received", query: q)
    }

    public func receivedFile(_ id: String) async throws -> Data {
        try await perform(makeRequest("GET", "/v1/received/\(id)/file", timeout: 120))
    }

    public func acknowledge(_ id: String, _ ack: Bool = true) async throws -> ReceivedFax {
        try await post("/v1/received/\(id)/ack", query: [URLQueryItem(name: "ack", value: ack ? "true" : "false")])
    }

    // MARK: Ereignisse

    public func events(since: Int = 0, jobID: String? = nil, limit: Int = 500) async throws -> [FaxEvent] {
        var q = [URLQueryItem(name: "since", value: String(since)), URLQueryItem(name: "limit", value: String(limit))]
        if let jobID { q.append(URLQueryItem(name: "job_id", value: jobID)) }
        return try await get("/v1/events", query: q)
    }

    /// Live-Strom der Ereignisse (Server-Sent Events). Mit `since` werden zuerst verpasste
    /// Ereignisse nachgeliefert. Der Strom endet bei Abbruch der Task oder des Servers.
    public func eventStream(since: Int? = nil) -> AsyncThrowingStream<FaxEvent, Error> {
        let session = self.session
        var q: [URLQueryItem] = []
        if let since { q.append(URLQueryItem(name: "since", value: String(since))) }
        let req = makeRequest("GET", "/v1/events/stream", query: q, timeout: 60)
        return AsyncThrowingStream { continuation in
            let task = Task {
                do {
                    let (bytes, resp): (URLSession.AsyncBytes, URLResponse)
                    do { (bytes, resp) = try await session.bytes(for: req) }
                    catch let e as URLError { throw FaxClientError.unreachable(e.localizedDescription) }
                    guard let http = resp as? HTTPURLResponse else { throw FaxClientError.invalidResponse }
                    guard (200..<300).contains(http.statusCode) else {
                        throw APIError(status: http.statusCode, message: "Ereignisstrom abgelehnt")
                    }
                    var splitter = LineSplitter()
                    var parser = SSEParser()
                    let decoder = JSONDecoder()
                    for try await byte in bytes {
                        guard let line = splitter.feed(byte) else { continue }
                        if let msg = parser.feed(line), let ev = try? decoder.decode(FaxEvent.self, from: Data(msg.data.utf8)) {
                            continuation.yield(ev)
                        }
                    }
                    continuation.finish()
                } catch {
                    continuation.finish(throwing: error)
                }
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }
}
