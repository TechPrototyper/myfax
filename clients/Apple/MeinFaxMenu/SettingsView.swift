import MeinFaxKit
import ServiceManagement
import SwiftUI

struct SettingsView: View {
    @Bindable var model: StatusModel
    @State private var name = "local"
    @State private var server = "http://127.0.0.1:8765"
    @State private var token = ""
    @State private var testResult: (ok: Bool, text: String)?
    @State private var testing = false
    @State private var loginItem = SMAppService.mainApp.status == .enabled
    @State private var loginError: String?

    var body: some View {
        Form {
            Section("Server") {
                TextField("Name", text: $name)
                TextField("Adresse", text: $server).textContentType(.URL)
                SecureField("Token", text: $token)
                HStack {
                    Button("Verbindung testen") { Task { await test() } }.disabled(testing || URL(string: server) == nil)
                    if testing { ProgressView().controlSize(.small) }
                    if let r = testResult {
                        Label(r.text, systemImage: r.ok ? "checkmark.circle.fill" : "xmark.octagon.fill")
                            .foregroundStyle(r.ok ? .green : .red).font(.callout)
                    }
                    Spacer()
                    Button("Sichern") { save() }.buttonStyle(.borderedProminent).disabled(URL(string: server) == nil || name.isEmpty)
                }
            }
            Section("Start") {
                Toggle("Beim Anmelden starten", isOn: Binding(get: { loginItem }, set: { setLoginItem($0) }))
                if let loginError { Text(loginError).font(.caption).foregroundStyle(.red) }
            }
        }
        .formStyle(.grouped)
        .frame(width: 480)
        .onAppear {
            if let c = model.context { name = c.name == "env" ? "local" : c.name; server = c.server.absoluteString; token = c.token ?? "" }
        }
    }

    private func test() async {
        testing = true; defer { testing = false }
        guard let url = URL(string: server) else { return }
        let client = FaxClient(baseURL: url, token: token.isEmpty ? nil : token)
        do {
            let h = try await client.health()
            let d = try await client.doctor()
            testResult = (d.ok, d.ok ? "Verbunden, Version \(h.version)" : "Verbunden, aber: \(d.checks.first { !$0.ok }?.name ?? "Prüfung offen")")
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

    private func setLoginItem(_ on: Bool) {
        do {
            if on { try SMAppService.mainApp.register() } else { try SMAppService.mainApp.unregister() }
            loginError = nil
        } catch {
            loginError = "Autostart nicht möglich: \(error.localizedDescription)"
        }
        loginItem = SMAppService.mainApp.status == .enabled
    }
}
