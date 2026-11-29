import AppKit
import MeinFaxKit
import MeinFaxUI
import PDFKit
import SwiftUI
import UniformTypeIdentifiers

private let german = Locale(identifier: "de_DE")

// MARK: - Versandprotokoll

struct SentLogView: View {
    @Bindable var status: StatusModel
    @Bindable var nav: Navigation
    @State private var jobs: [Job] = []
    @State private var filter: Filter = .all
    @State private var search = ""
    @State private var loaded = false
    @State private var error: String?
    @State private var sortOrder = [KeyPathComparator(\Job.created, order: .reverse)]

    enum Filter: String, CaseIterable, Identifiable {
        case all = "Alle", open = "Offen", failed = "Fehlgeschlagen"
        var id: String { rawValue }
    }

    private var shown: [Job] {
        jobs.filter { j in
            switch filter {
            case .all: true
            case .open: [.queued, .held, .running].contains(j.state)
            case .failed: [.failed, .unknown, .expired].contains(j.state)
            }
        }
        .filter { search.isEmpty || $0.to.contains(search) || $0.title.localizedCaseInsensitiveContains(search) }
        .sorted(using: sortOrder)
    }

    private var selectedJob: Job? { nav.selectedJob.flatMap { id in jobs.first { $0.id == id } } }

    var body: some View {
        Table(shown, selection: $nav.selectedJob, sortOrder: $sortOrder) {
            TableColumn("Betreff", value: \.displayTitle) { job in
                Label { Text(job.displayTitle) } icon: { JobStateIcon(job.state) }
                    .accessibilityElement(children: .combine)
            }
            .width(min: 130, ideal: 220)
            TableColumn("Empfänger", value: \.to) { Text($0.to).monospacedDigit() }
                .width(min: 96, ideal: 112, max: 150)
            TableColumn("Status", value: \.stateTitle) { Text($0.stateTitle).foregroundStyle(.secondary) }
                .width(min: 90, ideal: 120)
            TableColumn("Erstellt", value: \.created) { job in
                Text(job.createdDate, format: Date.FormatStyle().day(.twoDigits).month(.twoDigits).year(.twoDigits).hour().minute().locale(german))
                    .monospacedDigit().foregroundStyle(.secondary)
                    .help(relativeGerman(job.createdDate, now: status.now))
            }
            .width(min: 104, ideal: 108, max: 130)
        }
        .overlay {
            if let error, jobs.isEmpty {
                ContentUnavailableView("Versandprotokoll nicht verfügbar", systemImage: "exclamationmark.triangle", description: Text(error))
            } else if loaded && jobs.isEmpty {
                ContentUnavailableView("Keine Faxe", systemImage: "paperplane", description: Text("Gesendete und geplante Faxe erscheinen hier."))
            } else if loaded && shown.isEmpty {
                if search.isEmpty {
                    ContentUnavailableView("Keine Treffer", systemImage: "line.3.horizontal.decrease.circle", description: Text("Kein Fax passt zum Filter „\(filter.rawValue)“."))
                } else {
                    ContentUnavailableView.search(text: search)
                }
            }
        }
        .inspector(isPresented: $nav.showJobInspector) {
            Group {
                if let job = selectedJob {
                    JobDetail(status: status, job: job) { await reload() }
                } else {
                    ContentUnavailableView("Kein Fax ausgewählt", systemImage: "paperplane", description: Text("Wählen Sie ein Fax, um Verlauf und Beleg zu sehen."))
                }
            }
            .inspectorColumnWidth(min: 270, ideal: 300, max: 440)
        }
        .toolbar {
            ToolbarItem(placement: .principal) {
                Picker("Filter", selection: $filter) { ForEach(Filter.allCases) { Text($0.rawValue).tag($0) } }
                    .pickerStyle(.segmented).help("Versandprotokoll filtern")
            }
            ToolbarItem(placement: .primaryAction) {
                Button("Informationen", systemImage: "sidebar.trailing") { nav.showJobInspector.toggle() }
                    .help(nav.showJobInspector ? "Informationen ausblenden" : "Informationen einblenden")
            }
        }
        .searchable(text: $search, prompt: "Nummer oder Betreff")
        .navigationSubtitle(loaded ? "\(shown.count) \(shown.count == 1 ? "Fax" : "Faxe")" : "")
        .task(id: status.activity.lastEventID) { await reload() }
        .task(id: status.context?.server) { await reload() }
    }

    private func reload() async {
        guard let client = status.client else { return }
        do {
            var f = JobFilter(); f.limit = 300
            jobs = try await client.jobs(f); error = nil
        } catch { self.error = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription }
        loaded = true
    }
}

/// Informationen zu einem Auftrag im Inspektor: Kopf, Details, Aktionen, Verlauf.
struct JobDetail: View {
    @Bindable var status: StatusModel
    let job: Job
    let reload: () async -> Void
    @State private var events: [FaxEvent] = []
    @State private var busy = false
    @State private var message: String?
    @State private var confirmingForce = false

    var body: some View {
        Form {
            Section {
                HStack(spacing: 12) {
                    JobStateIcon(job.state).font(.largeTitle)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(job.displayTitle).font(.headline).textSelection(.enabled)
                        Text(job.stateTitle).foregroundStyle(.secondary)
                    }
                }
                .accessibilityElement(children: .combine)
                if job.failureKind == .afterConnect {
                    WarningLabel("Die Übertragung brach nach dem Verbindungsaufbau ab. Der Empfänger kann ein Teilfax erhalten haben.")
                }
                if let message { ErrorLabel(message) }
            }
            Section("Details") {
                row("An", job.to)
                row("Seiten", job.pages.map(String.init) ?? "–")
                row("Erstellt", job.createdDate.formatted(Date.FormatStyle(date: .abbreviated, time: .shortened).locale(german)))
                row("Versuche", "\(job.attempt)")
                row("Leitung", job.transport ?? "–")
                if let r = job.reasonText { row("Ergebnis", r) }
                if let d = job.durationSeconds {
                    row("Dauer", Duration.seconds(d.rounded()).formatted(.units(allowed: [.minutes, .seconds], width: .abbreviated).locale(german)))
                }
                if let e = job.error, job.state != .ok, e != job.reasonText { row("Hinweis", e) }
            }
            if hasActions {
                Section {
                    VStack(alignment: .leading, spacing: 8) { actions }.disabled(busy)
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
        .formStyle(.grouped)
        .confirmationDialog("Fax an \(job.to) trotzdem erneut senden?", isPresented: $confirmingForce) {
            Button("Erneut senden") { act { _ = try await $0.resubmit(job.id, force: true) } }
            Button("Abbrechen", role: .cancel) {}
        } message: {
            Text("Der Ausgang des ersten Versuchs ist unklar. Ein erneutes Senden kann das Fax doppelt zustellen.")
        }
        .task(id: "\(job.id)-\(status.activity.lastEventID)") {
            events = ((try? await status.client?.events(jobID: job.id)) ?? []).filter { $0.kind != "hook.result" }
        }
    }

    private var hasActions: Bool { job.state.isTerminal || job.state == .held || job.state == .queued }

    @ViewBuilder private var actions: some View {
        if job.state == .ok || job.state.isTerminal {
            Button("Beleg öffnen", systemImage: "doc.richtext") { Task { await openFile(job.state == .ok ? .archive : .report) } }
        }
        if [.failed, .cancelled, .expired].contains(job.state) {
            Button("Erneut senden", systemImage: "arrow.clockwise") { act { _ = try await $0.resubmit(job.id) } }
        }
        if job.state == .unknown {
            Button("Trotzdem erneut senden …", systemImage: "arrow.clockwise") { confirmingForce = true }
                .help("Der Ausgang ist unklar; ein erneutes Senden kann doppelt zustellen.")
        }
        if job.state == .held { Button("Freigeben", systemImage: "play.fill") { act { _ = try await $0.release(job.id) } } }
        if job.state == .queued {
            Button("Zurückhalten", systemImage: "pause.fill") { act { _ = try await $0.hold(job.id) } }
            Button("Versand abbrechen", systemImage: "xmark", role: .destructive) { act { _ = try await $0.cancel(job.id) } }
        }
    }

    private func row(_ k: String, _ v: String) -> some View {
        LabeledContent(k) { Text(v).textSelection(.enabled).multilineTextAlignment(.trailing) }
    }

    private func act(_ op: @escaping @Sendable (FaxClient) async throws -> Void) {
        guard let client = status.client else { return }
        busy = true
        Task {
            do { try await op(client); message = nil } catch { message = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription }
            busy = false
            await reload()
        }
    }

    private func openFile(_ kind: JobFileKind) async {
        guard let client = status.client else { return }
        do {
            let data = try await client.file(job.id, kind: kind)
            let url = FileManager.default.temporaryDirectory.appending(path: "Fax-\(job.to)-\(job.id.prefix(6)).pdf")
            try data.write(to: url)
            NSWorkspace.shared.open(url)
        } catch { message = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription }
    }
}

// MARK: - Empfangsprotokoll

struct ReceivedLogView: View {
    @Bindable var status: StatusModel
    @Bindable var nav: Navigation
    @State private var faxes: [ReceivedFax] = []
    private var selected: String? { nav.selectedReceived }
    @State private var document: PDFDocument?
    @State private var shareURL: URL?
    @State private var loaded = false
    @State private var message: String?

    var body: some View {
        HSplitView {
            List(faxes, selection: $nav.selectedReceived) { fax in
                ReceivedRow(fax: fax, now: status.now).tag(fax.id).padding(.vertical, 2)
            }
            .overlay {
                if loaded && faxes.isEmpty {
                    ContentUnavailableView("Keine Faxe", systemImage: "tray", description: Text("Empfangene Faxe erscheinen hier."))
                }
            }
            .frame(minWidth: 260, idealWidth: 320, maxWidth: 420, maxHeight: .infinity)
            Group {
                if let message {
                    ContentUnavailableView("Fax nicht verfügbar", systemImage: "exclamationmark.triangle", description: Text(message))
                } else if let document {
                    PDFPreview(document: document)
                        .accessibilityLabel("Faxvorschau")
                } else {
                    ContentUnavailableView("Kein Fax ausgewählt", systemImage: "doc.text.magnifyingglass", description: Text("Wählen Sie ein Fax, um es anzuzeigen."))
                }
            }
            .frame(minWidth: 380, maxWidth: .infinity, maxHeight: .infinity)
        }
        .toolbar {
            ToolbarItemGroup(placement: .primaryAction) {
                Button("Als gelesen markieren", systemImage: "envelope.open") { Task { await markRead() } }
                    .disabled(current == nil || current?.ack == true)
                    .help("Als gelesen markieren")
                Button("Sichern …", systemImage: "square.and.arrow.down") { save() }
                    .disabled(document == nil)
                    .keyboardShortcut("s")
                    .help("Fax als PDF sichern (⌘S)")
                if let shareURL {
                    ShareLink(item: shareURL).help("Teilen")
                } else {
                    Button("Teilen", systemImage: "square.and.arrow.up") {}.disabled(true)
                }
            }
        }
        .navigationSubtitle(status.unread > 0 ? "\(status.unread) ungelesen" : "")
        .task(id: status.activity.lastReceivedAt) { await reload() }
        .task(id: status.context?.server) { await reload() }
        .task(id: selected) { await loadSelected() }
    }

    private var current: ReceivedFax? { faxes.first { $0.id == selected } }

    private func reload() async {
        guard let client = status.client else { return }
        faxes = (try? await client.received(limit: 300)) ?? faxes
        loaded = true
    }

    private func loadSelected() async {
        guard let id = selected, let client = status.client else { document = nil; shareURL = nil; message = nil; return }
        do {
            let data = try await client.receivedFile(id)
            document = PDFDocument(data: data); message = nil
            let url = FileManager.default.temporaryDirectory.appending(path: "Fax-empfangen-\(id.prefix(8)).pdf")
            shareURL = (try? data.write(to: url)) != nil ? url : nil
            if current?.ack == false { await markRead() }
        } catch {
            document = nil; shareURL = nil
            message = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
        }
    }

    private func markRead() async {
        guard let id = selected, let client = status.client else { return }
        _ = try? await client.acknowledge(id)
        await reload(); await status.refresh()
    }

    private func save() {
        guard let document, let data = document.dataRepresentation() else { return }
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.pdf]
        panel.nameFieldStringValue = "Fax-\(current?.fromNumber ?? "empfangen").pdf"
        if panel.runModal() == .OK, let url = panel.url { try? data.write(to: url) }
    }
}

struct PDFPreview: NSViewRepresentable {
    let document: PDFDocument
    func makeNSView(context: Context) -> PDFView {
        let v = PDFView(); v.autoScales = true; v.displayMode = .singlePageContinuous; v.displaysPageBreaks = true; return v
    }
    func updateNSView(_ v: PDFView, context: Context) { if v.document !== document { v.document = document } }
}
