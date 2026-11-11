import AppKit
import MeinFaxKit
import MeinFaxUI
import SwiftUI

/// Rendert die Ansichten ohne Server und ohne Bildschirmzugriff als PNG (Entwicklungshilfe):
///   MEINFAX_PREVIEW_DIR=/pfad "Mein Fax Status.app/Contents/MacOS/Mein Fax Status"
@MainActor
enum PreviewRenderer {
    static func renderAll(to dir: URL) {
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        for scenario in StatusModel.Scenario.allCases {
            for (scheme, name) in [(ColorScheme.light, "hell"), (.dark, "dunkel")] {
                let view = PopoverView(model: .preview(scenario))
                    .background(Color(nsColor: .windowBackgroundColor))
                    .environment(\.colorScheme, scheme)
                write(view, to: dir.appending(path: "popover-\(scenario.rawValue)-\(name).png"))
            }
            let m = StatusModel.preview(scenario)
            writeIcon(StatusIcon.image(light: m.light, sending: m.sendingLamp, receiving: m.receivingLamp, blinkOn: true),
                      to: dir.appending(path: "icon-\(scenario.rawValue).png"))
        }
    }

    private static func write(_ view: some View, to url: URL) {
        let r = ImageRenderer(content: view)
        r.scale = 2
        guard let cg = r.cgImage else { return }
        let rep = NSBitmapImageRep(cgImage: cg)
        try? rep.representation(using: .png, properties: [:])?.write(to: url)
    }

    private static func writeIcon(_ image: NSImage, to url: URL) {
        // Auf dunklem und hellem Grund, 8-fach vergrößert
        let scale: CGFloat = 8
        let size = NSSize(width: image.size.width * scale, height: image.size.height * 2 * scale + 8)
        let out = NSImage(size: size)
        out.lockFocus()
        for (i, bg) in [NSColor(white: 0.12, alpha: 1), NSColor(white: 0.95, alpha: 1)].enumerated() {
            let rect = NSRect(x: 0, y: CGFloat(i) * (image.size.height * scale + 8), width: image.size.width * scale, height: image.size.height * scale)
            bg.setFill(); rect.fill()
            let appearance = NSAppearance(named: i == 0 ? .darkAqua : .aqua)!
            appearance.performAsCurrentDrawingAppearance { image.draw(in: rect) }
        }
        out.unlockFocus()
        guard let tiff = out.tiffRepresentation, let rep = NSBitmapImageRep(data: tiff) else { return }
        try? rep.representation(using: .png, properties: [:])?.write(to: url)
    }
}
