import XCTest

/// Context-menu actions on the Shelf: Duplicate (toast), Rename (alert), Export (share sheet), Delete (confirm).
final class ShelfActionsTests: XCTestCase {
    @MainActor private func el(_ app: XCUIApplication, _ id: String) -> XCUIElement {
        app.descendants(matching: .any).matching(NSPredicate(format: "identifier == %@ OR label == %@", id, id)).firstMatch
    }

    @MainActor private func menu(_ app: XCUIApplication, on title: String, choose action: String) {
        let cover = app.descendants(matching: .any).matching(NSPredicate(format: "identifier == %@", "cover.\(title)")).firstMatch
        XCTAssertTrue(cover.waitForExistence(timeout: 8), "cover \(title)")
        cover.press(forDuration: 1.2)
        let item = el(app, action)
        XCTAssertTrue(item.waitForExistence(timeout: 5), "menu item \(action)")
        item.tap()
    }

    @MainActor func testDuplicateRenameExportDelete() throws {
        let app = XCUIApplication()
        app.launchArguments = ["-resetState", "-skipOnboarding", "-seedFixtures", "-appearance", "light", "-demoAPI"]
        app.launch()

        // Duplicate → toast + a new cover.
        menu(app, on: "Paper Drift", choose: "Duplicate")
        XCTAssertTrue(el(app, "toast").waitForExistence(timeout: 4), "duplicate shows a toast")
        let png = XCUIScreen.main.screenshot().pngRepresentation
        try? png.write(to: URL(filePath: "/tmp/curio-shots/08-toast-duplicate.png"))
        XCTAssertTrue(el(app, "cover.Paper Drift copy").waitForExistence(timeout: 4))

        // Rename the copy.
        sleep(3)
        menu(app, on: "Paper Drift copy", choose: "Rename")
        let field = app.alerts.textFields.firstMatch
        XCTAssertTrue(field.waitForExistence(timeout: 5), "rename alert")
        field.tap()
        field.typeText(String(repeating: XCUIKeyboardKey.delete.rawValue, count: 30) + "Night Boat")
        app.alerts.buttons["Save"].tap()
        XCTAssertTrue(el(app, "cover.Night Boat").waitForExistence(timeout: 4), "renamed")

        // Export HTML → share sheet with the file.
        menu(app, on: "Night Boat", choose: "Export HTML")
        let shareSheet = app.otherElements["ActivityListView"].firstMatch
        XCTAssertTrue(shareSheet.waitForExistence(timeout: 6) || app.navigationBars["UIActivityContentView"].waitForExistence(timeout: 2),
                      "share sheet appears")
        let png2 = XCUIScreen.main.screenshot().pngRepresentation
        try? png2.write(to: URL(filePath: "/tmp/curio-shots/09-export-share.png"))
        app.swipeDown(velocity: .fast)
        sleep(1)
        if el(app, "Close").exists { el(app, "Close").tap() }
        sleep(1)

        // Delete → confirm → gone.
        menu(app, on: "Night Boat", choose: "Delete")
        let confirm = app.buttons.matching(NSPredicate(format: "label == 'Delete'")).element(boundBy: 0)
        XCTAssertTrue(confirm.waitForExistence(timeout: 5), "delete confirmation")
        confirm.tap()
        let gone = XCTNSPredicateExpectation(predicate: NSPredicate(format: "exists == false"), object: el(app, "cover.Night Boat"))
        XCTAssertEqual(XCTWaiter.wait(for: [gone], timeout: 5), .completed, "deleted")
    }
}
