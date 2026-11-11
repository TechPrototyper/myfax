import AppKit
import MeinFaxKit

/// Menüleisten-Symbol: Faxgerät mit Ampelpunkt (Verbindung) und Pfeil-Lampen (Senden/Empfangen).
/// Nicht-Template-Bild, weil es Farbe trägt. Die Zeichenfunktion wird bei jedem Neuzeichnen
/// ausgewertet, die Systemfarben folgen also dem hellen/dunklen Erscheinungsbild der Menüleiste.
enum StatusIcon {
    static let size = NSSize(width: 30, height: 18)

    static func color(for light: ConnectivityLight) -> NSColor {
        switch light {
        case .green: .systemGreen
        case .yellow: .systemYellow
        case .red: .systemRed
        }
    }

    @MainActor
    static func image(light: ConnectivityLight, sending: Bool, receiving: Bool, blinkOn: Bool) -> NSImage {
        let img = NSImage(size: size, flipped: false) { rect in
            let config = NSImage.SymbolConfiguration(pointSize: 14, weight: .regular)
            if let glyph = NSImage(systemSymbolName: "faxmachine", accessibilityDescription: nil)?
                .withSymbolConfiguration(config) {
                let tinted = glyph.tinted(.labelColor)
                let g = tinted.size
                tinted.draw(in: NSRect(x: 1, y: (rect.height - g.height) / 2, width: g.width, height: g.height))
            }
            // Ampelpunkt unten rechts, mit dünnem Rand für Kontrast auf jeder Menüleiste
            let dot = NSRect(x: rect.width - 10, y: 0.5, width: 8, height: 8)
            NSColor.black.withAlphaComponent(0.35).setStroke()
            let path = NSBezierPath(ovalIn: dot)
            Self.color(for: light).setFill()
            path.fill()
            path.lineWidth = 0.6
            path.stroke()
            // Sendelampe blinkt, Empfangslampe leuchtet
            if sending && blinkOn { Self.arrow("arrow.up.circle.fill", .systemOrange, in: NSRect(x: rect.width - 11, y: 9, width: 9, height: 9)) }
            if receiving { Self.arrow("arrow.down.circle.fill", .systemBlue, in: NSRect(x: rect.width - 11, y: 9, width: 9, height: 9)) }
            return true
        }
        img.isTemplate = false
        return img
    }

    private static func arrow(_ symbol: String, _ color: NSColor, in rect: NSRect) {
        let cfg = NSImage.SymbolConfiguration(pointSize: 9, weight: .bold)
        if let s = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)?.withSymbolConfiguration(cfg) {
            s.tinted(color).draw(in: rect)
        }
    }
}

private extension NSImage {
    func tinted(_ color: NSColor) -> NSImage {
        let copy = NSImage(size: size, flipped: false) { rect in
            self.draw(in: rect)
            color.set()
            rect.fill(using: .sourceAtop)
            return true
        }
        return copy
    }
}
