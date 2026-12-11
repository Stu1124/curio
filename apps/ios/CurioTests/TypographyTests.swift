import XCTest
import UIKit
@testable import Curio

/// The bundled variable font loads and its weight/width axes actually respond.
@MainActor
final class TypographyTests: XCTestCase {
    private func width(_ font: UIFont, _ text: String = "Lantern Drift") -> CGFloat {
        (text as NSString).size(withAttributes: [.font: font]).width
    }

    func testBricolageLoadsAndAxesVary() throws {
        XCTAssertNotNil(DisplayFont.postScriptName, "Bricolage Grotesque not registered")
        XCTAssertTrue(DisplayFont.uiFont(size: 40).familyName.contains("Bricolage"))

        let light = DisplayFont.uiFont(size: 40, weight: 300, width: 100)
        let heavy = DisplayFont.uiFont(size: 40, weight: 800, width: 100)
        let condensed = DisplayFont.uiFont(size: 40, weight: 800, width: 75)
        XCTAssertGreaterThan(width(heavy), width(light) + 2, "wght axis has no effect")
        XCTAssertLessThan(width(condensed), width(heavy) - 2, "wdth axis has no effect")
    }
}
