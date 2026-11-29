import MeinFaxKit
import MeinFaxUI
import SwiftUI
import UniformTypeIdentifiers

struct SendScreen: View {
    @Bindable var status: StatusModel
    @Bindable var send: SendViewModel
    @State private var importing = false
    @State private var confirming = false

    var body: some View {
        NavigationStack {
            Form {
                if status.context == nil {
                    Section { WarningLabel("Kein Server eingerichtet. Öffnen Sie „Einstellungen“.") }
                }
                Section("Dokumente") {
                    ForEach(send.files) { f in
                        Label {
                            Text(f.name).lineLimit(1).truncationMode(.middle)
                            Text(f.pages.map(pagesGerman) ?? ByteCountFormatter.string(fromByteCount: Int64(f.byteCount), countStyle: .file))
                        } icon: {
                            Image(systemName: "doc.text")
                        }
                    }
                    .onDelete { offsets in offsets.map { send.files[$0].id }.forEach(send.remove) }
                    Button("Dateien hinzufügen …", systemImage: "plus") { importing = true }
                    ForEach(send.fileProblems, id: \.self) { WarningLabel($0) }
                }
                Section {
                    TextField("Faxnummer", text: $send.recipientsText, axis: .vertical)
                        .keyboardType(.numbersAndPunctuation).textContentType(.telephoneNumber).autocorrectionDisabled()
                    TextField("Betreff (optional)", text: $send.draft.title)
                } header: {
                    Text("Empfänger")
                } footer: {
                    Text("Mehrere Nummern mit Komma oder Zeilenumbruch trennen. Jede Nummer erhält ein eigenes Fax.")
                }
                Section {
                    Picker("Deckblatt", selection: $send.draft.cover.mode) {
                        Text("Automatisch").tag(CoverOptions.Mode.auto); Text("Immer").tag(CoverOptions.Mode.force); Text("Nie").tag(CoverOptions.Mode.off)
                    }
                    TextField("Aktenzeichen", text: $send.draft.cover.reference)
                    TextField("z. Hd.", text: $send.draft.cover.attn)
                } header: {
                    Text("Deckblatt")
                } footer: {
                    Text("Aktenzeichen, Betreff und z. Hd. gelten nur für dieses Fax.")
                }
                if let p = send.preview {
                    Section("Vorschau") {
                        Label(pagesGerman(p.pages) + (p.coverAdded ? " inkl. Deckblatt" : ""), systemImage: "doc.on.doc")
                        ForEach(p.warnings, id: \.self) { WarningLabel($0) }
                    }
                } else if let e = send.previewError {
                    Section { WarningLabel(e) }
                }
                statusSection
            }
            .navigationTitle("Neues Fax")
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Senden", systemImage: "paperplane.fill") { confirming = true }
                        .disabled(!send.canSend)
                        // Rückfrage vor dem Versand: gesendet wird erst nach der Bestätigung.
                        .confirmationDialog(confirmTitle, isPresented: $confirming, titleVisibility: .visible) {
                            Button("Senden") { Task { await send.send() } }
                            Button("Abbrechen", role: .cancel) {}
                        } message: { Text("Es wird erst nach dieser Bestätigung gesendet.") }
                }
            }
            .fileImporter(isPresented: $importing, allowedContentTypes: [.pdf, .image, .plainText, .rtf, .data], allowsMultipleSelection: true) { r in
                if case .success(let urls) = r { Task { await send.addFiles(urls) } }
            }
            .dropDestination(for: URL.self) { urls, _ in
                Task { await send.addFiles(urls.filter(\.isFileURL)) }
                return true
            }
            .scrollDismissesKeyboard(.interactively)
            .task(id: send.previewKey) {
                try? await Task.sleep(for: .milliseconds(400))
                if !Task.isCancelled { await send.refreshPreview() }
            }
        }
    }

    @ViewBuilder private var statusSection: some View {
        switch send.phase {
        case .sending:
            Section { HStack(spacing: 10) { ProgressView(); Text("Wird übergeben …") } }
        case .sent(let jobs):
            Section {
                Label {
                    Text(jobs.count == 1 ? "Fax übergeben" : "\(jobs.count) Faxe übergeben")
                } icon: {
                    Image(systemName: "checkmark.circle.fill").foregroundStyle(.green)
                }
                Button("Neues Fax") { send.reset() }
            } footer: {
                Text("Den Verlauf finden Sie unter „Gesendet“.")
            }
        case .failed(let m):
            Section { ErrorLabel(m) }
        case .editing:
            if !send.issues.isEmpty {
                Section {
                    ForEach(send.issues.map(\.description), id: \.self) { Text($0).foregroundStyle(.secondary) }
                } header: {
                    Text("Noch offen")
                }
            }
        }
    }

    private var confirmTitle: String {
        let n = SendViewModel.parseRecipients(send.recipientsText)
        return n.count == 1 ? "Fax an \(n[0]) senden?" : "\(n.count) Faxe senden?"
    }
}
