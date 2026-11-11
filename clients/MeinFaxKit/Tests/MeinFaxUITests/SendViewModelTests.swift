import Foundation
import MeinFaxKit
import PDFKit
import Testing
@testable import MeinFaxUI

@MainActor @Suite
struct SendViewModelTests {
    static let job = ModelNetworkTests.job

    func pdf(pages: Int = 2) -> Data {
        let doc = PDFDocument()
        for i in 0..<pages { doc.insert(PDFPage(), at: i) }
        return doc.dataRepresentation()!
    }

    func make(routes: [String: (Int, Data)] = [:], store: DraftDefaultsStore = InMemoryDraftStore()) -> (SendViewModel, StubServer) {
        let server = StubServer(routes: routes)
        let ctxStore = InMemoryContextStore()
        try? ctxStore.save(ServerContext(name: "t", server: server.url, token: "tok"))
        let status = StatusModel(store: ctxStore, session: server.session())
        status.prepare()
        return (SendViewModel(status: status, store: store), server)
    }

    func okRoutes() -> [String: (Int, Data)] {
        ["/v1/jobs": (200, Data(Self.job.utf8)), "/v1/health": (200, Data(#"{"status":"ok","version":"0.1.0","time":1.0}"#.utf8)),
         "/v1/lines": (200, Data("[]".utf8)), "/v1/inboxes": (200, Data("[]".utf8)), "/v1/received": (200, Data("[]".utf8))]
    }

    @Test func parsesRecipients() {
        #expect(SendViewModel.parseRecipients("040 111, 040222;\n  040 333 \n\n,") == ["040 111", "040222", "040 333"])
        #expect(SendViewModel.parseRecipients("  ").isEmpty)
    }

    @Test func issuesFollowTheMask() {
        let (vm, _) = make()
        #expect(vm.issues == [.noRecipient, .noContent] && !vm.canSend)
        vm.recipientsText = "040111"
        vm.add(name: "a.pdf", data: pdf())
        #expect(vm.issues.isEmpty && vm.canSend)
        #expect(vm.files[0].pages == 2)                      // Seitenzahl aus PDFKit
        vm.remove(vm.files[0].id)
        #expect(vm.issues == [.noContent])
    }

    @Test func sendsOneJobPerRecipientWithFilesAndRemembersTabs() async throws {
        let store = InMemoryDraftStore()
        let (vm, server) = make(routes: okRoutes(), store: store)
        vm.recipientsText = "040111, 040222"
        vm.add(name: "Brief.pdf", data: pdf())
        vm.draft.cover.mode = .off; vm.draft.cover.reference = "Az. 1"; vm.draft.retry.extraAttempts = 2
        vm.setRemember(.cover, true)
        await vm.send()
        guard case .sent(let jobs) = vm.phase else { Issue.record("sent erwartet, ist \(vm.phase)"); return }
        #expect(jobs.count == 2)
        #expect(server.paths.filter { $0 == "/v1/jobs" }.count >= 2)
        let body = server.bodies.filter { String(decoding: $0, as: UTF8.self).contains("name=\"spec\"") }
        #expect(body.count == 2 && body.allSatisfy { String(decoding: $0, as: UTF8.self).contains("filename=\"Brief.pdf\"") })
        let texts = body.map { String(decoding: $0, as: UTF8.self) }
        #expect(texts[0].contains("\"to\":\"040111\"") && texts[1].contains("\"to\":\"040222\""))
        #expect(texts[0].contains("\"ref\":\"Az. 1\"") && texts[0].contains("\"max\":2"))
        // nur der markierte Reiter wurde gemerkt, ohne das Aktenzeichen
        #expect(store.keys == ["meinfax.draft.cover"])
        let saved = String(decoding: try #require(store.data(forKey: "meinfax.draft.cover")), as: UTF8.self)
        #expect(saved.contains("\"off\"") && !saved.contains("Az. 1"))
    }

    @Test func invalidMaskDoesNotTouchTheNetwork() async {
        let (vm, server) = make(routes: okRoutes())
        await vm.send()
        #expect(vm.phase == .failed(DraftIssue.noRecipient.description))
        #expect(server.paths.isEmpty)
    }

    @Test func serverErrorIsShownAndKeepsTheInput() async {
        var r = okRoutes(); r["/v1/jobs"] = (422, Data(#"{"error":"Absendernummer fehlt (Profil oder from_number)"}"#.utf8))
        let (vm, _) = make(routes: r)
        vm.recipientsText = "040111"; vm.add(name: "a.pdf", data: pdf())
        await vm.send()
        guard case .failed(let msg) = vm.phase else { Issue.record("failed erwartet"); return }
        #expect(msg.contains("Absendernummer fehlt") && vm.files.count == 1 && vm.recipientsText == "040111")
    }

    @Test func previewUsesDryRunAndDoesNotChangePhase() async {
        let dry = #"{"state":"dry_run","to":"040111","from_number":"040123","transport":"fritzbox","pages":3,"cover_added":true,"pdf_bytes":5000,"fax_bytes_estimate":160000,"would_send_at":1.0,"warnings":["160000 Bytes Faxdaten"]}"#
        let (vm, server) = make(routes: ["/v1/jobs": (200, Data(dry.utf8))])
        vm.recipientsText = "040111"; vm.add(name: "a.pdf", data: pdf())
        await vm.refreshPreview()
        #expect(vm.preview?.pages == 3 && vm.preview?.coverAdded == true && vm.preview?.warnings.count == 1)
        #expect(vm.phase == .editing)
        let sent = String(decoding: server.bodies.last ?? Data(), as: UTF8.self)
        #expect(sent.contains("\"dry_run\":true"))
    }

    @Test func previewFailureIsReportedNotThrown() async {
        let (vm, _) = make(routes: ["/v1/jobs": (422, Data(#"{"error":"Transport \"x\" nicht konfiguriert"}"#.utf8))])
        vm.recipientsText = "040111"; vm.add(name: "a.pdf", data: pdf())
        await vm.refreshPreview()
        #expect(vm.preview == nil && vm.previewError?.contains("nicht konfiguriert") == true)
    }

    @Test func rejectsTooLargeAndUnreadableFiles() async throws {
        let (vm, _) = make()
        let dir = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let big = dir.appending(path: "gross.bin")
        FileManager.default.createFile(atPath: big.path, contents: nil)
        let h = try FileHandle(forWritingTo: big); try h.truncate(atOffset: UInt64(SendViewModel.maxFileBytes + 1)); try h.close()
        let ok = dir.appending(path: "ok.pdf"); try pdf(pages: 1).write(to: ok)
        await vm.addFiles([big, dir.appending(path: "fehlt.pdf"), ok])
        #expect(vm.files.map(\.name) == ["ok.pdf"] && vm.fileProblems.count == 2)
        #expect(vm.fileProblems[0].contains("größer") && vm.fileProblems[1].contains("fehlt.pdf"))
        try? FileManager.default.removeItem(at: dir)
    }

    @Test func resetKeepsRememberedTabsButDropsOneOffValues() {
        let store = InMemoryDraftStore()
        let (vm, _) = make(store: store)
        vm.recipientsText = "040111"; vm.add(name: "a.pdf", data: pdf())
        vm.draft.cover.mode = .force; vm.draft.cover.reference = "Az. 9"; vm.draft.cover.note = "bleibt"
        vm.setRemember(.cover, true)
        vm.reset()
        #expect(vm.files.isEmpty && vm.recipientsText.isEmpty && vm.phase == .editing)
        #expect(vm.draft.cover.mode == .force && vm.draft.cover.note == "bleibt" && vm.draft.cover.reference.isEmpty)
        #expect(vm.remembered == [.cover])
    }

    @Test func unticking_removesRememberedValues() {
        let store = InMemoryDraftStore()
        let (vm, _) = make(store: store)
        vm.draft.retry.extraAttempts = 4
        vm.setRemember(.retry, true)
        #expect(store.keys == ["meinfax.draft.retry"])
        vm.setRemember(.retry, false)
        #expect(store.keys.isEmpty)
    }

    @Test func prefillsFromURLButNeverSends() {
        let (vm, server) = make(routes: okRoutes())
        let ok = vm.apply(url: URL(string: "meinfax://new?to=040%20111,%20040222&title=Schriftsatz&ref=11%20E%205416/26&cover=force&attn=Frau%20X")!)
        #expect(ok && vm.recipientsText == "040 111, 040222" && vm.draft.title == "Schriftsatz")
        #expect(vm.draft.cover.reference == "11 E 5416/26" && vm.draft.cover.mode == .force && vm.draft.cover.attn == "Frau X")
        #expect(vm.phase == .editing && server.paths.isEmpty)                    // kein Netzwerkzugriff, kein Senden
        #expect(!vm.apply(url: URL(string: "https://evil.example/new?to=040111")!))
        #expect(!vm.apply(url: URL(string: "meinfax://send?to=040111")!))
        #expect(vm.recipientsText == "040 111, 040222")                           // fremde URLs ändern nichts
    }
}
