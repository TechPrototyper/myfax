import Foundation
import MeinFaxKit
import Testing
@testable import MeinFaxUI

@MainActor @Suite
struct ModelNetworkTests {
    static let line = #"{"name":"fritzbox","type":"fritzbox","state":"idle","detail":null,"running_job":null,"queued":0,"supports_abort":false,"default":true}"#
    static let job = #"{"id":"j1","created":1.0,"updated":1.0,"state":"ok","phase":null,"to":"040111","title":"T","profile":"default","transport":"x","attempt":1,"pages":1,"priority":0,"send_at":null,"not_after":null,"next_try":null,"failure_kind":null,"error":null,"result":null,"spec":{"to":"040111"}}"#
    static let rx = #"{"id":"r1","ts":1.0,"from_number":"040777","pages":1,"source":"x","sha256":null,"ack":false,"meta":{}}"#

    func model(routes: [String: (Int, Data)]) -> (StatusModel, StubServer) {
        let server = StubServer(routes: routes)
        let store = InMemoryContextStore()
        try? store.save(ServerContext(name: "t", server: server.url, token: "tok"))
        let m = StatusModel(store: store, session: server.session())
        m.prepare()
        return (m, server)
    }

    func okRoutes() -> [String: (Int, Data)] {
        ["/v1/health": (200, Data(#"{"status":"ok","version":"0.1.0","time":1.0}"#.utf8)),
         "/v1/lines": (200, Data("[\(Self.line)]".utf8)),
         "/v1/inboxes": (200, Data("[]".utf8)),
         "/v1/jobs": (200, Data("[\(Self.job)]".utf8)),
         "/v1/received": (200, Data("[\(Self.rx),\(Self.rx)]".utf8))]
    }

    @Test func connectingUntilFirstPollThenGreen() async {
        let (m, _) = model(routes: okRoutes())
        #expect(m.light == .yellow && m.title == "Verbindung wird aufgebaut")
        await m.refresh()
        #expect(m.light == .green && m.recent.count == 1 && m.unread == 2 && m.detail == nil)
    }

    @Test func unreachableServerIsRed() async {
        let (m, _) = model(routes: [:])
        await m.refresh()
        #expect(m.light == .red && m.health == nil && m.errorText?.contains("nicht erreichbar") == true)
    }

    @Test func rejectedTokenIsExplained() async {
        var r = okRoutes(); r["/v1/health"] = (401, Data(#"{"detail":"nein"}"#.utf8))
        let (m, _) = model(routes: r)
        await m.refresh()
        #expect(m.light == .red && m.detail == "Anmeldung abgelehnt: Token prüfen.")
    }

    @Test func busyLineIsYellowAndBrokenInboxRed() async {
        var r = okRoutes()
        r["/v1/lines"] = (200, Data("[\(Self.line.replacingOccurrences(of: "idle", with: "busy"))]".utf8))
        let (m, _) = model(routes: r)
        await m.refresh()
        #expect(m.light == .yellow && m.title == "Leitung belegt")
        r["/v1/inboxes"] = (200, Data(#"[{"name":"i","type":"fritz_smb","state":"error","last_ok":null,"last_error":"SMB weg","stats":{},"delete_source":false,"sent_copies":"ignore"}]"#.utf8))
        let (m2, _) = model(routes: r)
        await m2.refresh()
        #expect(m2.light == .red && m2.detail == "SMB weg")
    }

    @Test func eventStreamDrivesSendingAndResultLamps() async {
        let sse = """
        id: 1\nevent: job.started\ndata: {"id":1,"ts":1.0,"job_id":"a","kind":"job.started","data":{"to":"040111","attempt":1}}\n\n\
        id: 2\nevent: job.phase\ndata: {"id":2,"ts":1.0,"job_id":"a","kind":"job.phase","data":{"phase":"negotiating"}}\n\n
        """
        var r = okRoutes(); r["/v1/events/stream"] = (200, Data(sse.utf8))
        let (m, server) = model(routes: r)
        await m.consumeStream()
        #expect(m.activity.sending?.phase == .negotiating && m.sendingLamp && m.activity.lastEventID == 2)
        let done = #"id: 3\#nevent: job.finished\#ndata: {"id":3,"ts":\#(Date().timeIntervalSince1970),"job_id":"a","kind":"job.finished","data":{"state":"ok"}}\#n\#n"#
        r["/v1/events/stream"] = (200, Data(done.utf8))
        server.routes = r
        await m.consumeStream()
        #expect(!m.sendingLamp && m.activity.resultLamp(now: Date()) == .ok)
        #expect(server.paths.contains("/v1/jobs"))                  // Ende eines Auftrags löst eine Aktualisierung aus
    }

    @Test func noContextMeansRedWithHint() {
        let m = StatusModel(store: InMemoryContextStore())
        m.prepare()
        #expect(m.light == .red && m.detail?.contains("Einstellungen") == true)
    }

    @Test func relativeTimeIsGermanAndNeverNegativeNonsense() {
        let now = Date()
        #expect(relativeGerman(now, now: now) == "gerade eben")
        #expect(relativeGerman(now.addingTimeInterval(0.4), now: now) == "gerade eben")      // Uhrenabweichung
        #expect(relativeGerman(now.addingTimeInterval(-300), now: now) == "vor 5 Min.")
        #expect(relativeGerman(now.addingTimeInterval(-7200), now: now) == "vor 2 Std.")
    }
}
