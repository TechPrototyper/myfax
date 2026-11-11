import Foundation

/// Ein simulierter Server je Test (eigener Hostname): Tests stören sich auch bei Parallellauf nicht.
final class StubServer: @unchecked Sendable {
    nonisolated(unsafe) private static var registry: [String: StubServer] = [:]
    private static let registryLock = NSLock()

    let host = "fax-" + UUID().uuidString.prefix(8).lowercased() + ".test"
    private let lock = NSLock()
    private var _routes: [String: (Int, Data)]
    private var _paths: [String] = []
    private var _bodies: [Data] = []

    init(routes: [String: (Int, Data)] = [:]) {
        _routes = routes
        Self.registryLock.withLock { Self.registry[host] = self }
    }

    var routes: [String: (Int, Data)] {
        get { lock.withLock { _routes } }
        set { lock.withLock { _routes = newValue } }
    }
    var paths: [String] { lock.withLock { _paths } }
    var bodies: [Data] { lock.withLock { _bodies } }
    var url: URL { URL(string: "http://\(host)")! }

    func session() -> URLSession {
        let cfg = URLSessionConfiguration.ephemeral
        cfg.protocolClasses = [RouteStub.self]
        return URLSession(configuration: cfg)
    }

    fileprivate func record(path: String, body: Data) -> (Int, Data)? {
        lock.withLock { _paths.append(path); _bodies.append(body); return _routes[path] }
    }

    static func lookup(_ host: String) -> StubServer? { registryLock.withLock { registry[host] } }
}

final class RouteStub: URLProtocol, @unchecked Sendable {
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        var body = request.httpBody ?? Data()
        if body.isEmpty, let stream = request.httpBodyStream {
            stream.open()
            var buf = [UInt8](repeating: 0, count: 8192)
            while stream.hasBytesAvailable { let n = stream.read(&buf, maxLength: buf.count); if n <= 0 { break }; body.append(buf, count: n) }
            stream.close()
        }
        guard let host = request.url?.host, let server = StubServer.lookup(host),
              let (status, data) = server.record(path: request.url!.path, body: body) else {
            client?.urlProtocol(self, didFailWithError: URLError(.cannotConnectToHost)); return
        }
        client?.urlProtocol(self, didReceive: HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: nil, headerFields: nil)!,
                            cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: data)
        client?.urlProtocolDidFinishLoading(self)
    }
    override func stopLoading() {}
}
