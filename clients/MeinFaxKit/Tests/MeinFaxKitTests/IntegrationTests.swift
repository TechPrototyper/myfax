import Foundation
import Testing
@testable import MeinFaxKit

/// Läuft nur gegen einen echten Server:
///   MYFAX_TEST_SERVER=http://127.0.0.1:8765 MYFAX_TEST_TOKEN=... swift test --filter Integration
/// Der Server sollte einen Mock-Transport mit kleiner step_delay_s haben und ein Standardprofil mit Nummer.
let integrationServer = ProcessInfo.processInfo.environment["MYFAX_TEST_SERVER"]

@Suite(.serialized, .enabled(if: integrationServer != nil)) struct IntegrationTests {
    func client(token: String? = ProcessInfo.processInfo.environment["MYFAX_TEST_TOKEN"]) -> FaxClient {
        FaxClient(baseURL: URL(string: integrationServer!)!, token: token)
    }

    func upload(_ text: String) -> UploadFile { UploadFile(name: "test.txt", data: Data(text.utf8)) }

    func waitFor(_ id: String, _ states: Set<JobState>, _ c: FaxClient) async throws -> Job {
        for _ in 0..<100 {
            let j = try await c.job(id)
            if states.contains(j.state) { return j }
            try await Task.sleep(for: .milliseconds(100))
        }
        throw CocoaError(.fileReadUnknown)
    }

    @Test func healthAndAuth() async throws {
        #expect(try await client().health().status == "ok")
        await #expect(throws: APIError.self) { _ = try await client(token: "falsch").jobs() }
        do { _ = try await client(token: "falsch").jobs() } catch let e as APIError { #expect(e.isUnauthorized) }
    }

    @Test func submitTextFileCompletesAndDeliversReport() async throws {
        let c = client()
        var spec = JobSpec(to: "040 987654"); spec.title = "Swift-Integration"; spec.tags = ["quelle": "swift_test"]
        guard case .job(let job) = try await c.submit(spec, files: [upload("Hallo aus Swift – mit Umlauten: äöüß")]) else {
            Issue.record("Job erwartet"); return
        }
        #expect(job.to == "040987654" && job.spec.tags["quelle"] == "swift_test")
        let done = try await waitFor(job.id, [.ok, .failed], c)
        #expect(done.state == .ok && done.reasonText == "OK")
        let pdf = try await c.file(job.id)
        #expect(pdf.prefix(5) == Data("%PDF-".utf8))
        let evs = try await c.events(jobID: job.id)
        #expect(evs.first?.kind == "job.submitted" && evs.last?.kind == "job.finished")
        let listed = try await c.jobs({ var f = JobFilter(); f.tag = "quelle=swift_test"; return f }())
        #expect(listed.contains { $0.id == job.id })
    }

    @Test func dryRunCreatesNothing() async throws {
        let c = client()
        var spec = JobSpec(to: "040987654"); spec.dryRun = true; spec.title = "kein-auftrag-swift"
        guard case .dryRun(let d) = try await c.submit(spec, files: [upload("Probe")]) else { Issue.record("Probelauf erwartet"); return }
        #expect(d.pages >= 1 && d.coverAdded)
        #expect(try await c.jobs().allSatisfy { $0.title != "kein-auftrag-swift" })
    }

    @Test func serverErrorsSurfaceAsAPIError() async throws {
        let c = client()
        do { _ = try await c.submit(JobSpec(to: "040987654")); Issue.record("Fehler erwartet") }
        catch let e as APIError { #expect(e.status == 422 && e.message.contains("Inhalt")) }
        do { _ = try await c.job("gibtsnicht") } catch let e as APIError { #expect(e.status == 404) }
    }

    @Test func liveStreamShowsPhasesInOrder() async throws {
        let c = client()
        let last = try await c.events(limit: 1).last?.id ?? 0
        let stream = c.eventStream(since: nil)
        let collector = Task { () -> [FaxEvent] in
            var out: [FaxEvent] = []
            for try await ev in stream {
                out.append(ev)
                if ev.kind == "job.finished" && ev.id > last { break }
            }
            return out
        }
        try await Task.sleep(for: .milliseconds(400))             // Strom steht
        var spec = JobSpec(to: "040987654"); spec.title = "Swift-Live"
        guard case .job(let job) = try await c.submit(spec, files: [upload("Live")]) else { return }
        let events = try await withThrowingTaskGroup(of: [FaxEvent].self) { g in
            g.addTask { try await collector.value }
            g.addTask { try await Task.sleep(for: .seconds(15)); collector.cancel(); throw CocoaError(.userCancelled) }
            let first = try await g.next()!
            g.cancelAll()
            return first
        }
        let mine = events.filter { $0.jobId == job.id }
        let phases = mine.compactMap(\.phase)
        #expect(phases.first == .waitingLine)
        #expect(phases.contains(.connecting) && phases.contains(.negotiating) && phases.contains(.transmitting))
        #expect(mine.last?.kind == "job.finished")
        #expect(mine.compactMap(\.progress).contains(100))
    }
}
