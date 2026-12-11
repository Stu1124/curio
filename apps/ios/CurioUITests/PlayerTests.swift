import XCTest

/// Player gestures and chrome. All checks happen after the game has started, when it calls
/// preventDefault() on touches (the hard case for native gestures and overlays).
final class PlayerTests: XCTestCase {
    @MainActor private func launch(_ extra: [String] = []) -> XCUIApplication {
        let app = XCUIApplication()
        app.launchArguments = ["-resetState", "-skipOnboarding", "-seedFixtures", "-appearance", "light"] + extra
        app.launch()
        return app
    }

    @MainActor private func cover(_ app: XCUIApplication, _ title: String? = nil) -> XCUIElement {
        let predicate = title.map { NSPredicate(format: "identifier == %@", "cover.\($0)") }
            ?? NSPredicate(format: "identifier BEGINSWITH 'cover.'")
        return app.descendants(matching: .any).matching(predicate).firstMatch
    }

    @MainActor private func waitGone(_ element: XCUIElement, _ message: String) {
        let gone = XCTNSPredicateExpectation(predicate: NSPredicate(format: "exists == false"), object: element)
        XCTAssertEqual(XCTWaiter.wait(for: [gone], timeout: 5), .completed, message)
    }

    @MainActor private func startGame(_ app: XCUIApplication) {
        app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.62)).tap()
        sleep(1)
    }

    @MainActor func testSwipesCloseAndChange() throws {
        let app = launch()
        XCTAssertTrue(cover(app).waitForExistence(timeout: 10))
        cover(app).tap()
        let close = app.buttons["player.close"]
        XCTAssertTrue(close.waitForExistence(timeout: 8), "player shows ✕")
        sleep(2)
        startGame(app)

        // A vertical swipe mid-screen belongs to the game.
        app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.45))
            .press(forDuration: 0.05, thenDragTo: app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.9)))
        sleep(1)
        XCTAssertTrue(close.exists, "mid-screen swipe must not close")

        // Drag down from the top edge (just below the Dynamic Island, which belongs to the system).
        app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.085))
            .press(forDuration: 0.05, thenDragTo: app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.45)))
        waitGone(close, "top-edge drag closes")

        // ✕ closes, even after the capsule has dimmed and the game is running.
        sleep(1)
        cover(app).tap()
        XCTAssertTrue(close.waitForExistence(timeout: 8))
        sleep(2)
        startGame(app)
        sleep(3)
        close.tap()
        waitGone(close, "✕ closes")

        // ✎ opens the Change sheet over the game.
        sleep(1)
        cover(app).tap()
        XCTAssertTrue(close.waitForExistence(timeout: 8))
        sleep(2)
        startGame(app)
        app.buttons["player.change"].tap()
        XCTAssertTrue(app.textFields["change.field"].waitForExistence(timeout: 5) || app.textViews["change.field"].waitForExistence(timeout: 2),
                      "✎ opens the Change sheet")
    }

    @MainActor func testErrorChipOpensFix() throws {
        let app = launch(["-seedBroken"])
        XCTAssertTrue(cover(app, "Broken Lamp").waitForExistence(timeout: 10))
        cover(app, "Broken Lamp").tap()
        let fix = app.buttons["player.fixIt"]
        XCTAssertTrue(fix.waitForExistence(timeout: 8), "error chip appears")
        sleep(1)
        let png = XCUIScreen.main.screenshot().pngRepresentation
        try? png.write(to: URL(filePath: "/tmp/curio-shots/07-player-error-chip.png"))
        fix.tap()
        let field = app.textFields["change.field"].exists ? app.textFields["change.field"] : app.textViews["change.field"]
        XCTAssertTrue(field.waitForExistence(timeout: 5), "Fix it opens the Change sheet")
        XCTAssertTrue((field.value as? String ?? "").contains("missingScoreBoard"), "prefilled with the error: \(String(describing: field.value))")

        // Restore take 1 from the sheet: the player reloads under it, the chip clears.
        let take1 = app.descendants(matching: .any)["take.1"].firstMatch
        XCTAssertTrue(take1.waitForExistence(timeout: 5))
        take1.tap()
        sleep(1)
        app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.06)).tap() // tap above the sheet to dismiss
        XCTAssertTrue(app.staticTexts["Take one works"].waitForExistence(timeout: 8), "player reloaded with the restored take")
        XCTAssertFalse(app.buttons["player.fixIt"].exists, "error chip cleared")
        sleep(4) // thumbnail capture for take 1 (checked from the host in NOTES)
    }
}
