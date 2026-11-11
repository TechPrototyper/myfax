import Foundation
import Testing
@testable import MeinFaxKit

@Suite struct StreamTests {
    @Test func parsesServerSampleStream() throws {
        let text = String(decoding: try fixtureData("sse_sample", ext: "txt"), as: UTF8.self)
        var parser = SSEParser(), splitter = LineSplitter()
        var messages: [SSEMessage] = []
        for line in splitter.feed(Array(text.utf8)) { if let m = parser.feed(line) { messages.append(m) } }
        let events: [FaxEvent] = try fixture("events")
        let own = events.filter { $0.jobId == messages.first.flatMap { try? JSONDecoder().decode(FaxEvent.self, from: Data($0.data.utf8)).jobId } }
        #expect(messages.count == own.count && messages.count >= 8)
        #expect(messages.first?.event == "job.submitted" && messages.last?.event == "job.finished")
        let ids = messages.compactMap { $0.id.flatMap(Int.init) }
        #expect(ids == ids.sorted() && ids.count == messages.count)
    }

    @Test func parserHandlesCommentsMultilineAndCRLF() {
        var p = SSEParser(), s = LineSplitter()
        let raw = ": keepalive\r\nid: 7\r\nevent: x\r\ndata: a\r\ndata: b\r\n\r\n\r\n: noch ein Kommentar\r\n\r\n"
        var out: [SSEMessage] = []
        for line in s.feed(Array(raw.utf8)) { if let m = p.feed(line) { out.append(m) } }
        #expect(out == [SSEMessage(event: "x", data: "a\nb", id: "7")])     // Leerzeilen ohne Daten: keine Nachricht
    }

    @Test func splitterWorksAcrossChunkBoundariesAndUTF8() {
        var s = LineSplitter()
        var lines: [String] = []
        for chunk in ["data: Grü", "ße\n\nda", "ta: 2\n\n"] { lines += s.feed(Array(chunk.utf8)) }
        #expect(lines == ["data: Grüße", "", "data: 2", ""])
    }
}

@Suite(.serialized) struct ClientTests {
    @Test func sendsBearerTokenAndFiltersJobs() async throws {
        StubProtocol.reset()
        StubProtocol.stub(body: try fixtureData("jobs"))
        var f = JobFilter(); f.states = [.failed, .held]; f.to = "0409"; f.limit = 5
        let jobs = try await makeClient().jobs(f)
        #expect(jobs.count == 4)
        let r = try #require(StubProtocol.recorded.last)
        #expect(r.headers["Authorization"] == "Bearer geheim" && r.method == "GET")
        let q = URLComponents(url: r.url, resolvingAgainstBaseURL: false)?.queryItems ?? []
        #expect(q.first { $0.name == "state" }?.value == "failed,held")
        #expect(q.first { $0.name == "to" }?.value == "0409" && q.first { $0.name == "limit" }?.value == "5")
    }

    @Test func submitBuildsMultipartAndReturnsJob() async throws {
        StubProtocol.reset()
        StubProtocol.stub(body: try fixtureData("job_ok"))
        var spec = JobSpec(to: "040987654"); spec.title = "Demo"
        let result = try await makeClient().submit(spec, files: [UploadFile(name: "Brief \"1\".pdf", data: Data("%PDF-1.4 x".utf8))])
        guard case .job(let job) = result else { Issue.record("Job erwartet"); return }
        #expect(job.state == .ok)
        let r = try #require(StubProtocol.recorded.last)
        let ct = try #require(r.headers["Content-Type"])
        #expect(ct.hasPrefix("multipart/form-data; boundary="))
        let body = String(decoding: r.body, as: UTF8.self)
        #expect(body.contains("name=\"spec\"") && body.contains("\"to\":\"040987654\""))
        #expect(body.contains("filename=\"Brief _1_.pdf\"") && body.contains("%PDF-1.4 x"))   // Anführungszeichen entschärft
        #expect(r.method == "POST" && r.url.path == "/v1/jobs")
    }

    @Test func submitDryRunReturnsDryRun() async throws {
        StubProtocol.reset()
        StubProtocol.stub(body: try fixtureData("dryrun"))
        var spec = JobSpec(to: "040987654"); spec.dryRun = true
        let result = try await makeClient().submit(spec, files: [])
        guard case .dryRun(let d) = result else { Issue.record("Probelauf erwartet"); return }
        #expect(d.pages == 2)
    }

    @Test func mapsHTTPErrors() async throws {
        StubProtocol.reset()
        StubProtocol.stub(status: 422, body: try fixtureData("error_422"))
        await #expect(throws: APIError.self) { _ = try await makeClient().submit(JobSpec(to: "040111")) }
        do { _ = try await makeClient().submit(JobSpec(to: "040111")) }
        catch let e as APIError { #expect(e.status == 422 && e.message.contains("Inhalt")) }

        StubProtocol.stub(status: 401, body: Data(#"{"detail":"Token fehlt oder ist falsch"}"#.utf8))
        do { _ = try await makeClient().jobs() }
        catch let e as APIError { #expect(e.isUnauthorized && e.message == "Token fehlt oder ist falsch") }

        StubProtocol.stub(status: 409, body: Data(#"{"error":"Auftrag laeuft"}"#.utf8))
        do { _ = try await makeClient().cancel("abc") }
        catch let e as APIError { #expect(e.status == 409 && e.errorDescription == "Auftrag laeuft (HTTP 409)") }
    }

    @Test func mapsUnreachableServer() async {
        StubProtocol.reset()                                    // kein Handler: Verbindung scheitert
        await #expect(throws: FaxClientError.self) { _ = try await makeClient().health() }
        do { _ = try await makeClient().health() }
        catch let e as FaxClientError { if case .unreachable = e {} else { Issue.record("unreachable erwartet") } }
        catch { Issue.record("falscher Fehler \(error)") }
    }

    @Test func downloadsFilesAndActsOnJobs() async throws {
        StubProtocol.reset()
        StubProtocol.stub(body: Data("%PDF-1.4 beleg".utf8))
        let pdf = try await makeClient().file("abc", kind: .report)
        #expect(String(decoding: pdf, as: UTF8.self).hasPrefix("%PDF-"))
        #expect(StubProtocol.recorded.last?.url.path == "/v1/jobs/abc/files/report")
        StubProtocol.stub(body: try fixtureData("job_held"))
        _ = try await makeClient().release("abc")
        #expect(StubProtocol.recorded.last?.url.path == "/v1/jobs/abc/release" && StubProtocol.recorded.last?.method == "POST")
        _ = try await makeClient().resubmit("abc", force: true)
        #expect(StubProtocol.recorded.last?.url.query == "force=true")
    }

    @Test func savesProfileAsJSON() async throws {
        StubProtocol.reset()
        StubProtocol.stub(body: Data(#"{"name":"kanzlei","number":"0405555","display_name":"Kanzlei","address_lines":["A"],"phone":"","email":"","timezone":"Europe/Berlin","resolution":"fine","cover_notice":null,"transport":null}"#.utf8))
        let saved = try await makeClient().save(profile: Profile(name: "kanzlei", number: "040 5555", displayName: "Kanzlei", addressLines: ["A"]))
        #expect(saved.number == "0405555")
        let r = try #require(StubProtocol.recorded.last)
        #expect(r.method == "PUT" && r.url.path == "/v1/profiles/kanzlei")
        let body = try #require(try JSONSerialization.jsonObject(with: r.body) as? [String: Any])
        #expect(body["display_name"] as? String == "Kanzlei" && body["address_lines"] as? [String] == ["A"])
    }

    @Test func streamsEventsFromServerSample() async throws {
        StubProtocol.reset()
        StubProtocol.stub(body: try fixtureData("sse_sample", ext: "txt"), headers: ["Content-Type": "text/event-stream"])
        var received: [FaxEvent] = []
        for try await ev in makeClient().eventStream(since: 0) { received.append(ev) }
        #expect(received.count >= 8 && received.first?.kind == "job.submitted" && received.last?.kind == "job.finished")
        #expect(received.compactMap(\.phase).contains(.transmitting))
        #expect(StubProtocol.recorded.last?.url.query == "since=0")
    }

    @Test func eventStreamReportsRejection() async throws {
        StubProtocol.reset()
        StubProtocol.stub(status: 401, body: Data("{}".utf8))
        do { for try await _ in makeClient().eventStream() {}; Issue.record("Fehler erwartet") }
        catch let e as APIError { #expect(e.status == 401) }
    }
}
