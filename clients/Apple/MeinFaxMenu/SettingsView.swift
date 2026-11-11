import MeinFaxKit
import MeinFaxUI
import ServiceManagement
import SwiftUI

struct SettingsView: View {
    @Bindable var model: StatusModel
    @State private var loginItem = SMAppService.mainApp.status == .enabled
    @State private var loginError: String?

    var body: some View {
        Form {
            ServerConnectionForm(model: model)
            Section("Start") {
                Toggle("Beim Anmelden starten", isOn: Binding(get: { loginItem }, set: { setLoginItem($0) }))
                if let loginError { Text(loginError).font(.caption).foregroundStyle(.red) }
            }
        }
        .formStyle(.grouped)
        .frame(width: 480)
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
