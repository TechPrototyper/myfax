import Foundation
import Security

/// Ein Server, mit dem die Clients sprechen (lokal oder entfernt) -- wie ein kubectl-Kontext.
public struct ServerContext: Codable, Sendable, Equatable, Identifiable {
    public var name: String
    public var server: URL
    public var token: String?
    public var id: String { name }

    public init(name: String, server: URL, token: String? = nil) {
        self.name = name; self.server = server; self.token = token
    }

    public static func local(token: String? = nil) -> ServerContext {
        ServerContext(name: "local", server: URL(string: "http://127.0.0.1:8765")!, token: token)
    }
}

public protocol ContextStore: Sendable {
    func contexts() throws -> [ServerContext]
    func save(_ context: ServerContext) throws
    func remove(name: String) throws
    func currentName() throws -> String?
    func setCurrent(name: String) throws
}

public extension ContextStore {
    func current() throws -> ServerContext? {
        let all = try contexts()
        if let name = try currentName(), let c = all.first(where: { $0.name == name }) { return c }
        return all.first
    }
}

public enum ContextStoreError: Error, Equatable { case unknownContext(String), keychain(Int32) }

private struct StoredState: Codable { var contexts: [ServerContext] = []; var current: String? }

/// Für Tests und Vorschauen.
public final class InMemoryContextStore: ContextStore, @unchecked Sendable {
    private let lock = NSLock()
    private var state = StoredState()
    public init() {}

    public func contexts() throws -> [ServerContext] { lock.withLock { state.contexts } }
    public func save(_ c: ServerContext) throws {
        lock.withLock {
            if let i = state.contexts.firstIndex(where: { $0.name == c.name }) { state.contexts[i] = c }
            else { state.contexts.append(c) }
            if state.current == nil { state.current = c.name }
        }
    }
    public func remove(name: String) throws {
        lock.withLock {
            state.contexts.removeAll { $0.name == name }
            if state.current == name { state.current = state.contexts.first?.name }
        }
    }
    public func currentName() throws -> String? { lock.withLock { state.current } }
    public func setCurrent(name: String) throws {
        try lock.withLock {
            guard state.contexts.contains(where: { $0.name == name }) else { throw ContextStoreError.unknownContext(name) }
            state.current = name
        }
    }
}

/// Speichert Kontexte samt Token im Schlüsselbund (ein Eintrag). NICHT automatisiert getestet:
/// Schlüsselbundzugriff aus `swift test` ist unzuverlässig; vor Verwendung in der App prüfen.
public final class KeychainContextStore: ContextStore, @unchecked Sendable {
    private let service: String
    private let account = "contexts"
    private let lock = NSLock()

    public init(service: String = "MeinFax") { self.service = service }

    private var query: [String: Any] {
        [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service,
         kSecAttrAccount as String: account]
    }

    private func load() throws -> StoredState {
        var q = query
        q[kSecReturnData as String] = true
        q[kSecMatchLimit as String] = kSecMatchLimitOne
        var out: AnyObject?
        let status = SecItemCopyMatching(q as CFDictionary, &out)
        if status == errSecItemNotFound { return StoredState() }
        guard status == errSecSuccess, let data = out as? Data else { throw ContextStoreError.keychain(status) }
        return try JSONDecoder().decode(StoredState.self, from: data)
    }

    private func store(_ state: StoredState) throws {
        let data = try JSONEncoder().encode(state)
        let status = SecItemUpdate(query as CFDictionary, [kSecValueData as String: data] as CFDictionary)
        if status == errSecItemNotFound {
            var add = query
            add[kSecValueData as String] = data
            add[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlock
            let s = SecItemAdd(add as CFDictionary, nil)
            guard s == errSecSuccess else { throw ContextStoreError.keychain(s) }
        } else if status != errSecSuccess {
            throw ContextStoreError.keychain(status)
        }
    }

    public func contexts() throws -> [ServerContext] { try lock.withLock { try load().contexts } }
    public func save(_ c: ServerContext) throws {
        try lock.withLock {
            var s = try load()
            if let i = s.contexts.firstIndex(where: { $0.name == c.name }) { s.contexts[i] = c } else { s.contexts.append(c) }
            if s.current == nil { s.current = c.name }
            try store(s)
        }
    }
    public func remove(name: String) throws {
        try lock.withLock {
            var s = try load()
            s.contexts.removeAll { $0.name == name }
            if s.current == name { s.current = s.contexts.first?.name }
            try store(s)
        }
    }
    public func currentName() throws -> String? { try lock.withLock { try load().current } }
    public func setCurrent(name: String) throws {
        try lock.withLock {
            var s = try load()
            guard s.contexts.contains(where: { $0.name == name }) else { throw ContextStoreError.unknownContext(name) }
            s.current = name
            try store(s)
        }
    }
}
