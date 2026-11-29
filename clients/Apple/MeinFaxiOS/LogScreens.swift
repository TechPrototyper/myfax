import MeinFaxKit
import MeinFaxUI
import PDFKit
import QuickLook
import SwiftUI

private let german = Locale(identifier: "de_DE")

// MARK: - Gesendet

struct SentScreen: View {
    @Bindable var status: StatusModel
    @State private var jobs: [Job] = []
    @State private var selection: String?
    @State private var search = ""
    @State private var loaded = false
    @State private var error: String?

    private var shown: [Job] {
        jobs.filter { search.isEmpty || $0.to.contains(search) || $0.title.localizedCaseInsensitiveContains(search) }
    }

    var body: some View {
        NavigationSplitView {
            List(shown, selection: $selection) { job in
                NavigationLink(value: job.id) { JobRow(job: job, now: status.now) }
            }
            .overlay {
                if let error, jobs.isEmpty {
                    ContentUnavailableView("Versandprotokoll nicht verfügbar", systemImage: "exclamationmark.triangle", description: Text(error))
                } else if loaded && jobs.isEmpty {
                    ContentUnavailableView("Keine Faxe", systemImage: "paperplane", description: Text("Gesendete und geplante Faxe erscheinen hier."))
                } else if loaded && shown.isEmpty {
                    ContentUnavailableView.search(text: search)
                }
            }
            .navigationTitle("Gesendet")
            .searchable(text: $search, prompt: "Nummer oder Betreff")
            .refreshable { await reload() }
        } detail: {
            if let id = selection, let job = jobs.first(where: { $0.id == id }) {
                JobDetailScreen(status: status, job: job) { await reload() }
            } else {
                ContentUnavailableView("Kein Fax ausgewählt", systemImage: "paperplane", description: Text("Wählen Sie ein Fax, um Verlauf und Beleg zu sehen."))
            }
        }
        .task(id: status.activity.lastEventID) { await reload() }
        .task(id: status.context?.server) { await reload() }
    }

    private func reload() async {
        guard let client = status.client else { return }
        do { jobs = try await client.jobs({ var f = JobFilter(); f.limit = 200; return f }()); error = nil }
        catch { self.error = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription }
        loaded = true
        if DevFlags.selectFirst, selection == nil { selection = jobs.first?.id }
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
                HStack(spacing: 12) {
                    JobStateIcon(job.state).font(.largeTitle)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(job.displayTitle).font(.headline)
                        Text(job.stateTitle).foregroundStyle(.secondary)
                    }
                }
                .accessibilityElement(children: .combine)
                if job.failureKind == .afterConnect {
                    WarningLabel("Die Übertragung brach nach dem Verbindungsaufbau ab. Der Empfänger kann ein Teilfax erhalten haben.")
                }
                if let e = job.error, job.state != .ok { WarningLabel(e) }
                if let message { ErrorLabel(message) }
            }
            Section("Details") {
                LabeledContent("An", value: job.to)
                if let p = job.pages { LabeledContent("Seiten", value: "\(p)") }
                LabeledContent("Erstellt", value: job.createdDate.formatted(Date.FormatStyle(date: .abbreviated, time: .shortened).locale(german)))
                LabeledContent("Versuche", value: "\(job.attempt)")
                if let t = job.transport { LabeledContent("Leitung", value: t) }
            }
            if job.state == .queued || job.state == .held || job.state == .ok || job.state == .failed {
                Section {
                    if job.state == .held { Button("Freigeben", systemImage: "play.fill") { act { try await $0.release(job.id) } } }
                    if job.state == .queued { Button("Zurückhalten", systemImage: "pause.fill") { act { try await $0.hold(job.id) } } }
                    if job.state == .queued || job.state == .held {
                        Button("Versand abbrechen", systemImage: "xmark", role: .destructive) { act { try await $0.cancel(job.id) } }
                    }
                    if job.state == .ok || job.state == .failed {
                        Button("Beleg öffnen", systemImage: "doc.richtext") { Task { await openBeleg() } }
                    }
                }
            }
            Section("Verlauf") {
                if events.isEmpty { Text("Noch keine Einträge").foregroundStyle(.secondary) }
                ForEach(events) { ev in
                    LabeledContent {
                        Text(ev.date, format: Date.FormatStyle(time: .standard).locale(german)).monospacedDigit()
                    } label: {
                        Text(ev.germanText)
                    }
                }
            }
        }
        .navigationTitle(job.title.isEmpty ? job.to : job.title)
        .navigationBarTitleDisplayMode(.inline)
        .quickLookPreview($belegURL)
        .task(id: "\(job.id)-\(status.activity.lastEventID)") {
            events = ((try? await status.client?.events(jobID: job.id)) ?? []).filter { $0.kind != "hook.result" }
        }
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

// MARK: - Empfangen

struct ReceivedScreen: View {
    @Bindable var status: StatusModel
    @State private var faxes: [ReceivedFax] = []
    @State private var selection: String?
    @State private var loaded = false

    var body: some View {
        NavigationSplitView {
            List(faxes, selection: $selection) { fax in
                NavigationLink(value: fax.id) { ReceivedRow(fax: fax, now: status.now) }
            }
            .overlay {
                if loaded && faxes.isEmpty {
                    ContentUnavailableView("Keine Faxe", systemImage: "tray", description: Text("Empfangene Faxe erscheinen hier."))
                }
            }
            .navigationTitle("Empfangen")
            .refreshable { await reload() }
        } detail: {
            if let id = selection {
                ReceivedDetailScreen(status: status, id: id, fax: faxes.first { $0.id == id }) { await reload() }
            } else {
                ContentUnavailableView("Kein Fax ausgewählt", systemImage: "doc.text.magnifyingglass", description: Text("Wählen Sie ein Fax, um es anzuzeigen."))
            }
        }
        .task(id: status.activity.lastReceivedAt) { await reload() }
        .task(id: status.context?.server) { await reload() }
    }

    private func reload() async {
        guard let client = status.client else { return }
        faxes = (try? await client.received(limit: 300)) ?? faxes
        loaded = true
        if DevFlags.selectFirst, selection == nil { selection = faxes.first?.id }
    }
}

struct ReceivedDetailScreen: View {
    @Bindable var status: StatusModel
    let id: String
    let fax: ReceivedFax?
    let reload: () async -> Void
    @State private var document: PDFDocument?
    @State private var shareURL: URL?
    @State private var message: String?

    var body: some View {
        Group {
            if let document { PDFKitView(document: document).ignoresSafeArea(edges: .bottom).accessibilityLabel("Faxvorschau") }
            else if let message { ContentUnavailableView("Fax nicht verfügbar", systemImage: "exclamationmark.triangle", description: Text(message)) }
            else { ProgressView("Fax wird geladen …") }
        }
        .navigationTitle(fax?.fromNumber.map { "Fax von \($0)" } ?? "Fax")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                if let shareURL { ShareLink(item: shareURL) }
            }
        }
        .task(id: id) {
            document = nil; shareURL = nil; message = nil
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
