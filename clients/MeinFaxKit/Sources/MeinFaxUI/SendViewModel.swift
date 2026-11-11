import Foundation
import MeinFaxKit
import Observation
#if canImport(PDFKit)
import PDFKit
#endif

/// Zustand der Sendemaske: Dateien, Empfänger, Reiter-Einstellungen, Probelauf, Senden.
@MainActor @Observable
public final class SendViewModel {
    public struct PendingFile: Identifiable, Sendable, Equatable {
        public let id = UUID()
        public var url: URL?
        public var name: String
        public var data: Data
        public var pages: Int?
        public var byteCount: Int { data.count }
    }

    public enum Phase: Equatable {
        case editing
        case sending
        case sent([Job])
        case failed(String)
    }

    public static let maxFileBytes = 50 * 1024 * 1024

    public var files: [PendingFile] = []
    public var recipientsText = ""
    public var draft: SendDraft
    public var remembered: Set<DraftTab>
    public private(set) var phase: Phase = .editing
    public private(set) var preview: DryRun?
    public private(set) var previewError: String?
    public private(set) var fileProblems: [String] = []

    @ObservationIgnored private let status: StatusModel
    @ObservationIgnored private let store: DraftDefaultsStore

    public init(status: StatusModel, store: DraftDefaultsStore = UserDefaultsDraftStore()) {
        self.status = status
        self.store = store
        let (d, flags) = DraftMemory.load(from: store)
        self.draft = d
        self.remembered = flags
    }

    // MARK: Ableitungen

    public static func parseRecipients(_ text: String) -> [String] {
        text.split(whereSeparator: { ",;\n".contains($0) })
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }
    }

    /// Entwurf mit den aktuellen Eingaben der Maske.
    public var currentDraft: SendDraft {
        var d = draft
        d.recipients = Self.parseRecipients(recipientsText)
        d.fileCount = files.count
        return d
    }

    public var issues: [DraftIssue] { currentDraft.issues() }
    public var warnings: [String] { currentDraft.warnings() }
    public var canSend: Bool { issues.isEmpty && phase != .sending && status.client != nil }

    /// Ändert sich, sobald sich etwas am Inhalt des Versands ändert (löst den Probelauf aus).
    public var previewKey: String {
        let d = currentDraft
        return "\(files.map(\.id))|\(d.recipients)|\(d.cover.mode)|\(d.cover.confidential)|\(d.delivery.resolution ?? "-")|\(d.delivery.profile)|\(d.text.count)"
    }

    // MARK: Vorbelegung per URL

    /// `meinfax://new?to=040111,040222&title=…&subject=…&ref=…&attn=…&note=…&cover=auto|force|off`
    /// Füllt nur die Maske vor. Gesendet wird nie von selbst: ein Link darf nichts auslösen, was nach außen geht.
    @discardableResult
    public func apply(url: URL) -> Bool {
        guard url.scheme == "meinfax", url.host() == "new" || url.host() == nil && url.path == "/new",
              let comps = URLComponents(url: url, resolvingAgainstBaseURL: false) else { return false }
        func value(_ name: String) -> String? { comps.queryItems?.first { $0.name == name }?.value }
        if let to = value("to") { recipientsText = Self.parseRecipients(to).joined(separator: ", ") }
        if let v = value("title") { draft.title = v }
        if let v = value("subject") { draft.cover.subject = v }
        if let v = value("ref") { draft.cover.reference = v }
        if let v = value("attn") { draft.cover.attn = v }
        if let v = value("note") { draft.cover.note = v }
        if let v = value("cover"), let m = CoverOptions.Mode(rawValue: v) { draft.cover.mode = m }
        phase = .editing
        return true
    }

    // MARK: Dateien

    public func addFiles(_ urls: [URL]) async {
        for url in urls {
            let scoped = url.startAccessingSecurityScopedResource()
            defer { if scoped { url.stopAccessingSecurityScopedResource() } }
            let name = url.lastPathComponent
            do {
                let size = (try url.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
                if size > Self.maxFileBytes {
                    fileProblems.append("„\(name)“ ist größer als \(Self.maxFileBytes / 1_048_576) MB und wurde nicht hinzugefügt.")
                    continue
                }
                let data = try await Task.detached { try Data(contentsOf: url) }.value
                add(name: name, data: data, url: url)
            } catch {
                fileProblems.append("„\(name)“ konnte nicht gelesen werden: \(error.localizedDescription)")
            }
        }
    }

    public func add(name: String, data: Data, url: URL? = nil) {
        var pages: Int?
        #if canImport(PDFKit)
        if data.prefix(5) == Data("%PDF-".utf8) { pages = PDFDocument(data: data)?.pageCount }
        #endif
        files.append(PendingFile(url: url, name: name, data: data, pages: pages))
        phase = .editing
    }

    public func remove(_ id: UUID) {
        files.removeAll { $0.id == id }
        if files.isEmpty { preview = nil }
    }

    public func clearProblems() { fileProblems = [] }

    // MARK: Probelauf und Senden

    /// Probelauf beim Server (legt nichts an): Seitenzahl inkl. Deckblatt, Datenmenge, Warnungen.
    public func refreshPreview() async {
        guard let client = status.client, let first = (try? currentDraft.specs(dryRun: true))?.first else {
            preview = nil; previewError = nil; return
        }
        do {
            if case .dryRun(let d) = try await client.submit(first, files: uploads) { preview = d; previewError = nil }
        } catch {
            preview = nil
            previewError = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
        }
    }

    private var uploads: [UploadFile] { files.map { UploadFile(name: $0.name, data: $0.data) } }

    public func send() async {
        guard let client = status.client else { phase = .failed("Kein Server verbunden."); return }
        let d = currentDraft
        let specs: [JobSpec]
        do { specs = try d.specs() } catch { phase = .failed(error.localizedDescription); return }
        phase = .sending
        var jobs: [Job] = []
        do {
            for spec in specs {
                if case .job(let j) = try await client.submit(spec, files: uploads) { jobs.append(j) }
            }
            DraftMemory.persist(draft, remembered: remembered, to: store)
            phase = .sent(jobs)
            await status.refresh()
        } catch {
            let done = jobs.isEmpty ? "" : " \(jobs.count) von \(specs.count) Faxen wurden bereits übergeben."
            phase = .failed(((error as? LocalizedError)?.errorDescription ?? error.localizedDescription) + done)
        }
    }

    /// Neue, leere Maske; gemerkte Reiter-Werte bleiben, einmalige Angaben (Az., Betreff, Zeitpunkt) verschwinden.
    public func reset() {
        files = []; recipientsText = ""; preview = nil; previewError = nil; fileProblems = []; phase = .editing
        let (fresh, flags) = DraftMemory.load(from: store)
        draft = fresh; remembered = flags
    }

    public func setRemember(_ tab: DraftTab, _ on: Bool) {
        if on { remembered.insert(tab) } else { remembered.remove(tab) }
        DraftMemory.persist(draft, remembered: remembered, to: store)
    }

    /// Gemerkte Werte sofort sichern, wenn der Reiter markiert ist (z. B. beim Verlassen eines Reiters).
    public func persistRemembered() { DraftMemory.persist(draft, remembered: remembered, to: store) }
}
