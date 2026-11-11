import Foundation
import Testing
@testable import MeinFaxKit

@Suite struct SendDraftTests {
    func draft(_ edit: (inout SendDraft) -> Void = { _ in }) -> SendDraft {
        var d = SendDraft(); d.recipients = ["040 123456"]; d.fileCount = 1; edit(&d); return d
    }

    @Test func validatesTheBasics() {
        #expect(draft().issues().isEmpty)
        #expect(draft { $0.recipients = [] }.issues() == [.noRecipient])
        #expect(draft { $0.recipients = ["abc"] }.issues() == [.invalidNumber("abc")])
        #expect(draft { $0.recipients = ["12"] }.issues() == [.invalidNumber("12")])
        #expect(draft { $0.fileCount = 0 }.issues() == [.noContent])
        #expect(draft { $0.fileCount = 0; $0.text = "Hallo" }.issues().isEmpty)
        #expect(draft { $0.altNumbers = ["x"] }.issues() == [.invalidNumber("x")])
        #expect(SendDraft.isPlausibleNumber("+49 (40) 123-456") && !SendDraft.isPlausibleNumber("040+123"))
        #expect(draft { $0.schedule.windowEnabled = true; $0.schedule.windowEndMinutes = $0.schedule.windowStartMinutes }.issues() == [.windowHasNoLength])
        #expect(draft { $0.notify.webhookURL = "ftp://x" }.issues() == [.invalidWebhook("ftp://x")])
        #expect(draft { $0.notify.webhookURL = "https://hook.example/x" }.issues().isEmpty)
    }

    @Test func rejectsExpiryBeforeSend() {
        let now = Date()
        #expect(draft { $0.schedule.sendAt = now.addingTimeInterval(3600); $0.schedule.notAfter = now.addingTimeInterval(60) }.issues() == [.notAfterBeforeSend])
        #expect(draft { $0.schedule.notAfter = now.addingTimeInterval(-5) }.issues() == [.notAfterBeforeSend])
    }

    @Test func buildsOneSpecPerRecipientWithServerFields() throws {
        let tz = TimeZone(identifier: "Europe/Berlin")!
        let sendAt = ISO8601DateFormatter().date(from: "2026-11-12T05:00:00Z")!         // 06:00 Berlin
        var d = draft {
            $0.recipients = ["040 111", "+49 40 222"]; $0.altNumbers = ["040 999"]; $0.title = "Schriftsatz"
            $0.cover.mode = .force; $0.cover.reference = "11 E 5416/26"; $0.cover.attn = "Geschäftsstelle"
            $0.cover.recipientName = "Verwaltungsgericht"; $0.cover.confidential = false
            $0.schedule.sendAt = sendAt; $0.schedule.windowEnabled = true; $0.schedule.hold = true
            $0.retry.extraAttempts = 3; $0.retry.intervalMinutes = 20; $0.retry.retryAfterConnect = true
            $0.notify.webhookURL = "https://h.example/x"; $0.notify.webhookSecret = "s"; $0.notify.hookFile = "log.jsonl"
            $0.delivery.resolution = "standard"; $0.delivery.priority = 2; $0.delivery.report = .separate; $0.delivery.profile = "kanzlei"
        }
        d.fileCount = 2
        let specs = try d.specs(timeZone: tz)
        #expect(specs.map(\.to) == ["040 111", "+49 40 222"])
        let s = specs[0]
        #expect(s.altNumbers == ["040 999"] && s.title == "Schriftsatz" && s.profile == "kanzlei")
        #expect(s.cover.mode == "force" && s.cover.ref == "11 E 5416/26" && s.cover.attn == "Geschäftsstelle"
                && s.cover.toName == "Verwaltungsgericht" && !s.cover.confidential)
        #expect(s.schedule.sendAt == "2026-11-12T06:00:00+01:00")                         // mit Offset, nicht UTC-Zeichen
        #expect(s.schedule.window == "06:00-22:00" && s.hold && s.resolution == "standard" && s.priority == 2)
        #expect(s.report == "separate")
        #expect(s.retry.max == 3 && s.retry.intervalSeconds == 1200 && s.retry.on == [.notConnected, .afterConnect])
        #expect(s.notify.map(\.type) == ["url", "file"] && s.notify[0].secret == "s" && s.notify[0].target == "https://h.example/x")
        #expect(specs[1].to == "+49 40 222" && !specs[0].dryRun)
        #expect(try d.specs(dryRun: true).allSatisfy(\.dryRun))
    }

    @Test func defaultsAreTheSafeOnes() throws {
        let s = try draft().specs()[0]
        #expect(s.retry.max == 0 && s.retry.on == [.notConnected])                       // kein Wiederholen nach Verbindung
        #expect(s.cover.mode == "auto" && s.cover.confidential && s.report == "first-page")
        #expect(s.schedule.window == nil && !s.hold && s.notify.isEmpty && s.text == nil)
    }

    @Test func invalidDraftThrowsFirstIssue() {
        #expect(throws: DraftSpecError.invalid(.noRecipient)) { _ = try draft { $0.recipients = [] }.specs() }
    }

    @Test func warnsAboutRiskyChoices() {
        #expect(draft().warnings().isEmpty)
        let w = draft { $0.retry.extraAttempts = 2; $0.retry.retryAfterConnect = true; $0.retry.retryUnknown = true; $0.recipients = ["040111", "040222"] }.warnings()
        #expect(w.count == 3 && w[0].contains("Teilfax") && w[1].contains("doppelt") && w[2].contains("2"))
        #expect(draft { $0.retry.retryAfterConnect = true }.warnings().isEmpty)          // ohne Wiederholungen kein Risiko
    }

    @Test func rememberingIsPerTab() {
        let store = InMemoryDraftStore()
        var d = draft {
            $0.cover.mode = .off; $0.cover.note = "Eilt"; $0.retry.extraAttempts = 5; $0.delivery.priority = 3
        }
        DraftMemory.persist(d, remembered: [.cover, .retry], to: store)
        #expect(store.keys == ["meinfax.draft.cover", "meinfax.draft.retry"])             // delivery nicht gemerkt
        let (loaded, flags) = DraftMemory.load(from: store)
        #expect(flags == [.cover, .retry])
        #expect(loaded.cover.mode == .off && loaded.cover.note == "Eilt" && loaded.retry.extraAttempts == 5)
        #expect(loaded.delivery.priority == 0)                                           // Werkseinstellung
        // Häkchen entfernt -> gemerkter Wert verschwindet
        d.cover.mode = .force
        DraftMemory.persist(d, remembered: [.retry], to: store)
        let (after, flags2) = DraftMemory.load(from: store)
        #expect(flags2 == [.retry] && after.cover.mode == .auto)
    }

    @Test func neverRemembersCaseSpecificOrSecretValues() throws {
        let store = InMemoryDraftStore()
        var d = draft()
        d.cover.reference = "11 E 5416/26"; d.cover.subject = "Antrag"; d.cover.attn = "Frau X"; d.cover.recipientName = "VG"; d.cover.note = "bleibt"
        d.schedule.sendAt = Date().addingTimeInterval(3600); d.schedule.windowEnabled = true
        d.notify.webhookURL = "https://h.example"; d.notify.webhookSecret = "geheim"
        DraftMemory.persist(d, remembered: Set(DraftTab.allCases), to: store)
        let raw = try #require(store.keys.compactMap { store.data(forKey: $0) }.map { String(decoding: $0, as: UTF8.self) }.joined(separator: "\n") as String?)
        #expect(!raw.contains("11 E 5416/26") && !raw.contains("Antrag") && !raw.contains("Frau X") && !raw.contains("geheim"))
        let (loaded, _) = DraftMemory.load(from: store)
        #expect(loaded.cover.reference == "" && loaded.cover.subject == "" && loaded.cover.note == "bleibt")
        #expect(loaded.schedule.sendAt == nil && loaded.schedule.windowEnabled)           // Sendefenster ja, Zeitpunkt nein
        #expect(loaded.notify.webhookURL == "https://h.example" && loaded.notify.webhookSecret == "")
    }

    @Test func corruptMemoryFallsBackToDefaults() {
        let store = InMemoryDraftStore()
        store.set(Data("kein json".utf8), forKey: "meinfax.draft.cover")
        let (d, flags) = DraftMemory.load(from: store)
        #expect(d.cover == CoverOptions() && flags.isEmpty)
    }
}
