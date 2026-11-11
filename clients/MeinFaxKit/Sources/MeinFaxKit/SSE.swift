import Foundation

/// Eine fertig zusammengesetzte Server-Sent-Events-Nachricht.
public struct SSEMessage: Sendable, Equatable {
    public var event: String?
    public var data: String
    public var id: String?
}

/// Zerlegt SSE-Zeilen in Nachrichten. Eine Leerzeile schließt eine Nachricht ab;
/// Kommentarzeilen (": keepalive") werden ignoriert.
public struct SSEParser: Sendable {
    private var dataLines: [String] = []
    private var event: String?
    private var id: String?
    public init() {}

    public mutating func feed(_ line: String) -> SSEMessage? {
        if line.isEmpty {
            defer { dataLines = []; event = nil; id = nil }
            guard !dataLines.isEmpty else { return nil }
            return SSEMessage(event: event, data: dataLines.joined(separator: "\n"), id: id)
        }
        if line.hasPrefix(":") { return nil }
        let name: Substring, value: String
        if let colon = line.firstIndex(of: ":") {
            name = line[..<colon]
            var v = line[line.index(after: colon)...]
            if v.first == " " { v = v.dropFirst() }
            value = String(v)
        } else {
            name = Substring(line); value = ""
        }
        switch name {
        case "data": dataLines.append(value)
        case "event": event = value
        case "id": id = value
        default: break
        }
        return nil
    }
}

/// Zeilenzerleger für Bytes. `URLSession.AsyncBytes.lines` verschluckt leere Zeilen und ist für
/// SSE deshalb ungeeignet.
public struct LineSplitter: Sendable {
    private var buffer: [UInt8] = []
    public init() {}

    public mutating func feed(_ byte: UInt8) -> String? {
        if byte == 0x0A {
            if buffer.last == 0x0D { buffer.removeLast() }
            defer { buffer.removeAll(keepingCapacity: true) }
            return String(decoding: buffer, as: UTF8.self)
        }
        buffer.append(byte)
        return nil
    }

    public mutating func feed(_ bytes: [UInt8]) -> [String] {
        bytes.compactMap { feed($0) }
    }
}
