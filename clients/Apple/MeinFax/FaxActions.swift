import AppKit
import Foundation
import MeinFaxKit

/// Gemeinsame Aktionen für Kurzbefehle (Intents.swift) und AppleScript (Scripting.swift).
enum FaxActions {
    /// Öffnet die Sendemaske vorbelegt. Sendet nie.
    @MainActor
    static func prepare(number: String?, subject: String?, reference: String?, fileURL: URL?) {
        var items: [URLQueryItem] = []
        if let number, !number.isEmpty { items.append(.init(name: "to", value: number)) }
        if let subject, !subject.isEmpty { items.append(.init(name: "subject", value: subject)) }
        if let reference, !reference.isEmpty { items.append(.init(name: "ref", value: reference)) }
        var comps = URLComponents(); comps.scheme = "meinfax"; comps.host = "new"
        comps.queryItems = items.isEmpty ? nil : items
        if let url = comps.url { NSWorkspace.shared.open(url) }
        if let fileURL { NSWorkspace.shared.open(fileURL) }
    }

    static func statusText(_ client: FaxClient) async throws -> String {
        _ = try await client.health()
        let waiting = try await client.jobs({ var f = JobFilter(); f.states = [.queued]; return f }()).count
        let unread = try await client.received(unreadOnly: true, limit: 100).count
        return "Faxserver erreichbar. \(waiting) wartend, \(unread) ungelesen."
    }

    static func unreadCount(_ client: FaxClient) async throws -> Int {
        try await client.received(unreadOnly: true, limit: 100).count
    }

    /// Legt den Auftrag angehalten an. Freigabe erst nach Rückfrage (`release`).
    static func submitHeld(_ client: FaxClient, number: String, subject: String?, reference: String?,
                           filename: String, data: Data, contentType: String) async throws -> Job {
        var spec = JobSpec(to: number)
        spec.hold = true
        spec.title = filename
        if let subject, !subject.isEmpty { spec.cover.subject = subject }
        if let reference, !reference.isEmpty { spec.cover.ref = reference }
        guard case .job(let job) = try await client.submit(spec, files: [UploadFile(name: filename, data: data, contentType: contentType)]) else {
            throw FaxActionError.message("Unerwartete Antwort des Servers.")
        }
        return job
    }

    static func confirmationText(_ job: Job) -> String {
        let pages = job.pages.map { "\($0) \($0 == 1 ? "Seite" : "Seiten")" } ?? "unbekannte Seitenzahl"
        return "Fax an \(job.to) senden (\(pages))?"
    }
}

enum FaxActionError: Error, LocalizedError {
    case noServer, message(String), declined
    var errorDescription: String? {
        switch self {
        case .noServer: "Kein Faxserver eingerichtet. Öffnen Sie Mein Fax und tragen Sie den Server in den Einstellungen ein."
        case .message(let m): m
        case .declined: "Der Versand wurde nicht bestätigt."
        }
    }
}

func makeFaxClient() throws -> FaxClient {
    let env = ProcessInfo.processInfo.environment
    if let s = env["MEINFAX_SERVER"], let url = URL(string: s) { return FaxClient(baseURL: url, token: env["MEINFAX_TOKEN"]) }
    guard let ctx = try? KeychainContextStore().current() else { throw FaxActionError.noServer }
    return FaxClient(context: ctx)
}
