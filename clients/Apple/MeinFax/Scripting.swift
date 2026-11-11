import AppKit
import Foundation
import MeinFaxKit
import UniformTypeIdentifiers

// AppleScript (siehe MeinFax.sdef). Regeln wie überall: Vorbereiten öffnet nur die Maske; Senden verlangt einen Dialog
// mit Empfänger und Seitenzahl (Standardknopf „Abbrechen“); Aktenzeichen und Betreff werden nie ergänzt.

/// Führt eine asynchrone Aufgabe aus und liefert ihr Ergebnis an den wartenden Skriptbefehl zurück.
/// NSScriptCommand ist nicht Sendable; Zugriffe laufen ausschließlich auf dem Hauptthread.
private struct CommandBox: @unchecked Sendable { let command: NSScriptCommand }
private struct ResultBox: @unchecked Sendable { let value: Any? }

private func finish(_ command: NSScriptCommand, _ work: @escaping @Sendable () async throws -> Any?) -> Any? {
    command.suspendExecution()
    let box = CommandBox(command: command)
    Task {
        do {
            let result = ResultBox(value: try await work())
            await MainActor.run { box.command.resumeExecution(withResult: result.value) }
        } catch {
            let text = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
            await MainActor.run {
                box.command.scriptErrorNumber = -1700
                box.command.scriptErrorString = text
                box.command.resumeExecution(withResult: nil)
            }
        }
    }
    return nil
}

@objc(MFPrepareFaxCommand)
final class PrepareFaxCommand: NSScriptCommand {
    override func performDefaultImplementation() -> Any? {
        let args = evaluatedArguments ?? [:]
        let number = directParameter as? String
        let subject = args["subject"] as? String
        let reference = args["reference"] as? String
        let file = args["document"] as? URL
        MainActor.assumeIsolated { FaxActions.prepare(number: number, subject: subject, reference: reference, fileURL: file) }
        return nil
    }
}

@objc(MFStatusCommand)
final class StatusCommand: NSScriptCommand {
    override func performDefaultImplementation() -> Any? {
        finish(self) { try await FaxActions.statusText(try makeFaxClient()) }
    }
}

@objc(MFUnreadCommand)
final class UnreadCommand: NSScriptCommand {
    override func performDefaultImplementation() -> Any? {
        finish(self) { try await FaxActions.unreadCount(try makeFaxClient()) }
    }
}

@objc(MFSendFaxCommand)
final class SendFaxCommand: NSScriptCommand {
    override func performDefaultImplementation() -> Any? {
        let args = evaluatedArguments ?? [:]
        guard let number = directParameter as? String, !number.isEmpty, let file = args["document"] as? URL else {
            scriptErrorNumber = -1701; scriptErrorString = "Faxnummer und Datei sind erforderlich."; return nil
        }
        let subject = args["subject"] as? String
        let reference = args["reference"] as? String
        return finish(self) {
            let client = try makeFaxClient()
            let data = try Data(contentsOf: file)
            let mime = UTType(filenameExtension: file.pathExtension)?.preferredMIMEType ?? "application/octet-stream"
            let job = try await FaxActions.submitHeld(client, number: number, subject: subject, reference: reference,
                                                      filename: file.lastPathComponent, data: data, contentType: mime)
            let approved = await MainActor.run { () -> Bool in
                let alert = NSAlert()
                alert.messageText = FaxActions.confirmationText(job)
                alert.informativeText = "Datei: \(file.lastPathComponent)"
                alert.addButton(withTitle: "Abbrechen")
                alert.addButton(withTitle: "Senden")
                alert.buttons.first?.keyEquivalent = "\r"          // Standardknopf: Abbrechen
                alert.buttons.last?.keyEquivalent = ""
                NSApp.activate(ignoringOtherApps: true)
                return alert.runModal() == .alertSecondButtonReturn
            }
            guard approved else {
                _ = try? await client.cancel(job.id)
                throw FaxActionError.declined
            }
            _ = try await client.release(job.id)
            return job.id
        }
    }
}
