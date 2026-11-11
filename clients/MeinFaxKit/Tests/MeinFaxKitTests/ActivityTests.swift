import Foundation
import Testing
@testable import MeinFaxKit

@Suite struct ActivityTests {
    func ev(_ id: Int, _ kind: String, job: String? = "j1", _ data: [String: JSONValue] = [:], ts: Double = 1000) -> FaxEvent {
        let json = JSONValue.object(["id": .number(Double(id)), "ts": .number(ts), "job_id": job.map(JSONValue.string) ?? .null,
                                     "kind": .string(kind), "data": .object(data)])
        return try! JSONDecoder().decode(FaxEvent.self, from: JSONEncoder().encode(json))
    }

    @Test func followsASendFromStartToFinish() {
        var a = ActivityState()
        a.apply(ev(1, "job.started", ["to": .string("040111"), "attempt": .number(1)]))
        #expect(a.sending?.phase == .waitingLine && a.sending?.to == "040111")
        a.apply(ev(2, "job.phase", ["phase": .string("connecting")]))
        a.apply(ev(3, "job.phase", ["phase": .string("negotiating")]))
        #expect(a.sending?.phase == .negotiating && a.sending?.progress == 0)
        a.apply(ev(4, "job.phase", ["phase": .string("transmitting"), "progress": .number(50)]))
        #expect(a.sending?.progress == 50)
        a.apply(ev(5, "job.finished", ["state": .string("ok")]))
        #expect(a.sending == nil && a.lastFinished?.state == .ok && a.lastEventID == 5)
    }

    @Test func failureCarriesKind() {
        var a = ActivityState()
        a.apply(ev(1, "job.started"))
        a.apply(ev(2, "job.finished", ["state": .string("failed"), "failure_kind": .string("after_connect")]))
        #expect(a.lastFinished?.state == .failed && a.lastFinished?.failureKind == .afterConnect)
    }

    @Test func retryAndDelayEndTheLiveStateWithoutAResult() {
        var a = ActivityState()
        a.apply(ev(1, "job.started")); a.apply(ev(2, "job.retry"))
        #expect(a.sending == nil && a.lastFinished == nil)
        a.apply(ev(3, "job.started")); a.apply(ev(4, "job.delayed"))
        #expect(a.sending == nil)
    }

    @Test func ignoresPhasesOfOtherJobsAndUnknownEvents() {
        var a = ActivityState()
        a.apply(ev(1, "job.started", job: "A"))
        a.apply(ev(2, "job.phase", job: "B", ["phase": .string("transmitting")]))
        #expect(a.sending?.jobID == "A" && a.sending?.phase == .waitingLine)
        a.apply(ev(3, "hook.result", job: nil))
        a.apply(ev(4, "job.finished", job: "B", ["state": .string("ok")]))
        #expect(a.sending?.jobID == "A")                      // fremdes Ende lässt A weiterlaufen
    }

    @Test func lampsFadeAfterHoldTime() {
        var a = ActivityState()
        a.apply(ev(1, "fax.received", job: nil, ["from": .string("040777")], ts: 1000))
        let t0 = Date(timeIntervalSince1970: 1000)
        #expect(a.lastReceivedFrom == "040777")
        #expect(a.receivingLamp(now: t0.addingTimeInterval(3)) && !a.receivingLamp(now: t0.addingTimeInterval(9)))
        a.apply(ev(2, "job.finished", ["state": .string("failed")], ts: 1000))
        #expect(a.resultLamp(now: t0.addingTimeInterval(2)) == .failed && a.resultLamp(now: t0.addingTimeInterval(20)) == nil)
    }

    @Test func replaysRealServerEvents() throws {
        let events: [FaxEvent] = try fixture("events")
        var a = ActivityState()
        var sawSending = false
        for e in events { a.apply(e); sawSending = sawSending || a.sending != nil }
        #expect(sawSending && a.sending == nil)               // Lauf endet im Ruhezustand
        #expect(a.lastEventID == events.last?.id)
        #expect(a.lastFinished?.state == .failed)             // letzter Auftrag der Fixture: Abbruch
        #expect(Phase.negotiating.germanLabel == "Warte auf Abstimmung")
    }
}
