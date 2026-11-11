import AppIntents
import AppKit
import Foundation
import MeinFaxKit
import UniformTypeIdentifiers

// Kurzbefehle, Siri und Spotlight. Regel wie bei meinfax://, CLI und MCP: nichts geht ohne ausdrückliche Bestätigung hinaus.
//  * „Fax vorbereiten“ öffnet nur die Maske (gesendet wird dort per Knopfdruck).
//  * „Fax senden“ legt den Auftrag angehalten an, fragt mit Empfänger und Seitenzahl nach und gibt erst nach „Ja“ frei.
//    Wird die Rückfrage abgelehnt oder ist sie nicht möglich (z. B. im Hintergrund), wird der Auftrag verworfen.
//  * Aktenzeichen und Betreff werden nie ergänzt oder gemerkt.

enum IntentFailure: Error, CustomLocalizedStringResourceConvertible {
    case message(String)
    var localizedStringResource: LocalizedStringResource {
        switch self { case .message(let m): "\(m)" }
    }
}

enum IntentClient {
    static func make() throws -> FaxClient {
        do { return try makeFaxClient() } catch { throw describe(error) }
    }
    static func describe(_ error: Error) -> IntentFailure {
        .message((error as? LocalizedError)?.errorDescription ?? error.localizedDescription)
    }
}

// MARK: - Status

struct FaxStatusIntent: AppIntent {
    static let title: LocalizedStringResource = "Faxstatus abfragen"
    static let description = IntentDescription("Zeigt, ob der Faxserver erreichbar ist, wie viele Faxe warten und wie viele ungelesen sind.")

    func perform() async throws -> some IntentResult & ReturnsValue<String> & ProvidesDialog {
        let client = try IntentClient.make()
        do {
            let text = try await FaxActions.statusText(client)
            return .result(value: text, dialog: IntentDialog(stringLiteral: text))
        } catch {
            throw IntentClient.describe(error)
        }
    }
}

struct UnreadFaxesIntent: AppIntent {
    static let title: LocalizedStringResource = "Ungelesene Faxe zählen"
    static let description = IntentDescription("Gibt die Zahl der ungelesenen empfangenen Faxe zurück.")

    func perform() async throws -> some IntentResult & ReturnsValue<Int> & ProvidesDialog {
        let client = try IntentClient.make()
        do {
            let n = try await FaxActions.unreadCount(client)
            return .result(value: n, dialog: IntentDialog(stringLiteral: n == 0 ? "Keine ungelesenen Faxe." : "\(n) ungelesene Faxe."))
        } catch {
            throw IntentClient.describe(error)
        }
    }
}

// MARK: - Vorbereiten (nur Maske öffnen)

struct PrepareFaxIntent: AppIntent {
    static let title: LocalizedStringResource = "Fax vorbereiten"
    static let description = IntentDescription("Öffnet Mein Fax mit vorbelegter Maske. Gesendet wird erst in der App.")
    static let openAppWhenRun = true

    @Parameter(title: "Faxnummer") var number: String?
    @Parameter(title: "Betreff") var subject: String?
    @Parameter(title: "Aktenzeichen") var reference: String?
    @Parameter(title: "Dokument", supportedContentTypes: [.pdf, .image, .plainText]) var file: IntentFile?

    static var parameterSummary: some ParameterSummary {
        Summary("Fax an \(\.$number) vorbereiten") { \.$subject; \.$reference; \.$file }
    }

    @MainActor
    func perform() async throws -> some IntentResult {
        var target: URL?
        if let file {
            let dir = FileManager.default.temporaryDirectory.appending(path: "MeinFaxIntent-\(UUID().uuidString.prefix(8))")
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            target = dir.appending(path: file.filename)
            try file.data.write(to: target!)
        }
        FaxActions.prepare(number: number, subject: subject, reference: reference, fileURL: target)
        return .result()
    }
}

// MARK: - Senden (mit Rückfrage)

struct SendFaxIntent: AppIntent {
    static let title: LocalizedStringResource = "Fax senden"
    static let description = IntentDescription("Sendet ein Dokument per Fax, nachdem Sie Empfänger und Seitenzahl bestätigt haben.")

    @Parameter(title: "Dokument", supportedContentTypes: [.pdf, .image, .plainText]) var file: IntentFile
    @Parameter(title: "Faxnummer") var number: String
    @Parameter(title: "Betreff") var subject: String?
    @Parameter(title: "Aktenzeichen") var reference: String?

    static var parameterSummary: some ParameterSummary {
        Summary("\(\.$file) an \(\.$number) faxen") { \.$subject; \.$reference }
    }

    func perform() async throws -> some IntentResult & ProvidesDialog {
        let client = try IntentClient.make()
        let mime = file.type?.preferredMIMEType ?? "application/octet-stream"
        let job: Job
        do {
            job = try await FaxActions.submitHeld(client, number: number, subject: subject, reference: reference,
                                                  filename: file.filename, data: file.data, contentType: mime)
        } catch { throw IntentClient.describe(error) }

        do {
            try await requestConfirmation(actionName: .send, dialog: IntentDialog(stringLiteral: FaxActions.confirmationText(job)))
            _ = try await client.release(job.id)
        } catch {
            _ = try? await client.cancel(job.id)             // abgelehnt oder keine Rückfrage möglich: nichts bleibt liegen
            throw IntentClient.describe(error)
        }
        return .result(dialog: IntentDialog(stringLiteral: "Fax an \(job.to) ist in der Warteschlange. Den Verlauf sehen Sie im Versandprotokoll."))
    }
}

// MARK: - Shortcuts

struct MeinFaxShortcuts: AppShortcutsProvider {
    static var appShortcuts: [AppShortcut] {
        AppShortcut(intent: FaxStatusIntent(), phrases: ["Faxstatus in \(.applicationName)", "Wie steht es um \(.applicationName)"],
                    shortTitle: "Faxstatus", systemImageName: "printer.fill")
        AppShortcut(intent: UnreadFaxesIntent(), phrases: ["Ungelesene Faxe in \(.applicationName)"],
                    shortTitle: "Ungelesene Faxe", systemImageName: "tray.full")
        AppShortcut(intent: PrepareFaxIntent(), phrases: ["Fax vorbereiten mit \(.applicationName)"],
                    shortTitle: "Fax vorbereiten", systemImageName: "square.and.pencil")
    }
}
