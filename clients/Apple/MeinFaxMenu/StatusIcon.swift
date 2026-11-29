import AppKit
import MeinFaxKit

/// Menüleisten-Symbol: Faxgerät mit Ampelpunkt (Verbindung) und Pfeil-Lampen (Senden/Empfangen).
/// Bewusst kein Template-Bild: Der Ampelpunkt ist die Kernaussage des Symbols und braucht Farbe; das Faxgerät
/// selbst wird in der Textfarbe der Menüleiste gezeichnet und wirkt damit wie ein Template-Symbol. Die Zeichenfunktion wird bei jedem Neuzeichnen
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
            // Ampelpunkt unten rechts, mit dünnem Rand für Kontrast auf jeder Menüleiste.
            // Mit „Ohne Farbe unterscheiden“ (Bedienungshilfen) trägt jede Stufe zusätzlich eine eigene Form:
            // Kreis = verbunden, Dreieck = eingeschränkt, Quadrat = nicht erreichbar.
            let dot = NSRect(x: rect.width - 10, y: 0.5, width: 8, height: 8)
            NSColor.labelColor.withAlphaComponent(0.35).setStroke()   // folgt Hell/Dunkel der Menüleiste
            let path = Self.lightPath(light, in: dot,
                                      shapes: NSWorkspace.shared.accessibilityDisplayShouldDifferentiateWithoutColor)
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

    static func lightPath(_ light: ConnectivityLight, in r: NSRect, shapes: Bool) -> NSBezierPath {
        guard shapes else { return NSBezierPath(ovalIn: r) }
        switch light {
        case .green: return NSBezierPath(ovalIn: r)
        case .yellow:
            let p = NSBezierPath()
            p.move(to: NSPoint(x: r.midX, y: r.maxY)); p.line(to: NSPoint(x: r.maxX, y: r.minY)); p.line(to: NSPoint(x: r.minX, y: r.minY))
            p.close(); return p
        case .red: return NSBezierPath(roundedRect: r.insetBy(dx: 0.5, dy: 0.5), xRadius: 1, yRadius: 1)
        }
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
