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

    private var serverValid: Bool { URL(string: server) != nil && !server.isEmpty }

    public var body: some View {
        Section {
            TextField("Name", text: $name, prompt: Text("local"))
                .autocorrectionDisabled()
            TextField("Adresse", text: $server, prompt: Text("http://faxserver.local:8765"))
                .autocorrectionDisabled()
                .textContentType(.URL)
            #if os(iOS)
                .keyboardType(.URL)
                .textInputAutocapitalization(.never)
            #endif
            SecureField("Token", text: $token)
            #if os(macOS)
            HStack {
                result
                Spacer()
                Button("Verbindung testen") { Task { await test() } }.disabled(testing || !serverValid)
                Button("Sichern") { save() }.keyboardShortcut(.defaultAction).disabled(!serverValid || name.isEmpty)
            }
            #else
            // Auf iOS je eine Zeile pro Aktion: zwei Tasten in einer Formularzeile würden gemeinsam auslösen.
            Button("Verbindung testen") { Task { await test() } }.disabled(testing || !serverValid)
            Button("Sichern") { save() }.fontWeight(.semibold).disabled(!serverValid || name.isEmpty)
            if testing || testResult != nil { result }
            #endif
        } header: {
            Text("Server")
        } footer: {
            Text("Das Token wird im Schlüsselbund gesichert.")
        }
        .onAppear {
            if let c = model.context {
                name = c.name == "env" ? "local" : c.name; server = c.server.absoluteString; token = c.token ?? ""
            }
        }
    }

    @ViewBuilder private var result: some View {
        if testing {
            Text("Verbindung wird getestet …").foregroundStyle(.secondary)
        } else if let r = testResult {
            Label { Text(r.text).fixedSize(horizontal: false, vertical: true) } icon: {
                Image(systemName: r.ok ? "checkmark.circle.fill" : "xmark.octagon.fill").foregroundStyle(r.ok ? .green : .red)
            }
            .accessibilityElement(children: .combine)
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
        do {
            try model.apply(ServerContext(name: name, server: url, token: token.isEmpty ? nil : token))
            testResult = (true, "Gesichert")
        } catch { testResult = (false, "Sichern fehlgeschlagen: \(error.localizedDescription)") }
    }
}
