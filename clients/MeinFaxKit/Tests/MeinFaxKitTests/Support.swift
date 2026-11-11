import Foundation
@testable import MeinFaxKit

func fixtureData(_ name: String, ext: String = "json") throws -> Data {
    guard let url = Bundle.module.url(forResource: name, withExtension: ext, subdirectory: "Fixtures") else {
        throw CocoaError(.fileNoSuchFile)
    }
    return try Data(contentsOf: url)
}

func fixture<T: Decodable>(_ name: String, as: T.Type = T.self) throws -> T {
    try JSONDecoder().decode(T.self, from: fixtureData(name))
}

/// Ersetzt das Netz: die Tests prüfen Anfragen und liefern Fixtures zurück.
final class StubProtocol: URLProtocol, @unchecked Sendable {
    struct Recorded { var method: String; var url: URL; var headers: [String: String]; var body: Data }
    nonisolated(unsafe) static var handler: (@Sendable (URLRequest) -> (Int, Data, [String: String]))?
    nonisolated(unsafe) static var recorded: [Recorded] = []
    private static let lock = NSLock()

    static func reset() { lock.withLock { handler = nil; recorded = [] } }
    static func stub(status: Int = 200, body: Data, headers: [String: String] = [:]) {
        lock.withLock { handler = { _ in (status, body, headers) } }
    }
    static func stub(route: @escaping @Sendable (URLRequest) -> (Int, Data, [String: String])) {
        lock.withLock { handler = route }
    }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        var body = request.httpBody ?? Data()
        if body.isEmpty, let stream = request.httpBodyStream {
            stream.open()
            var buf = [UInt8](repeating: 0, count: 4096)
            while stream.hasBytesAvailable {
                let n = stream.read(&buf, maxLength: buf.count)
                if n <= 0 { break }
                body.append(buf, count: n)
            }
            stream.close()
        }
        let rec = Recorded(method: request.httpMethod ?? "", url: request.url!,
                           headers: request.allHTTPHeaderFields ?? [:], body: body)
        let route = Self.lock.withLock { () -> (@Sendable (URLRequest) -> (Int, Data, [String: String]))? in
            Self.recorded.append(rec)
            return Self.handler
        }
        guard let route else {
            client?.urlProtocol(self, didFailWithError: URLError(.cannotConnectToHost))
            return
        }
        let (status, data, headers) = route(request)
        let resp = HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: "HTTP/1.1", headerFields: headers)!
        client?.urlProtocol(self, didReceive: resp, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: data)
        client?.urlProtocolDidFinishLoading(self)
    }

    override func stopLoading() {}

    static func makeSession() -> URLSession {
        let cfg = URLSessionConfiguration.ephemeral
        cfg.protocolClasses = [StubProtocol.self]
        return URLSession(configuration: cfg)
    }
}

func makeClient(token: String? = "geheim") -> FaxClient {
    FaxClient(baseURL: URL(string: "http://fax.test:8765")!, token: token, session: StubProtocol.makeSession())
}
