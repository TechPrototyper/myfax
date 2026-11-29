import AppKit
import MeinFaxKit
import MeinFaxUI
import SwiftUI

@main
struct MeinFaxMenuApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var delegate
    @State private var model = StatusModel()
    @Environment(\.openSettings) private var openSettings

    var body: some Scene {
        MenuBarExtra {
            PopoverView(model: model,
                        openControlCenter: Self.openControlCenter,
                        openSettings: { NSApp.activate(); openSettings() },
                        quit: { NSApp.terminate(nil) })
        } label: {
            Image(nsImage: StatusIcon.image(light: model.light, sending: model.sendingLamp,
                                            receiving: model.receivingLamp, blinkOn: model.blinkOn))
                .accessibilityLabel("Mein Fax")
                .accessibilityValue(model.title + (model.sendingLamp ? ", Fax wird gesendet" : "") + (model.receivingLamp ? ", Fax empfangen" : ""))
        }
        .menuBarExtraStyle(.window)

        Settings { SettingsView(model: model) }
    }

    init() {
        if ProcessInfo.processInfo.environment["MEINFAX_PREVIEW_DIR"] == nil {
            _model = State(initialValue: { let m = StatusModel(); m.start(); return m }())
        }
    }

    static func openControlCenter() {
        guard let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: "dev.meinfax.local.app") else { return }
        NSWorkspace.shared.openApplication(at: url, configuration: .init())
    }
}

final class AppDelegate: NSObject, NSApplicationDelegate {
    func applicationDidFinishLaunching(_ notification: Notification) {
        guard let dir = ProcessInfo.processInfo.environment["MEINFAX_PREVIEW_DIR"] else { return }
        Task { @MainActor in
            PreviewRenderer.renderAll(to: URL(fileURLWithPath: dir))
            NSApp.terminate(nil)
        }
    }
}
