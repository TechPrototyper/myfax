import AppKit
import MeinFaxKit
import MeinFaxUI
import QuickLookThumbnailing
import SwiftUI
import UniformTypeIdentifiers

struct SendView: View {
    @Bindable var status: StatusModel
    @Bindable var vm: SendViewModel
    @Bindable var nav: Navigation
    @State private var targeted = false
    @State private var tab: DraftTab = .cover
    @State private var profiles: [Profile] = []
    @FocusState private var recipientFocused: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        Group {
            if case .sent(let jobs) = vm.phase {
                SentConfirmation(status: status, vm: vm, nav: nav, jobs: jobs)
            } else {
                form
            }
        }
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                Button("Neues Fax", systemImage: "square.and.pencil") { vm.reset(); recipientFocused = true }
                    .help("Neues Fax (⌘N)")
            }
        }
        .task(id: vm.previewKey) {
            try? await Task.sleep(for: .milliseconds(500))
            if !Task.isCancelled { await vm.refreshPreview() }
        }
        .task(id: status.context?.server) {
            profiles = (try? await status.client?.profiles()) ?? []
        }
        .onChange(of: vm.draft) { vm.persistRemembered() }
        .fileImporter(isPresented: $nav.importingFiles, allowedContentTypes: [.item], allowsMultipleSelection: true) { result in
            if case .success(let urls) = result { Task { await vm.addFiles(urls) } }
        }
    }

    // MARK: Formular

    private var form: some View {
        Form {
            documentsSection
            Section {
                TextField("Faxnummer", text: $vm.recipientsText, prompt: Text("040 123456"), axis: .vertical)
                    .lineLimit(1...4)
                    .focused($recipientFocused)
                TextField("Betreff", text: $vm.draft.title, prompt: Text("optional"))
            } header: {
                Text("Empfänger")
            } footer: {
                Text("Mehrere Nummern mit Komma oder Zeilenumbruch trennen. Jede Nummer erhält ein eigenes Fax.")
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            Section("Versand") {
                Picker("Deckblatt", selection: $vm.draft.cover.mode) {
                    Text("Automatisch").tag(CoverOptions.Mode.auto)
                    Text("Immer").tag(CoverOptions.Mode.force)
                    Text("Nie").tag(CoverOptions.Mode.off)
                }.pickerStyle(.segmented)
                Picker("Zeitpunkt", selection: Binding(
                    get: { vm.draft.schedule.sendAt == nil ? 0 : 1 },
                    set: { vm.draft.schedule.sendAt = $0 == 0 ? nil : (vm.draft.schedule.sendAt ?? Date().addingTimeInterval(3600)) })) {
                    Text("Sofort").tag(0); Text("Später").tag(1)
                }.pickerStyle(.segmented)
                if let d = vm.draft.schedule.sendAt {
                    DatePicker("Senden am", selection: Binding(get: { d }, set: { vm.draft.schedule.sendAt = $0 }),
                               displayedComponents: [.date, .hourAndMinute])
                }
            }
            advancedSection
        }
        .formStyle(.grouped)
        .dropDestination(for: URL.self) { urls, _ in
            Task { await vm.addFiles(urls.filter(\.isFileURL)) }
            return true
        } isTargeted: { targeted = $0 }
        .overlay { if targeted { DropHighlight() } }
        .safeAreaInset(edge: .bottom, spacing: 0) { ActionBar(vm: vm) }
        .onAppear { recipientFocused = vm.recipientsText.isEmpty && DevSnapshot.directory == nil }
    }

    private var documentsSection: some View {
        Section("Dokumente") {
            if vm.files.isEmpty {
                ContentUnavailableView {
                    Label("Dateien hierher ziehen", systemImage: "arrow.down.doc")
                } description: {
                    Text("PDF, Word, Bilder oder Text")
                } actions: {
                    Button("Dateien auswählen …") { nav.importingFiles = true }
                }
                .frame(maxWidth: .infinity)
            } else {
                ForEach(vm.files) { file in FileRow(file: file) { vm.remove(file.id) } }
                Button("Dateien hinzufügen …", systemImage: "plus") { nav.importingFiles = true }
            }
            ForEach(vm.fileProblems, id: \.self) { WarningLabel($0) }
        }
    }

    // MARK: Weitere Optionen

    private var advancedSection: some View {
        Section {
            Button {
                withAnimation(reduceMotion ? nil : .default) { nav.showAdvancedOptions.toggle() }
            } label: {
                LabeledContent {
                    HStack(spacing: 6) {
                        if !vm.remembered.isEmpty { Text("\(vm.remembered.count) gemerkt") }
                        Image(systemName: "chevron.right").font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                            .rotationEffect(.degrees(nav.showAdvancedOptions ? 90 : 0))
                    }
                } label: {
                    Text("Weitere Optionen")
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityValue(nav.showAdvancedOptions ? "eingeblendet" : "ausgeblendet")
            if nav.showAdvancedOptions {
                Picker("Bereich", selection: $tab) {
                    ForEach(DraftTab.allCases) { Text($0.shortTitle).tag($0) }
                }.pickerStyle(.segmented).labelsHidden()
                tabContent
                Toggle(isOn: Binding(get: { vm.remembered.contains(tab) }, set: { vm.setRemember(tab, $0) })) {
                    Text("Diese Einstellung merken")
                    Text(tab.rememberHint)
                }
            }
        }
    }

    @ViewBuilder private var tabContent: some View {
        switch tab {
        case .cover: CoverTab(draft: $vm.draft)
        case .schedule: ScheduleTab(draft: $vm.draft)
        case .retry: RetryTab(draft: $vm.draft)
        case .notify: NotifyTab(draft: $vm.draft)
        case .delivery: DeliveryTab(draft: $vm.draft, profiles: profiles, lines: status.lines)
        }
    }
}

extension DraftTab {
    var shortTitle: String {
        switch self {
        case .cover: "Deckblatt"; case .schedule: "Zeitplan"; case .retry: "Wiederholung"
        case .notify: "Meldung"; case .delivery: "Versand"
        }
    }
    var rememberHint: String {
        switch self {
        case .cover: "Betreff, Aktenzeichen, z. Hd. und Empfängername gelten nur für dieses Fax und werden nie gemerkt."
        case .schedule: "Gemerkt werden Sendefenster und Zurückhalten, nicht der Zeitpunkt."
        case .retry: "Gilt für alle weiteren Faxe, bis Sie die Option deaktivieren."
        case .notify: "Das Secret wird nie gesichert."
        case .delivery: "Gilt für alle weiteren Faxe, bis Sie die Option deaktivieren."
        }
    }
}

// MARK: - Reiter-Inhalte (jeweils Zeilen des gruppierten Formulars)

private struct CoverTab: View {
    @Binding var draft: SendDraft
    var body: some View {
        TextField("Betreff", text: $draft.cover.subject, prompt: Text(draft.title.isEmpty ? "Betreff auf dem Deckblatt" : draft.title))
        TextField("z. Hd.", text: $draft.cover.attn, prompt: Text("optional"))
        TextField("Aktenzeichen", text: $draft.cover.reference, prompt: Text("optional"))
        TextField("Empfänger", text: $draft.cover.recipientName, prompt: Text("Name oder Behörde"))
        TextField("Hinweis", text: $draft.cover.note, prompt: Text("optional"), axis: .vertical).lineLimit(1...3)
        Toggle("Vertraulichkeitshinweis anzeigen", isOn: $draft.cover.confidential)
    }
}

private struct ScheduleTab: View {
    @Binding var draft: SendDraft
    var body: some View {
        Toggle(isOn: Binding(get: { draft.schedule.notAfter != nil },
                             set: { draft.schedule.notAfter = $0 ? Date().addingTimeInterval(24 * 3600) : nil })) {
            Text("Verfällt nach")
            Text("Wird das Fax bis dahin nicht gesendet, wird es verworfen.")
        }
        if let d = draft.schedule.notAfter {
            DatePicker("Verfällt am", selection: Binding(get: { d }, set: { draft.schedule.notAfter = $0 }),
                       displayedComponents: [.date, .hourAndMinute])
        }
        Toggle("Nur in einem Sendefenster senden", isOn: $draft.schedule.windowEnabled)
        if draft.schedule.windowEnabled {
            DatePicker("Von", selection: minutes($draft.schedule.windowStartMinutes), displayedComponents: .hourAndMinute)
            DatePicker("Bis", selection: minutes($draft.schedule.windowEndMinutes), displayedComponents: .hourAndMinute)
        }
        Toggle(isOn: $draft.schedule.hold) {
            Text("Zurückhalten")
            Text("Das Fax wird erst gesendet, wenn Sie es im Versandprotokoll freigeben.")
        }
    }

    private func minutes(_ b: Binding<Int>) -> Binding<Date> {
        Binding(get: { Calendar.current.date(bySettingHour: b.wrappedValue / 60, minute: b.wrappedValue % 60, second: 0, of: Date()) ?? Date() },
                set: { let c = Calendar.current.dateComponents([.hour, .minute], from: $0); b.wrappedValue = (c.hour ?? 0) * 60 + (c.minute ?? 0) })
    }
}

private struct RetryTab: View {
    @Binding var draft: SendDraft
    var body: some View {
        Stepper(value: $draft.retry.extraAttempts, in: 0...20) {
            LabeledContent("Zusätzliche Versuche", value: "\(draft.retry.extraAttempts)")
        }
        Stepper(value: $draft.retry.intervalMinutes, in: 1...240) {
            LabeledContent("Abstand", value: "\(draft.retry.intervalMinutes) Min.")
            Text("Wiederholt wird, wenn nie eine Verbindung bestand (besetzt, keine Antwort).")
        }
        Toggle(isOn: $draft.retry.retryAfterConnect) {
            Text("Auch nach Verbindungsaufbau wiederholen")
            Text("Ein Abbruch mitten in der Übertragung kann beim Empfänger ein Teilfax hinterlassen.")
        }
        Toggle(isOn: $draft.retry.retryUnknown) {
            Text("Auch bei unklarem Ausgang wiederholen")
            Text("Kann ein Fax doppelt zustellen.")
        }
    }
}

private struct NotifyTab: View {
    @Binding var draft: SendDraft
    private let events: [(String, String)] = [("ok", "Erfolg"), ("failed", "Fehler"), ("expired", "Verfallen"),
                                              ("unknown", "Ausgang unklar"), ("retry", "Wiederholung"), ("started", "Start")]
    var body: some View {
        TextField("Webhook-Adresse", text: $draft.notify.webhookURL, prompt: Text("https://…"))
        SecureField("Webhook-Secret", text: $draft.notify.webhookSecret, prompt: Text("für die Signatur"))
        TextField("Protokolldatei", text: $draft.notify.hookFile, prompt: Text("auf dem Server, zum Beispiel faxe/ergebnis.jsonl"))
        LabeledContent("Melden bei") {
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 130), alignment: .leading)], alignment: .leading, spacing: 6) {
                ForEach(events, id: \.0) { key, title in
                    Toggle(title, isOn: Binding(get: { draft.notify.events.contains(key) },
                                                set: { if $0 { draft.notify.events.insert(key) } else { draft.notify.events.remove(key) } }))
                        .toggleStyle(.checkbox)
                }
            }
        }
    }
}

private struct DeliveryTab: View {
    @Binding var draft: SendDraft
    let profiles: [Profile]
    let lines: [Line]
    var body: some View {
        Picker("Absenderprofil", selection: $draft.delivery.profile) {
            if !profiles.contains(where: { $0.name == draft.delivery.profile }) { Text(draft.delivery.profile).tag(draft.delivery.profile) }
            ForEach(profiles) { Text($0.displayName.isEmpty ? $0.name : "\($0.displayName) (\($0.name))").tag($0.name) }
        }
        Picker("Auflösung", selection: Binding(get: { draft.delivery.resolution ?? "" }, set: { draft.delivery.resolution = $0.isEmpty ? nil : $0 })) {
            Text("Wie im Profil").tag(""); Text("Fein").tag("fine"); Text("Standard (kleiner)").tag("standard")
        }
        Picker("Sendebericht", selection: $draft.delivery.report) {
            Text("Als erste Seite").tag(DeliveryOptions.Report.firstPage)
            Text("Getrennte Datei").tag(DeliveryOptions.Report.separate)
            Text("Kein Bericht").tag(DeliveryOptions.Report.off)
        }
        Picker("Leitung", selection: $draft.delivery.transport) {
            Text("Automatisch").tag("")
            ForEach(lines) { Text($0.name).tag($0.name) }
        }
        Stepper(value: $draft.delivery.priority, in: -5...5) {
            LabeledContent("Priorität", value: draft.delivery.priority.formatted(.number.sign(strategy: .always(includingZero: false))))
        }
    }
}

// MARK: - Bausteine

/// Rahmen in der Akzentfarbe, solange Dateien über dem Formular schweben (wie im Finder).
struct DropHighlight: View {
    var body: some View {
        ContainerRelativeShape().strokeBorder(.tint, lineWidth: 3)
            .background(ContainerRelativeShape().fill(.tint.opacity(0.06)))
            .padding(4).allowsHitTesting(false).accessibilityHidden(true)
    }
}

struct FileRow: View {
    let file: SendViewModel.PendingFile
    let remove: () -> Void
    var body: some View {
        HStack(spacing: 12) {
            FileThumbnail(file: file).frame(width: 32, height: 40).accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text(file.name).lineLimit(1).truncationMode(.middle)
                Text(detail).font(.subheadline).foregroundStyle(.secondary)
            }
            Spacer()
            Button("„\(file.name)“ entfernen", systemImage: "xmark.circle.fill", action: remove)
                .labelStyle(.iconOnly).buttonStyle(.borderless).foregroundStyle(.secondary).help("Entfernen")
        }
        .contextMenu { Button("Entfernen", systemImage: "trash", role: .destructive, action: remove) }
        .accessibilityElement(children: .contain)
    }
    private var detail: String {
        let size = ByteCountFormatter.string(fromByteCount: Int64(file.byteCount), countStyle: .file)
        if let p = file.pages { return "\(pagesGerman(p)) · \(size)" }
        return size
    }
}

struct FileThumbnail: View {
    let file: SendViewModel.PendingFile
    @State private var image: NSImage?
    var body: some View {
        Group {
            if let image { Image(nsImage: image).resizable().scaledToFit() }
            else { Image(nsImage: NSWorkspace.shared.icon(for: UTType(filenameExtension: (file.name as NSString).pathExtension) ?? .data)).resizable().scaledToFit() }
        }
        .task(id: file.id) {
            guard let url = file.url else { return }
            let req = QLThumbnailGenerator.Request(fileAt: url, size: CGSize(width: 32, height: 40), scale: 2, representationTypes: .thumbnail)
            image = try? await QLThumbnailGenerator.shared.generateBestRepresentation(for: req).nsImage
        }
    }
}

/// Schwebende Aktionsleiste: Probelauf, Hinweise und die Sendetaste. Gesendet wird nur über diese Taste
/// oder den gleichnamigen Menübefehl (⌘↩).
struct ActionBar: View {
    @Bindable var vm: SendViewModel

    var body: some View {
        HStack(alignment: .center, spacing: 16) {
            VStack(alignment: .leading, spacing: 4) {
                if case .failed(let msg) = vm.phase { ErrorLabel(msg) }
                if let p = vm.preview {
                    Label(previewText(p), systemImage: "doc.text.magnifyingglass").foregroundStyle(.secondary)
                    ForEach(p.warnings, id: \.self) { WarningLabel($0) }
                } else if let err = vm.previewError {
                    WarningLabel(err)
                }
                ForEach(vm.warnings, id: \.self) { WarningLabel($0) }
                if !vm.files.isEmpty || !vm.recipientsText.isEmpty, let first = vm.issues.first {
                    Text(first.description).foregroundStyle(.secondary)
                }
            }
            .font(.callout)
            Spacer(minLength: 0)
            if vm.phase == .sending {
                ProgressView().controlSize(.small)
                Text("Wird übergeben …").foregroundStyle(.secondary)
            }
            Button(vm.sendTitle, systemImage: "paperplane.fill") { Task { await vm.send() } }
                .buttonStyle(.borderedProminent).controlSize(.large)
                .disabled(!vm.canSend)
                .help("\(vm.sendTitle) (⌘↩)")
        }
        .padding(.leading, 18).padding(.trailing, 12).padding(.vertical, 12)
        .frame(maxWidth: 720)
        .glassEffect(.regular, in: .rect(cornerRadius: 22))
        .padding(.horizontal, 20).padding(.bottom, 14).padding(.top, 6)
    }

    private func previewText(_ p: DryRun) -> String {
        var s = pagesGerman(p.pages)
        s += p.coverAdded ? " inkl. Deckblatt" : ""
        if let b = p.faxBytesEstimate { s += " · ca. \(ByteCountFormatter.string(fromByteCount: Int64(b), countStyle: .file)) Faxdaten" }
        return s + " · über \(p.transport)"
    }
}

// MARK: - Nach dem Senden

struct SentConfirmation: View {
    @Bindable var status: StatusModel
    @Bindable var vm: SendViewModel
    @Bindable var nav: Navigation
    let jobs: [Job]
    @State private var live: [Job] = []
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        ContentUnavailableView {
            Label {
                Text(title)
            } icon: {
                Image(systemName: allDone ? (anyFailed ? "xmark.octagon.fill" : "checkmark.circle.fill") : "paperplane.circle.fill")
                    .foregroundStyle(allDone ? (anyFailed ? AnyShapeStyle(.red) : AnyShapeStyle(.green)) : AnyShapeStyle(.tint))
                    .symbolEffect(.pulse, isActive: !allDone && !reduceMotion)
            }
        } description: {
            VStack(spacing: 10) {
                if let sending = status.activity.sending, current.contains(where: { $0.id == sending.jobID }) {
                    SendCard(sending: sending)
                }
                ForEach(current) { JobRow(job: $0, now: status.now) }
            }
            .foregroundStyle(.primary)
            .frame(maxWidth: 460)
            .padding(.top, 8)
        } actions: {
            Button("Neues Fax") { vm.reset() }.buttonStyle(.borderedProminent).keyboardShortcut(.defaultAction)
            Button("Im Versandprotokoll zeigen") { nav.selectedJob = jobs.first?.id; nav.section = .sent }
        }
        .task(id: jobs.map(\.id)) {
            live = jobs
            while !Task.isCancelled, !live.allSatisfy({ $0.state.isTerminal }) {
                try? await Task.sleep(for: .seconds(1))
                if let client = status.client {
                    var next: [Job] = []
                    for j in jobs { next.append((try? await client.job(j.id)) ?? j) }
                    live = next
                }
            }
        }
    }

    private var current: [Job] { live.isEmpty ? jobs : live }
    private var allDone: Bool { current.allSatisfy { $0.state.isTerminal } }
    private var anyFailed: Bool { current.contains { [.failed, .unknown, .expired].contains($0.state) } }
    private var title: String {
        let n = jobs.count
        if !allDone { return n == 1 ? "Fax wird gesendet" : "\(n) Faxe werden gesendet" }
        return anyFailed ? "Nicht alles wurde gesendet" : (n == 1 ? "Fax gesendet" : "\(n) Faxe gesendet")
    }
}
