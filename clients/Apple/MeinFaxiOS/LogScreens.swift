import MeinFaxKit
import MeinFaxUI
import PDFKit
import QuickLook
import SwiftUI

struct SentScreen: View {
    @Bindable var status: StatusModel
    @State private var jobs: [Job] = []
    @State private var loaded = false
    @State private var error: String?

    var body: some View {
        NavigationStack {
            List(jobs) { job in
                NavigationLink(value: job.id) { JobRow(job: job, now: status.now) }
            }
            .overlay { if loaded && jobs.isEmpty { ContentUnavailableView("Keine Faxe", systemImage: "tray", description: Text("Hier erscheint das Versandprotokoll.")) } }
            .navigationTitle("Gesendet")
            .navigationDestination(for: String.self) { id in
                if let job = jobs.first(where: { $0.id == id }) { JobDetailScreen(status: status, job: job) { await reload() } }
            }
            .refreshable { await reload() }
            .safeAreaInset(edge: .bottom) { if let error { Text(error).font(.callout).foregroundStyle(.red).padding(8) } }
            .task(id: status.activity.lastEventID) { await reload() }
            .task(id: status.context?.server) { await reload() }
        }
    }

    private func reload() async {
        guard let client = status.client else { return }
        do { jobs = try await client.jobs({ var f = JobFilter(); f.limit = 200; return f }()); error = nil }
        catch { self.error = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription }
        loaded = true
    }
}

struct JobDetailScreen: View {
    @Bindable var status: StatusModel
    let job: Job
    let reload: () async -> Void
    @State private var events: [FaxEvent] = []
    @State private var belegURL: URL?
    @State private var message: String?

    var body: some View {
        List {
            Section {
                LabeledContent("An", value: job.to)
                LabeledContent("Zustand", value: job.state.rawValue)
                if let p = job.pages { LabeledContent("Seiten", value: "\(p)") }
                LabeledContent("Versuche", value: "\(job.attempt)")
                if let e = job.error, job.state != .ok { Text(e).foregroundStyle(.orange).font(.callout) }
            }
            Section {
                if job.state == .queued || job.state == .held {
                    if job.state == .held { Button("Freigeben", systemImage: "play.fill") { act { try await $0.release(job.id) } } }
                    else { Button("Anhalten", systemImage: "pause.fill") { act { try await $0.hold(job.id) } } }
                    Button("Abbrechen", systemImage: "xmark", role: .destructive) { act { try await $0.cancel(job.id) } }
                }
                if job.state == .ok || job.state == .failed { Button("Beleg öffnen", systemImage: "doc.text.magnifyingglass") { Task { await openBeleg() } } }
                if let message { Text(message).foregroundStyle(.red).font(.callout) }
            }
            Section("Verlauf") {
                ForEach(events) { ev in
                    HStack {
                        Text(Date(timeIntervalSince1970: ev.ts), format: .dateTime.hour().minute().second().locale(Locale(identifier: "de_DE"))).font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                        Text(ev.kind)
                    }
                }
            }
        }
        .navigationTitle(job.title.isEmpty ? job.to : job.title)
        .navigationBarTitleDisplayMode(.inline)
        .quickLookPreview($belegURL)
        .task { events = (try? await status.client?.events(jobID: job.id)) ?? [] }
    }

    private func act(_ op: @escaping @Sendable (FaxClient) async throws -> Job) {
        guard let client = status.client else { return }
        Task {
            do { _ = try await op(client); message = nil } catch { message = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription }
            await reload()
        }
    }

    private func openBeleg() async {
        guard let client = status.client else { return }
        do {
            let data = try await client.file(job.id, kind: .archive)
            let url = FileManager.default.temporaryDirectory.appending(path: "Fax-\(job.to)-\(job.id.prefix(6)).pdf")
            try data.write(to: url); belegURL = url
        } catch { message = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription }
    }
}

struct ReceivedScreen: View {
    @Bindable var status: StatusModel
    @State private var faxes: [ReceivedFax] = []
    @State private var loaded = false

    var body: some View {
        NavigationStack {
            List(faxes) { fax in
                NavigationLink(value: fax.id) {
                    HStack(spacing: 10) {
                        Circle().fill(fax.ack ? .clear : Color.blue).frame(width: 9, height: 9)
                        VStack(alignment: .leading) {
                            Text(fax.fromNumber.map { "Von \($0)" } ?? "Unbekannter Absender").font(.body.weight(fax.ack ? .regular : .semibold))
                            Text("\(fax.pages ?? 0) \(fax.pages == 1 ? "Seite" : "Seiten")").font(.caption).foregroundStyle(.secondary)
                        }
                        Spacer()
                        Text(relativeGerman(fax.date, now: status.now)).font(.caption).foregroundStyle(.tertiary)
                    }
                }
            }
            .overlay { if loaded && faxes.isEmpty { ContentUnavailableView("Keine Faxe empfangen", systemImage: "tray", description: Text("Eingegangene Faxe erscheinen hier.")) } }
            .navigationTitle("Empfangen")
            .navigationDestination(for: String.self) { id in ReceivedDetailScreen(status: status, id: id) { await reload() } }
            .refreshable { await reload() }
            .task(id: status.activity.lastReceivedAt) { await reload() }
            .task(id: status.context?.server) { await reload() }
        }
    }

    private func reload() async {
        guard let client = status.client else { return }
        faxes = (try? await client.received(limit: 300)) ?? faxes
        loaded = true
    }
}

struct ReceivedDetailScreen: View {
    @Bindable var status: StatusModel
    let id: String
    let reload: () async -> Void
    @State private var document: PDFDocument?
    @State private var shareURL: URL?
    @State private var message: String?

    var body: some View {
        Group {
            if let document { PDFKitView(document: document) }
            else if let message { ContentUnavailableView("Fax nicht verfügbar", systemImage: "exclamationmark.triangle", description: Text(message)) }
            else { ProgressView() }
        }
        .navigationTitle("Fax")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar { if let shareURL { ShareLink(item: shareURL) } }
        .task {
            guard let client = status.client else { return }
            do {
                let data = try await client.receivedFile(id)
                document = PDFDocument(data: data)
                let url = FileManager.default.temporaryDirectory.appending(path: "Fax-empfangen-\(id.prefix(8)).pdf")
                try data.write(to: url); shareURL = url
                _ = try? await client.acknowledge(id)
                await reload(); await status.refresh()
            } catch { message = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription }
        }
    }
}

struct PDFKitView: UIViewRepresentable {
    let document: PDFDocument
    func makeUIView(context: Context) -> PDFView {
        let v = PDFView(); v.autoScales = true; v.displayMode = .singlePageContinuous; v.displaysPageBreaks = true; return v
    }
    func updateUIView(_ v: PDFView, context: Context) { if v.document !== document { v.document = document } }
}
