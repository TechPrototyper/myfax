import Foundation
import Testing
@testable import MeinFaxKit

@Suite struct ModelTests {
    @Test func decodesSuccessfulJob() throws {
        let j: Job = try fixture("job_ok")
        #expect(j.state == .ok && j.state.isTerminal)
        #expect(j.to == "040987654" && j.attempt == 1 && j.pages == 2)
        #expect(j.livePhase == .finished)
        // Schlüssel freier Dictionaries bleiben unverändert (Snake-Case!)
        #expect(j.reasonText == "OK")
        #expect(j.result?["sha256_sent"]?.string?.count == 64)
        #expect(j.spec.tags == ["akte": "demo"])
        #expect(j.spec.notify.first?.secret == "***")          // Server maskiert Secrets
        #expect(j.durationSeconds != nil)
    }

    @Test func decodesFailureKinds() throws {
        let busy: Job = try fixture("job_failed_busy")
        #expect(busy.state == .failed && busy.failureKind == .notConnected)
        #expect(busy.reasonText?.contains("Besetzt") == true)
        let abort: Job = try fixture("job_failed_abort")
        #expect(abort.failureKind == .afterConnect)             // Teilfax möglich
    }

    @Test func decodesHeldJobAndLists() throws {
        let held: Job = try fixture("job_held")
        #expect(held.state == .held && !held.state.isTerminal && held.result == nil)
        let jobs: [Job] = try fixture("jobs")
        #expect(jobs.count == 4 && Set(jobs.map(\.state)) == [.ok, .failed, .held])
    }

    @Test func decodesDryRun() throws {
        let d: DryRun = try fixture("dryrun")
        #expect(d.state == "dry_run" && d.pages == 2 && d.coverAdded && d.warnings.isEmpty)
    }

    @Test func decodesEventsWithPhases() throws {
        let events: [FaxEvent] = try fixture("events")
        #expect(events.first?.kind == "job.submitted")
        let phases = events.compactMap(\.phase)
        #expect(phases.first == .waitingLine && phases.contains(.connecting)
                && phases.contains(.negotiating) && phases.contains(.transmitting))
        #expect(events.contains { $0.progress == 100 })
        #expect(zip(events, events.dropFirst()).allSatisfy { $0.id < $1.id })
    }

    @Test func decodesSystemObjects() throws {
        let lines: [Line] = try fixture("lines")
        #expect(lines.first?.name == "mock" && lines.first?.supportsAbort == true && lines.first?.isDefault == true)
        let doctor: DoctorReport = try fixture("doctor")
        #expect(doctor.ok && doctor.checks.contains { $0.name == "transport_konfiguriert" && $0.ok })
        let profiles: [Profile] = try fixture("profiles")
        #expect(profiles.first?.number == "040123456" && profiles.first?.addressLines.count == 2)
        let rx: [ReceivedFax] = try fixture("received")
        #expect(rx.first?.fromNumber == "040777888" && rx.first?.ack == false)
        #expect(rx.first?.meta["original_name"]?.string == "x.pdf")
        let inboxes: [InboxStatus] = try fixture("inboxes")
        #expect(inboxes.first?.stats["skipped_sent"] == 2 && inboxes.first?.deleteSource == false)
        let health: Health = try fixture("health")
        #expect(health.status == "ok")
    }

    @Test func unknownEnumValuesDoNotBreakDecoding() throws {
        var json = try #require(String(data: fixtureData("job_ok"), encoding: .utf8))
        json = json.replacingOccurrences(of: "\"state\": \"ok\"", with: "\"state\": \"zukunft\"")
            .replacingOccurrences(of: "\"phase\": \"finished\"", with: "\"phase\": \"neu\"")
        let j = try JSONDecoder().decode(Job.self, from: Data(json.utf8))
        #expect(j.state == .unrecognized && j.livePhase == .unrecognized)
    }

    @Test func encodesSpecWithServerKeysAndOmitsNil() throws {
        var spec = JobSpec(to: "040123")
        spec.altNumbers = ["040999"]; spec.cover.toName = "Gericht"; spec.dryRun = true
        spec.schedule = ScheduleSpec(sendAt: "2026-11-12T06:00", window: "06:00-22:00")
        spec.retry.intervalSeconds = 600
        let obj = try #require(try JSONSerialization.jsonObject(with: JSONEncoder().encode(spec)) as? [String: Any])
        #expect(obj["alt_numbers"] as? [String] == ["040999"] && obj["dry_run"] as? Bool == true)
        #expect((obj["cover"] as? [String: Any])?["to_name"] as? String == "Gericht")
        #expect((obj["schedule"] as? [String: Any])?["send_at"] as? String == "2026-11-12T06:00")
        #expect((obj["schedule"] as? [String: Any])?["not_after"] == nil)       // nil wird weggelassen
        #expect((obj["retry"] as? [String: Any])?["interval_s"] as? Int == 600)
        #expect(obj["from_number"] == nil && obj["idempotency_key"] == nil)
    }

    @Test func connectivityLight() throws {
        let health: Health = try fixture("health")
        let idle: [Line] = try fixture("lines")
        #expect(ConnectivityLight.from(health: nil, lines: idle, inboxes: []) == .red)      // Server fehlt
        #expect(ConnectivityLight.from(health: health, lines: idle, inboxes: []) == .green)
        #expect(ConnectivityLight.from(health: health, lines: [], inboxes: []) == .red)      // keine Leitung
        let busy = try JSONDecoder().decode([Line].self, from: Data(
            #"[{"name":"b","type":"fritzbox","state":"busy","detail":null,"running_job":"x","queued":0,"supports_abort":false,"default":true}]"#.utf8))
        #expect(ConnectivityLight.from(health: health, lines: busy, inboxes: []) == .yellow)
        let down = try JSONDecoder().decode([Line].self, from: Data(
            #"[{"name":"b","type":"fritzbox","state":"unreachable","detail":null,"running_job":null,"queued":0,"supports_abort":false,"default":true}]"#.utf8))
        #expect(ConnectivityLight.from(health: health, lines: down, inboxes: []) == .red)
        let badInbox: [InboxStatus] = [try JSONDecoder().decode(InboxStatus.self, from: Data(
            #"{"name":"i","type":"fritz_smb","state":"error","last_ok":null,"last_error":"x","stats":{},"delete_source":false,"sent_copies":"ignore"}"#.utf8))]
        #expect(ConnectivityLight.from(health: health, lines: idle, inboxes: badInbox) == .red)
    }

    @Test func contextStore() throws {
        let store = InMemoryContextStore()
        #expect(try store.current() == nil)
        try store.save(.local(token: "t"))
        try store.save(ServerContext(name: "buero", server: URL(string: "https://fax.example")!, token: "x"))
        #expect(try store.current()?.name == "local")             // erster Kontext wird aktuell
        try store.setCurrent(name: "buero")
        #expect(try store.current()?.server.host == "fax.example")
        #expect(throws: ContextStoreError.unknownContext("nope")) { try store.setCurrent(name: "nope") }
        try store.remove(name: "buero")
        #expect(try store.current()?.name == "local")
    }
}
