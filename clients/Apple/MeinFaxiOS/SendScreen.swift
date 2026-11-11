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
                    Section { Label("Kein Server eingerichtet. Öffnen Sie „Einstellungen“.", systemImage: "exclamationmark.triangle.fill").foregroundStyle(.orange) }
                }
                Section("Dokumente") {
                    ForEach(send.files) { f in
                        HStack {
                            Image(systemName: "doc.text").foregroundStyle(.secondary)
                            VStack(alignment: .leading) {
                                Text(f.name).lineLimit(1)
                                Text(f.pages.map { "\($0) \($0 == 1 ? "Seite" : "Seiten")" } ?? ByteCountFormatter.string(fromByteCount: Int64(f.byteCount), countStyle: .file))
                                    .font(.caption).foregroundStyle(.secondary)
                            }
                            Spacer()
                            Button("Entfernen", systemImage: "xmark.circle.fill") { send.remove(f.id) }.labelStyle(.iconOnly).buttonStyle(.plain).foregroundStyle(.secondary)
                        }
                    }
                    Button("Datei auswählen …", systemImage: "plus.circle") { importing = true }
                    ForEach(send.fileProblems, id: \.self) { Text($0).font(.callout).foregroundStyle(.orange) }
                }
                Section {
                    TextField("Faxnummer", text: $send.recipientsText, axis: .vertical).keyboardType(.phonePad)
                    TextField("Betreff (optional)", text: $send.draft.title)
                } header: { Text("Empfänger") } footer: { Text("Mehrere Nummern mit Komma oder Zeilenumbruch trennen. Jede Nummer erhält ein eigenes Fax.") }
                Section("Deckblatt") {
                    Picker("Deckblatt", selection: $send.draft.cover.mode) {
                        Text("Automatisch").tag(CoverOptions.Mode.auto); Text("Immer").tag(CoverOptions.Mode.force); Text("Nie").tag(CoverOptions.Mode.off)
                    }
                    TextField("Aktenzeichen", text: $send.draft.cover.reference)
                    TextField("z. Hd.", text: $send.draft.cover.attn)
                }
                if let p = send.preview {
                    Section("Vorschau") {
                        Label("\(p.pages) \(p.pages == 1 ? "Seite" : "Seiten") inkl. Deckblatt", systemImage: "doc.on.doc")
                        ForEach(p.warnings, id: \.self) { Label($0, systemImage: "exclamationmark.triangle").foregroundStyle(.orange).font(.callout) }
                    }
                } else if let e = send.previewError {
                    Section { Text(e).foregroundStyle(.red).font(.callout) }
                }
                ForEach(send.issues.map(\.description), id: \.self) { Text($0).font(.callout).foregroundStyle(.secondary) }
                Section {
                    switch send.phase {
                    case .sending: HStack { ProgressView(); Text("Wird übergeben …") }
                    case .sent(let jobs):
                        Label(jobs.count == 1 ? "Fax übergeben" : "\(jobs.count) Faxe übergeben", systemImage: "checkmark.circle.fill").foregroundStyle(.green)
                        Button("Neues Fax") { send.reset() }
                    case .failed(let m):
                        Text(m).foregroundStyle(.red)
                    case .editing: EmptyView()
                    }
                    Button { confirming = true } label: { Label("Senden", systemImage: "paperplane.fill").frame(maxWidth: .infinity) }
                        .buttonStyle(.borderedProminent).disabled(!send.canSend)
                }
            }
            .navigationTitle("Mein Fax")
            .fileImporter(isPresented: $importing, allowedContentTypes: [.pdf, .image, .plainText, .rtf, .data], allowsMultipleSelection: true) { r in
                if case .success(let urls) = r { Task { await send.addFiles(urls) } }
            }
            .confirmationDialog(confirmTitle, isPresented: $confirming, titleVisibility: .visible) {
                Button("Senden") { Task { await send.send() } }
                Button("Abbrechen", role: .cancel) {}
            } message: { Text("Es wird erst nach dieser Bestätigung gesendet.") }
            .task(id: send.previewKey) {
                try? await Task.sleep(for: .milliseconds(400))
                if !Task.isCancelled { await send.refreshPreview() }
            }
        }
    }

    private var confirmTitle: String {
        let n = SendViewModel.parseRecipients(send.recipientsText)
        return n.count == 1 ? "Fax an \(n[0]) senden?" : "\(n.count) Faxe senden?"
    }
}
