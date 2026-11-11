import AppKit
import MeinFaxKit
import MeinFaxUI
import PDFKit
import SwiftUI
import UniformTypeIdentifiers

// MARK: - Versandprotokoll

struct SentLogView: View {
    @Bindable var status: StatusModel
    @Bindable var nav: Navigation
    @State private var jobs: [Job] = []
    @State private var filter: Filter = .all
    @State private var search = ""
    @State private var loaded = false
    @State private var error: String?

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
        }.filter { search.isEmpty || $0.to.contains(search) || $0.title.localizedCaseInsensitiveContains(search) }
    }

    var body: some View {
        HSplitView {
            VStack(spacing: 0) {
                HStack {
                    Picker("", selection: $filter) { ForEach(Filter.allCases) { Text($0.rawValue).tag($0) } }
                        .pickerStyle(.segmented).labelsHidden().frame(maxWidth: 320)
                    Spacer()
                }.padding(12)
                if let error { Label(error, systemImage: "exclamationmark.triangle.fill").foregroundStyle(.orange).padding(.horizontal, 12) }
                List(shown, selection: $nav.selectedJob) { job in
                    JobRow(job: job, now: status.now).tag(job.id).padding(.vertical, 3)
                }
                .overlay { if loaded && shown.isEmpty { ContentUnavailableView("Keine Faxe", systemImage: "tray", description: Text("Hier erscheint das Versandprotokoll.")) } }
            }
            .frame(minWidth: 340, idealWidth: 420, maxHeight: .infinity)
            Group {
                if let id = nav.selectedJob, let job = jobs.first(where: { $0.id == id }) {
                    JobDetail(status: status, job: job) { await reload() }
                } else {
                    ContentUnavailableView("Kein Fax ausgewählt", systemImage: "paperplane", description: Text("Wählen Sie links ein Fax, um Verlauf und Beleg zu sehen."))
                }
            }.frame(minWidth: 320)
        }
        .searchable(text: $search, prompt: "Nummer oder Betreff")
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

struct JobDetail: View {
    @Bindable var status: StatusModel
    let job: Job
    let reload: () async -> Void
    @State private var events: [FaxEvent] = []
    @State private var busy = false
    @State private var message: String?

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                HStack(spacing: 12) {
                    Image(systemName: Self.symbol(job.state)).font(.system(size: 34)).foregroundStyle(Self.color(job.state))
                    VStack(alignment: .leading) {
                        Text(job.title.isEmpty ? "Fax an \(job.to)" : job.title).font(.title3.weight(.semibold))
                        Text(Self.stateText(job)).foregroundStyle(.secondary)
                    }
                }
                if job.failureKind == .afterConnect {
                    Label("Die Übertragung brach nach dem Verbindungsaufbau ab. Der Empfänger kann ein Teilfax erhalten haben.", systemImage: "exclamationmark.triangle.fill")
                        .font(.callout).foregroundStyle(.orange)
                }
                Card {
                    Grid(alignment: .leading, horizontalSpacing: 18, verticalSpacing: 8) {
                        row("An", job.to)
                        row("Seiten", job.pages.map(String.init) ?? "–")
                        row("Erstellt", job.createdDate.formatted(Date.FormatStyle(date: .abbreviated, time: .shortened).locale(Locale(identifier: "de_DE"))))
                        row("Versuche", "\(job.attempt)")
                        row("Leitung", job.transport ?? "–")
                        if let r = job.reasonText { row("Ergebnis", r) }
                        if let d = job.durationSeconds { row("Dauer", String(format: "%.0f s", d)) }
                        if let e = job.error, job.state != .ok, e != job.reasonText { row("Hinweis", e) }
                    }
                }
                actions
                if let message { Text(message).font(.callout).foregroundStyle(.red) }
                SectionTitle("Verlauf")
                VStack(alignment: .leading, spacing: 6) {
                    ForEach(events) { ev in
                        HStack(alignment: .firstTextBaseline) {
                            Text(ev.date, format: .dateTime.hour().minute().second()).font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                            Text(Self.eventText(ev)).font(.callout)
                        }
                    }
                }
            }.padding(20)
        }
        .task(id: "\(job.id)-\(status.activity.lastEventID)") {
            events = ((try? await status.client?.events(jobID: job.id)) ?? []).filter { $0.kind != "hook.result" }
        }
    }

    @ViewBuilder private var actions: some View {
        HStack {
            if job.state == .ok || job.state.isTerminal {
                Button("Beleg öffnen", systemImage: "doc.richtext") { Task { await openFile(job.state == .ok ? .archive : .report) } }
            }
            if [.failed, .cancelled, .expired].contains(job.state) {
                Button("Erneut senden", systemImage: "arrow.clockwise") { act { _ = try await $0.resubmit(job.id) } }
            }
            if job.state == .unknown {
                Button("Trotzdem erneut senden …", systemImage: "arrow.clockwise") { act { _ = try await $0.resubmit(job.id, force: true) } }
                    .help("Der Ausgang ist unklar; ein erneutes Senden kann doppelt zustellen.")
            }
            if job.state == .held { Button("Freigeben", systemImage: "play.fill") { act { _ = try await $0.release(job.id) } } }
            if job.state == .queued {
                Button("Zurückhalten", systemImage: "pause.fill") { act { _ = try await $0.hold(job.id) } }
                Button("Abbrechen", systemImage: "xmark", role: .destructive) { act { _ = try await $0.cancel(job.id) } }
            }
        }.disabled(busy)
    }

    private func row(_ k: String, _ v: String) -> some View {
        GridRow { Text(k).foregroundStyle(.secondary); Text(v).textSelection(.enabled) }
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

    static func symbol(_ s: JobState) -> String {
        switch s {
        case .ok: "checkmark.circle.fill"; case .failed: "xmark.octagon.fill"; case .running: "paperplane.circle.fill"
        case .queued: "clock.fill"; case .held: "pause.circle.fill"; case .cancelled, .expired: "slash.circle.fill"
        default: "questionmark.circle.fill"
        }
    }
    static func color(_ s: JobState) -> Color {
        switch s { case .ok: .green; case .failed: .red; case .running, .queued: .blue; case .unknown: .orange; default: .secondary }
    }
    static func stateText(_ j: Job) -> String {
        switch j.state {
        case .ok: "Gesendet"; case .failed: "Fehlgeschlagen"; case .running: "Wird gesendet"
        case .queued: "Wartet auf den Versand"; case .held: "Zurückgehalten"; case .cancelled: "Abgebrochen"
        case .expired: "Verfallen, nie gesendet"; case .unknown: "Ausgang unklar"; case .unrecognized: "–"
        }
    }
    static func eventText(_ ev: FaxEvent) -> String {
        switch ev.kind {
        case "job.submitted": return "Übergeben"
        case "job.started": return "Versuch \(ev.data["attempt"]?.int ?? 1) gestartet"
        case "job.phase": return (ev.phase?.germanLabel ?? "Phase") + (ev.progress.map { " · \($0) %" } ?? "")
        case "job.retry": return "Wiederholung eingeplant"
        case "job.delayed": return "Verzögert: \(ev.data["reason"]?.string ?? "Leitung nicht verfügbar")"
        case "job.finished": return "Beendet: \(ev.data["state"]?.string ?? "–")"
        case "job.state": return "Zustand: \(ev.data["state"]?.string ?? "–")"
        default: return ev.kind
        }
    }
}

// MARK: - Empfangsprotokoll

struct ReceivedLogView: View {
    @Bindable var status: StatusModel
    @Bindable var nav: Navigation
    @State private var faxes: [ReceivedFax] = []
    private var selected: String? { nav.selectedReceived }
    @State private var document: PDFDocument?
    @State private var loaded = false
    @State private var message: String?

    var body: some View {
        HSplitView {
            List(faxes, selection: $nav.selectedReceived) { fax in
                HStack(spacing: 10) {
                    Circle().fill(fax.ack ? .clear : Color.blue).frame(width: 9, height: 9)
                    VStack(alignment: .leading, spacing: 1) {
                        Text(fax.fromNumber.map { "Von \($0)" } ?? "Unbekannter Absender").font(.body.weight(fax.ack ? .regular : .semibold))
                        Text("\(fax.pages ?? 0) \(fax.pages == 1 ? "Seite" : "Seiten")").font(.caption).foregroundStyle(.secondary)
                    }
                    Spacer()
                    Text(relativeGerman(fax.date, now: status.now)).font(.caption).foregroundStyle(.tertiary)
                }.tag(fax.id).padding(.vertical, 3)
            }
            .frame(minWidth: 300, idealWidth: 340, maxHeight: .infinity)
            .overlay { if loaded && faxes.isEmpty { ContentUnavailableView("Keine Faxe empfangen", systemImage: "tray", description: Text("Eingegangene Faxe erscheinen hier.")) } }
            Group {
                if let document {
                    PDFPreview(document: document)
                } else {
                    ContentUnavailableView("Kein Fax ausgewählt", systemImage: "doc.text.magnifyingglass")
                }
            }.frame(minWidth: 360)
        }
        .toolbar {
            ToolbarItemGroup {
                Button("Gelesen", systemImage: "checkmark.circle") { Task { await markRead() } }.disabled(current == nil || current?.ack == true)
                Button("Sichern …", systemImage: "square.and.arrow.down") { save() }.disabled(document == nil)
            }
        }
        .task(id: status.activity.lastReceivedAt) { await reload() }
        .task(id: status.context?.server) { await reload() }
        .task(id: selected) { await loadSelected() }
        .safeAreaInset(edge: .bottom) { if let message { Text(message).font(.callout).foregroundStyle(.red).padding(8) } }
    }

    private var current: ReceivedFax? { faxes.first { $0.id == selected } }

    private func reload() async {
        guard let client = status.client else { return }
        faxes = (try? await client.received(limit: 300)) ?? faxes
        loaded = true
    }

    private func loadSelected() async {
        guard let id = selected, let client = status.client else { document = nil; return }
        do {
            document = PDFDocument(data: try await client.receivedFile(id)); message = nil
            if current?.ack == false { await markRead() }
        } catch { message = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription }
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
