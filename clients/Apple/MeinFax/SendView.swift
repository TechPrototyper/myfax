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
    @State private var importing = false
    @State private var tab: DraftTab = .cover
    @State private var showAdvanced = false
    @State private var profiles: [Profile] = []

    var body: some View {
        Group {
            if case .sent(let jobs) = vm.phase {
                SentConfirmation(status: status, vm: vm, nav: nav, jobs: jobs)
            } else {
                form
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
    }

    // MARK: Formular

    private var form: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 22) {
                filesSection
                recipientSection
                optionsSection
                advancedSection
            }
            .padding(.horizontal, 32).padding(.vertical, 24)
            .frame(maxWidth: 760)
            .frame(maxWidth: .infinity)
        }
        .scrollContentBackground(.hidden)
        .dropDestination(for: URL.self) { urls, _ in
            Task { await vm.addFiles(urls.filter(\.isFileURL)) }
            return true
        } isTargeted: { targeted = $0 }
        .overlay { if targeted && !vm.files.isEmpty { DropHighlight() } }
        .safeAreaInset(edge: .bottom) { ActionBar(vm: vm, status: status) }
        .fileImporter(isPresented: $importing, allowedContentTypes: [.item], allowsMultipleSelection: true) { result in
            if case .success(let urls) = result { Task { await vm.addFiles(urls) } }
        }
    }

    private var filesSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            if vm.files.isEmpty {
                DropZone(targeted: targeted) { importing = true }
            } else {
                ForEach(vm.files) { file in FileCard(file: file) { vm.remove(file.id) } }
                Button("Weitere Dateien hinzufügen …", systemImage: "plus.circle") { importing = true }
                    .buttonStyle(.link)
            }
            ForEach(vm.fileProblems, id: \.self) { Label($0, systemImage: "exclamationmark.triangle.fill").font(.callout).foregroundStyle(.orange) }
        }
    }

    private var recipientSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            SectionTitle("Empfänger")
            Card {
                VStack(alignment: .leading, spacing: 10) {
                    TextField("Faxnummer", text: $vm.recipientsText, axis: .vertical)
                        .lineLimit(1...4).textFieldStyle(.plain).font(.title3)
                    Divider()
                    TextField("Betreff (optional)", text: $vm.draft.title).textFieldStyle(.plain)
                }
            }
            Text("Mehrere Nummern mit Komma oder Zeilenumbruch trennen. Jede Nummer erhält ein eigenes Fax.")
                .font(.caption).foregroundStyle(.secondary)
        }
    }

    private var optionsSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            SectionTitle("Versand")
            Card {
                VStack(alignment: .leading, spacing: 14) {
                    LabeledRow("Deckblatt") {
                        Picker("", selection: $vm.draft.cover.mode) {
                            Text("Automatisch").tag(CoverOptions.Mode.auto)
                            Text("Immer").tag(CoverOptions.Mode.force)
                            Text("Nie").tag(CoverOptions.Mode.off)
                        }.pickerStyle(.segmented).labelsHidden().frame(maxWidth: 300)
                    }
                    Divider()
                    LabeledRow("Zeitpunkt") {
                        HStack {
                            Picker("", selection: Binding(
                                get: { vm.draft.schedule.sendAt == nil ? 0 : 1 },
                                set: { vm.draft.schedule.sendAt = $0 == 0 ? nil : (vm.draft.schedule.sendAt ?? Date().addingTimeInterval(3600)) })) {
                                Text("Sofort").tag(0); Text("Später").tag(1)
                            }.pickerStyle(.segmented).labelsHidden().frame(width: 160)
                            if let d = vm.draft.schedule.sendAt {
                                DatePicker("", selection: Binding(get: { d }, set: { vm.draft.schedule.sendAt = $0 }),
                                           displayedComponents: [.date, .hourAndMinute]).labelsHidden()
                            }
                        }
                    }
                }
            }
        }
    }

    // MARK: Reiter

    private var advancedSection: some View {
        DisclosureGroup(isExpanded: $showAdvanced) {
            VStack(alignment: .leading, spacing: 14) {
                Picker("", selection: $tab) {
                    ForEach(DraftTab.allCases) { Text($0.shortTitle).tag($0) }
                }.pickerStyle(.segmented).labelsHidden()
                Card {
                    VStack(alignment: .leading, spacing: 12) {
                        tabContent
                        Divider()
                        Toggle("Diese Einstellung merken", isOn: Binding(
                            get: { vm.remembered.contains(tab) }, set: { vm.setRemember(tab, $0) }))
                        Text(tab.rememberHint).font(.caption).foregroundStyle(.secondary)
                    }
                }
            }
            .padding(.top, 10)
        } label: {
            HStack {
                Text("Weitere Einstellungen").font(.headline)
                if !vm.remembered.isEmpty {
                    Text("\(vm.remembered.count) gemerkt").font(.caption).padding(.horizontal, 7).padding(.vertical, 2)
                        .background(.blue.opacity(0.12), in: Capsule()).foregroundStyle(.blue)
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
        case .retry: "Gilt für alle weiteren Faxe, bis Sie es abwählen."
        case .notify: "Das Secret wird nie gespeichert."
        case .delivery: "Gilt für alle weiteren Faxe, bis Sie es abwählen."
        }
    }
}

// MARK: - Reiter-Inhalte

private struct CoverTab: View {
    @Binding var draft: SendDraft
    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            TextField("Betreff", text: $draft.cover.subject, prompt: Text(draft.title.isEmpty ? "Betreff auf dem Deckblatt" : draft.title))
            TextField("z. Hd.", text: $draft.cover.attn)
            TextField("Aktenzeichen", text: $draft.cover.reference)
            TextField("Empfänger (Name/Behörde)", text: $draft.cover.recipientName)
            TextField("Hinweis", text: $draft.cover.note, axis: .vertical).lineLimit(1...3)
            Toggle("Vertraulichkeitshinweis anzeigen", isOn: $draft.cover.confidential)
        }.textFieldStyle(.roundedBorder)
    }
}

private struct ScheduleTab: View {
    @Binding var draft: SendDraft
    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            OptionalDate(title: "Verfällt nach", date: $draft.schedule.notAfter, offset: 24 * 3600)
            Text("Wird das Fax bis dahin nicht gesendet, wird es verworfen.").font(.caption).foregroundStyle(.secondary)
            Divider()
            Toggle("Nur in einem Sendefenster senden", isOn: $draft.schedule.windowEnabled)
            if draft.schedule.windowEnabled {
                HStack {
                    DatePicker("von", selection: minutes($draft.schedule.windowStartMinutes), displayedComponents: .hourAndMinute)
                    DatePicker("bis", selection: minutes($draft.schedule.windowEndMinutes), displayedComponents: .hourAndMinute)
                }
            }
            Divider()
            Toggle("Zurückhalten (nicht automatisch senden)", isOn: $draft.schedule.hold)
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
        VStack(alignment: .leading, spacing: 12) {
            Stepper("Zusätzliche Versuche: \(draft.retry.extraAttempts)", value: $draft.retry.extraAttempts, in: 0...20)
            Stepper("Abstand: \(draft.retry.intervalMinutes) Minuten", value: $draft.retry.intervalMinutes, in: 1...240)
            Text("Wiederholt wird, wenn nie eine Verbindung bestand (besetzt, keine Antwort).").font(.caption).foregroundStyle(.secondary)
            Divider()
            Toggle("Auch nach Verbindungsaufbau wiederholen", isOn: $draft.retry.retryAfterConnect)
            Label("Ein Abbruch mitten in der Übertragung kann beim Empfänger ein Teilfax hinterlassen.", systemImage: "exclamationmark.triangle.fill")
                .font(.caption).foregroundStyle(.orange)
            Toggle("Auch bei unklarem Ausgang wiederholen", isOn: $draft.retry.retryUnknown)
            Label("Kann ein Fax doppelt zustellen.", systemImage: "exclamationmark.triangle.fill").font(.caption).foregroundStyle(.orange)
        }
    }
}

private struct NotifyTab: View {
    @Binding var draft: SendDraft
    private let events: [(String, String)] = [("ok", "Erfolg"), ("failed", "Fehler"), ("expired", "Verfallen"),
                                              ("unknown", "Ausgang unklar"), ("retry", "Wiederholung"), ("started", "Start")]
    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            TextField("Webhook-Adresse", text: $draft.notify.webhookURL, prompt: Text("https://…"))
            SecureField("Webhook-Secret (Signatur)", text: $draft.notify.webhookSecret)
            TextField("Protokolldatei auf dem Server", text: $draft.notify.hookFile, prompt: Text("zum Beispiel faxe/ergebnis.jsonl"))
            Text("Melden bei:").font(.callout).padding(.top, 4)
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 150), alignment: .leading)], alignment: .leading) {
                ForEach(events, id: \.0) { key, title in
                    Toggle(title, isOn: Binding(get: { draft.notify.events.contains(key) },
                                                set: { if $0 { draft.notify.events.insert(key) } else { draft.notify.events.remove(key) } }))
                }
            }
        }.textFieldStyle(.roundedBorder)
    }
}

private struct DeliveryTab: View {
    @Binding var draft: SendDraft
    let profiles: [Profile]
    let lines: [Line]
    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            LabeledRow("Absenderprofil") {
                Picker("", selection: $draft.delivery.profile) {
                    if !profiles.contains(where: { $0.name == draft.delivery.profile }) { Text(draft.delivery.profile).tag(draft.delivery.profile) }
                    ForEach(profiles) { Text($0.displayName.isEmpty ? $0.name : "\($0.displayName) (\($0.name))").tag($0.name) }
                }.labelsHidden().frame(maxWidth: 260)
            }
            LabeledRow("Auflösung") {
                Picker("", selection: Binding(get: { draft.delivery.resolution ?? "" }, set: { draft.delivery.resolution = $0.isEmpty ? nil : $0 })) {
                    Text("Wie im Profil").tag(""); Text("Fein").tag("fine"); Text("Standard (kleiner)").tag("standard")
                }.labelsHidden().frame(maxWidth: 260)
            }
            LabeledRow("Sendebericht") {
                Picker("", selection: $draft.delivery.report) {
                    Text("Als erste Seite").tag(DeliveryOptions.Report.firstPage)
                    Text("Getrennte Datei").tag(DeliveryOptions.Report.separate)
                    Text("Kein Bericht").tag(DeliveryOptions.Report.off)
                }.labelsHidden().frame(maxWidth: 260)
            }
            LabeledRow("Leitung") {
                Picker("", selection: $draft.delivery.transport) {
                    Text("Automatisch").tag("")
                    ForEach(lines) { Text($0.name).tag($0.name) }
                }.labelsHidden().frame(maxWidth: 260)
            }
            Stepper("Priorität: \(draft.delivery.priority)", value: $draft.delivery.priority, in: -5...5)
        }
    }
}

// MARK: - Bausteine

struct Card<Content: View>: View {
    @ViewBuilder var content: Content
    var body: some View {
        content.padding(16).frame(maxWidth: .infinity, alignment: .leading)
            .background(Color(nsColor: .controlBackgroundColor), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).strokeBorder(.separator, lineWidth: 0.5))
    }
}

struct LabeledRow<Content: View>: View {
    let title: String
    @ViewBuilder var content: Content
    init(_ title: String, @ViewBuilder content: () -> Content) { self.title = title; self.content = content() }
    var body: some View {
        HStack(alignment: .center) {
            Text(title).frame(width: 120, alignment: .leading)
            content
            Spacer(minLength: 0)
        }
    }
}

struct OptionalDate: View {
    let title: String
    @Binding var date: Date?
    var offset: TimeInterval = 3600
    var body: some View {
        HStack {
            Toggle(title, isOn: Binding(get: { date != nil }, set: { date = $0 ? Date().addingTimeInterval(offset) : nil }))
            if let d = date {
                Spacer()
                DatePicker("", selection: Binding(get: { d }, set: { date = $0 }), displayedComponents: [.date, .hourAndMinute]).labelsHidden()
            }
        }
    }
}

struct DropZone: View {
    let targeted: Bool
    let choose: () -> Void
    var body: some View {
        VStack(spacing: 12) {
            Image(systemName: "arrow.down.doc").font(.system(size: 44, weight: .light))
                .foregroundStyle(targeted ? Color.accentColor : .secondary)
                .symbolEffect(.bounce, value: targeted)
            Text("Dateien hierher ziehen").font(.title3.weight(.medium))
            Text("PDF, Word, Bilder, Text – alles, was sich faxen lässt").font(.callout).foregroundStyle(.secondary)
            Button("Datei auswählen …", action: choose).buttonStyle(.bordered).controlSize(.large)
        }
        .frame(maxWidth: .infinity).padding(.vertical, 44)
        .background(RoundedRectangle(cornerRadius: 18, style: .continuous).fill(targeted ? Color.accentColor.opacity(0.08) : Color(nsColor: .controlBackgroundColor)))
        .overlay(RoundedRectangle(cornerRadius: 18, style: .continuous)
            .strokeBorder(targeted ? Color.accentColor : Color.secondary.opacity(0.35), style: StrokeStyle(lineWidth: targeted ? 2 : 1.2, dash: [7, 5])))
        .animation(.easeOut(duration: 0.15), value: targeted)
    }
}

struct DropHighlight: View {
    var body: some View {
        RoundedRectangle(cornerRadius: 18, style: .continuous).strokeBorder(Color.accentColor, lineWidth: 3)
            .background(Color.accentColor.opacity(0.06)).padding(8).allowsHitTesting(false)
    }
}

struct FileCard: View {
    let file: SendViewModel.PendingFile
    let remove: () -> Void
    var body: some View {
        Card {
            HStack(spacing: 14) {
                FileThumbnail(file: file).frame(width: 52, height: 66)
                VStack(alignment: .leading, spacing: 3) {
                    Text(file.name).font(.headline).lineLimit(1).truncationMode(.middle)
                    Text(detail).font(.callout).foregroundStyle(.secondary)
                }
                Spacer()
                Button(action: remove) { Image(systemName: "xmark.circle.fill").font(.title3).foregroundStyle(.secondary) }
                    .buttonStyle(.plain).help("Entfernen")
            }
        }
    }
    private var detail: String {
        let size = ByteCountFormatter.string(fromByteCount: Int64(file.byteCount), countStyle: .file)
        if let p = file.pages { return "\(p) \(p == 1 ? "Seite" : "Seiten") · \(size)" }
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
        .shadow(color: .black.opacity(0.18), radius: 2, y: 1)
        .task(id: file.id) {
            guard let url = file.url else { return }
            let req = QLThumbnailGenerator.Request(fileAt: url, size: CGSize(width: 52, height: 66), scale: 2, representationTypes: .thumbnail)
            image = try? await QLThumbnailGenerator.shared.generateBestRepresentation(for: req).nsImage
        }
    }
}

struct ActionBar: View {
    @Bindable var vm: SendViewModel
    @Bindable var status: StatusModel

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            if case .failed(let msg) = vm.phase {
                Label(msg, systemImage: "xmark.octagon.fill").font(.callout).foregroundStyle(.red)
            }
            if let p = vm.preview {
                HStack(spacing: 6) {
                    Image(systemName: "doc.text.magnifyingglass").foregroundStyle(.secondary)
                    Text(previewText(p)).font(.callout).foregroundStyle(.secondary)
                }
                ForEach(p.warnings, id: \.self) { Label($0, systemImage: "exclamationmark.triangle.fill").font(.caption).foregroundStyle(.orange) }
            } else if let err = vm.previewError {
                Label(err, systemImage: "exclamationmark.triangle.fill").font(.caption).foregroundStyle(.orange)
            }
            ForEach(vm.warnings, id: \.self) { Label($0, systemImage: "exclamationmark.triangle.fill").font(.caption).foregroundStyle(.orange) }
            HStack {
                if !vm.files.isEmpty, let first = vm.issues.first { Text(first.description).font(.callout).foregroundStyle(.secondary) }
                Spacer()
                Button { Task { await vm.send() } } label: {
                    HStack(spacing: 6) {
                        if vm.phase == .sending { Text("Wird übergeben …") } else {
                            Image(systemName: "paperplane.fill"); Text(sendTitle)
                        }
                    }.padding(.horizontal, 10).padding(.vertical, 2)
                }
                .buttonStyle(.borderedProminent).controlSize(.large)
                .keyboardShortcut(.return, modifiers: .command).disabled(!vm.canSend)
            }
        }
        .padding(16)
        .glassEffect(.regular, in: .rect(cornerRadius: 20))
        .padding(.horizontal, 24).padding(.bottom, 14)
        .frame(maxWidth: 800)
    }

    private var sendTitle: String {
        let n = vm.currentDraft.recipients.count
        return n > 1 ? "\(n) Faxe senden" : (vm.currentDraft.schedule.sendAt != nil ? "Einplanen" : "Senden")
    }

    private func previewText(_ p: DryRun) -> String {
        var s = "\(p.pages) \(p.pages == 1 ? "Seite" : "Seiten")"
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

    var body: some View {
        VStack(spacing: 22) {
            Spacer()
            Image(systemName: allDone ? (anyFailed ? "xmark.octagon.fill" : "checkmark.circle.fill") : "paperplane.circle.fill")
                .font(.system(size: 64)).foregroundStyle(allDone ? (anyFailed ? .red : .green) : .orange)
                .symbolEffect(.pulse, isActive: !allDone)
            Text(title).font(.title2.weight(.semibold))
            VStack(spacing: 10) {
                if let sending = status.activity.sending, live.contains(where: { $0.id == sending.jobID }) {
                    SendCard(sending: sending)
                }
                ForEach(live.isEmpty ? jobs : live) { JobRow(job: $0, now: status.now) }
            }
            .frame(maxWidth: 520)
            HStack {
                Button("Neues Fax") { vm.reset() }.buttonStyle(.borderedProminent).controlSize(.large)
                Button("Im Versandprotokoll zeigen") { nav.selectedJob = jobs.first?.id; nav.section = .sent }.controlSize(.large)
            }
            Spacer()
        }
        .frame(maxWidth: .infinity).padding(32)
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
