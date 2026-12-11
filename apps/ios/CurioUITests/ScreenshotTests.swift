import XCTest

/// Captures every Phase 1 screen (light, dark, larger text) to XCTAttachments and /tmp/curio-shots/.
final class ScreenshotTests: XCTestCase {
    static let outDir = URL(filePath: "/tmp/curio-shots")

    override func setUp() {
        continueAfterFailure = true
        try? FileManager.default.createDirectory(at: Self.outDir, withIntermediateDirectories: true)
    }

    @MainActor private func launch(_ extra: [String] = [], seed: Bool = true) -> XCUIApplication {
        let app = XCUIApplication()
        app.launchArguments = ["-resetState", "-skipOnboarding"] + (seed ? ["-seedFixtures"] : []) + extra
        app.launch()
        return app
    }

    /// Any element by identifier or label, whatever its type.
    @MainActor private func el(_ app: XCUIApplication, _ id: String) -> XCUIElement {
        app.descendants(matching: .any).matching(NSPredicate(format: "identifier == %@ OR label == %@", id, id)).firstMatch
    }

    @MainActor private func firstCover(_ app: XCUIApplication) -> XCUIElement {
        app.descendants(matching: .any).matching(NSPredicate(format: "identifier BEGINSWITH 'cover.'")).firstMatch
    }

    @MainActor private func shot(_ name: String) {
        let png = XCUIScreen.main.screenshot().pngRepresentation
        let attachment = XCTAttachment(data: png, uniformTypeIdentifier: "public.png")
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
        try? png.write(to: Self.outDir.appending(path: "\(name).png"))
    }

    @MainActor private func openAndCloseMenu(_ app: XCUIApplication, shotName: String) {
        let cover = firstCover(app)
        XCTAssertTrue(cover.waitForExistence(timeout: 5))
        cover.press(forDuration: 1.2)
        let export = el(app, "Export HTML")
        XCTAssertTrue(export.waitForExistence(timeout: 5), "context menu shows Export HTML")
        sleep(1)
        shot(shotName)
        // Dismiss by tapping outside the menu, then wait for it to go.
        app.coordinate(withNormalizedOffset: CGVector(dx: 0.9, dy: 0.06)).tap()
        let gone = XCTNSPredicateExpectation(predicate: NSPredicate(format: "exists == false"), object: export)
        _ = XCTWaiter.wait(for: [gone], timeout: 4)
        sleep(1)
    }

    @MainActor func testShelfPlayerMenuSettingsLight() throws {
        let app = launch(["-appearance", "light"])
        XCTAssertTrue(el(app, "makeBar").waitForExistence(timeout: 10))
        sleep(1)
        shot("01-shelf-light")

        // Play: zoom into the player.
        firstCover(app).tap()
        let close = el(app, "player.close")
        XCTAssertTrue(close.waitForExistence(timeout: 8))
        sleep(3) // let the game draw its title screen
        shot("02-player")

        // Start the game, then check a vertical swipe mid-screen stays in the game.
        app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.62)).tap()
        sleep(1)
        app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.45))
            .press(forDuration: 0.05, thenDragTo: app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.9)))
        sleep(1)
        XCTAssertTrue(close.exists, "a vertical swipe inside the game must not close the player")
        sleep(2)
        shot("02b-player-playing")

        // Swipe down from the top edge closes.
        app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.085))
            .press(forDuration: 0.05, thenDragTo: app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.45)))
        XCTAssertTrue(el(app, "makeBar").waitForExistence(timeout: 5), "top-edge swipe returns to the shelf")
        let closed = XCTNSPredicateExpectation(predicate: NSPredicate(format: "exists == false"), object: close)
        XCTAssertEqual(XCTWaiter.wait(for: [closed], timeout: 5), .completed, "player closed")
        sleep(1)

        // Settings.
        el(app, "shelf.settings").tap()
        XCTAssertTrue(el(app, "settings.done").waitForExistence(timeout: 5))
        sleep(2) // products + account
        shot("04-settings")
        app.swipeUp()
        sleep(1)
        shot("05-settings-lower")
        app.swipeUp()
        sleep(1)
        shot("06-settings-debug")
        el(app, "settings.done").tap()
        sleep(1)

        openAndCloseMenu(app, shotName: "03-context-menu")
    }

    @MainActor func testDark() throws {
        let app = launch(["-appearance", "dark"])
        XCTAssertTrue(el(app, "makeBar").waitForExistence(timeout: 10))
        sleep(1)
        shot("10-shelf-dark")
        el(app, "shelf.settings").tap()
        XCTAssertTrue(el(app, "settings.done").waitForExistence(timeout: 5))
        sleep(2)
        shot("12-settings-dark")
        el(app, "settings.done").tap()
        sleep(1)
        firstCover(app).tap()
        XCTAssertTrue(el(app, "player.close").waitForExistence(timeout: 8))
        sleep(3)
        shot("13-player-dark")
        el(app, "player.close").tap()
        sleep(2)
        openAndCloseMenu(app, shotName: "11-context-menu-dark")
    }

    @MainActor func testEmptyStateAndLargerText() throws {
        // No seeded "Yours": dashed empty cover, starters below. Larger Dynamic Type.
        let app = launch(["-appearance", "light", "-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryXXL"], seed: false)
        XCTAssertTrue(el(app, "makeBar").waitForExistence(timeout: 10))
        XCTAssertTrue(el(app, "shelf.empty").exists)
        sleep(1)
        shot("20-shelf-empty-xxl")
        el(app, "shelf.settings").tap()
        XCTAssertTrue(el(app, "settings.done").waitForExistence(timeout: 5))
        sleep(2)
        shot("21-settings-xxl")
    }

    @MainActor func testCoverLab() throws {
        let app = XCUIApplication()
        app.launchArguments = ["-coverLab", "-appearance", "light"]
        app.launch()
        sleep(3)
        shot("30-cover-lab")
    }
}
