import AppKit
import MeinFaxKit
import Testing
@testable import Mein_Fax_Status
import MeinFaxUI

@MainActor
struct StatusModelTests {
    @Test func previewScenariosMapToTheRightLight() {
        #expect(StatusModel.preview(.idle).light == .green)
        #expect(StatusModel.preview(.connecting).light == .yellow)        // Verbindung wird aufgebaut
        #expect(StatusModel.preview(.lineBusy).light == .yellow)
        #expect(StatusModel.preview(.serverDown).light == .red)
        #expect(StatusModel.preview(.noServer).light == .red)
        #expect(StatusModel.preview(.noServer).detail?.contains("Einstellungen") == true)
        #expect(StatusModel.preview(.serverDown).detail?.contains("nicht erreichbar") == true)
    }

    @Test func lampsFollowActivity() {
        let m = StatusModel.preview(.transmitting)
        #expect(m.sendingLamp && !m.receivingLamp)
        let r = StatusModel.preview(.received)
        #expect(r.receivingLamp && r.unread == 2)
    }

    @Test func iconIsAColoredNonTemplateImage() {
        let img = StatusIcon.image(light: .green, sending: true, receiving: true, blinkOn: true)
        #expect(!img.isTemplate && img.size == StatusIcon.size)
        #expect(StatusIcon.color(for: .red) == .systemRed && StatusIcon.color(for: .yellow) == .systemYellow)
    }

    @Test func iconDrawsDifferentPixelsPerLight() throws {
        func pixels(_ light: ConnectivityLight) throws -> Data {
            let img = StatusIcon.image(light: light, sending: false, receiving: false, blinkOn: false)
            let tiff = try #require(img.tiffRepresentation)
            let rep = try #require(NSBitmapImageRep(data: tiff))
            return try #require(rep.representation(using: .png, properties: [:]))
        }
        #expect(try pixels(.green) != pixels(.red))
        #expect(try pixels(.red) != pixels(.yellow))
    }
}
