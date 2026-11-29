import MeinFaxKit
import MeinFaxUI
import ServiceManagement
import SwiftUI

struct SettingsView: View {
    @Bindable var model: StatusModel
    @State private var loginItem = SMAppService.mainApp.status == .enabled
    @State private var loginError: String?

    var body: some View {
        TabView {
            Tab("Allgemein", systemImage: "gearshape") {
                Form {
                    Section {
                        Toggle("Bei der Anmeldung öffnen", isOn: Binding(get: { loginItem }, set: { setLoginItem($0) }))
                        if let loginError { ErrorLabel(loginError) }
                    }
                }.formStyle(.grouped)
            }
            Tab("Server", systemImage: "network") {
                Form { ServerConnectionForm(model: model) }.formStyle(.grouped)
            }
        }
        .frame(width: 480)
        .fixedSize(horizontal: false, vertical: true)
        .environment(\.locale, Locale(identifier: "de_DE"))
    }

    private func setLoginItem(_ on: Bool) {
        do {
            if on { try SMAppService.mainApp.register() } else { try SMAppService.mainApp.unregister() }
            loginError = nil
        } catch {
            loginError = "Das Anmeldeobjekt konnte nicht geändert werden: \(error.localizedDescription)"
        }
        loginItem = SMAppService.mainApp.status == .enabled
    }
}
