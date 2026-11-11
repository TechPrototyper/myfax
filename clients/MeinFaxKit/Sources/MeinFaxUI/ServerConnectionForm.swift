import MeinFaxKit
import SwiftUI

/// Formular für den Server-Kontext (Name, Adresse, Token) mit Verbindungstest. Wird von allen Apps genutzt.
public struct ServerConnectionForm: View {
    @Bindable var model: StatusModel
    @State private var name = "local"
    @State private var server = "http://127.0.0.1:8765"
    @State private var token = ""
    @State private var testResult: (ok: Bool, text: String)?
    @State private var testing = false

    public init(model: StatusModel) { self.model = model }

    public var body: some View {
        Section("Server") {
            TextField("Name", text: $name)
            TextField("Adresse", text: $server)
            SecureField("Token", text: $token)
            HStack {
                Button("Verbindung testen") { Task { await test() } }.disabled(testing || URL(string: server) == nil)
                if testing { Text("Teste …").foregroundStyle(.secondary) }
                if let r = testResult {
                    Label(r.text, systemImage: r.ok ? "checkmark.circle.fill" : "xmark.octagon.fill")
                        .foregroundStyle(r.ok ? .green : .red).font(.callout)
                }
                Spacer()
                Button("Sichern") { save() }.buttonStyle(.borderedProminent)
                    .disabled(URL(string: server) == nil || name.isEmpty)
            }
        }
        .onAppear {
            if let c = model.context {
                name = c.name == "env" ? "local" : c.name; server = c.server.absoluteString; token = c.token ?? ""
            }
        }
    }

    private func test() async {
        testing = true; defer { testing = false }
        guard let url = URL(string: server) else { return }
        let client = FaxClient(baseURL: url, token: token.isEmpty ? nil : token)
        do {
            let h = try await client.health()
            let d = try await client.doctor()
            testResult = (d.ok, d.ok ? "Verbunden, Version \(h.version)"
                                     : "Verbunden, aber: \(d.checks.first { !$0.ok }?.name ?? "Prüfung offen")")
        } catch let e as APIError where e.isUnauthorized {
            testResult = (false, "Token abgelehnt")
        } catch {
            testResult = (false, (error as? LocalizedError)?.errorDescription ?? error.localizedDescription)
        }
    }

    private func save() {
        guard let url = URL(string: server) else { return }
        do { try model.apply(ServerContext(name: name, server: url, token: token.isEmpty ? nil : token)) }
        catch { testResult = (false, "Speichern fehlgeschlagen: \(error.localizedDescription)") }
    }
}
