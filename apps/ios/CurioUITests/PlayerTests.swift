import XCTest

/// Player gestures: a vertical swipe inside a game stays in the game; a drag from the top edge closes.
final class PlayerTests: XCTestCase {
    @MainActor func testCloseTapOnly() throws { // TEMP diagnostic
        let app = XCUIApplication()
        app.launchArguments = ["-resetState", "-skipOnboarding", "-seedFixtures", "-noEdgePan", "-noZoom", "-noDefer"]
        app.launch()
        let cover = app.descendants(matching: .any).matching(NSPredicate(format: "identifier BEGINSWITH 'cover.'")).firstMatch
        XCTAssertTrue(cover.waitForExistence(timeout: 10))
        cover.tap()
        let close = app.buttons["player.close"]
        XCTAssertTrue(close.waitForExistence(timeout: 8))
        sleep(2)
        close.tap()
        let gone = XCTNSPredicateExpectation(predicate: NSPredicate(format: "exists == false"), object: close)
        XCTAssertEqual(XCTWaiter.wait(for: [gone], timeout: 5), .completed, "✕ closes without edge pan")
    }

    @MainActor func testSwipesAndClose() throws {
        let app = XCUIApplication()
        app.launchArguments = ["-resetState", "-skipOnboarding", "-seedFixtures", "-appearance", "light"]
        app.launch()
        let cover = app.descendants(matching: .any).matching(NSPredicate(format: "identifier BEGINSWITH 'cover.'")).firstMatch
        XCTAssertTrue(cover.waitForExistence(timeout: 10))
        cover.tap()
        sleep(3)
        let close = app.buttons["player.close"]
        XCTAssertTrue(close.waitForExistence(timeout: 5), "close button visible")
        // Start the game: from here it calls preventDefault() on touches, the hard case for native gestures.
        app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.62)).tap()
        sleep(1)

        app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.45))
            .press(forDuration: 0.05, thenDragTo: app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.9)))
        sleep(1)
        XCTAssertTrue(close.exists, "mid-screen swipe must not close")

        // Just below the Dynamic Island (the island itself belongs to the system).
        app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.085))
            .press(forDuration: 0.05, thenDragTo: app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.45)))
        let gone = XCTNSPredicateExpectation(predicate: NSPredicate(format: "exists == false"), object: close)
        XCTAssertEqual(XCTWaiter.wait(for: [gone], timeout: 5), .completed, "top-edge drag closes")

        // ✕ closes too (the capsule sits in the band beside the Dynamic Island).
        sleep(1)
        cover.tap()
        XCTAssertTrue(close.waitForExistence(timeout: 8))
        sleep(4) // capsule has dimmed to 30%; it must still be tappable
        print("CLOSE-DIAG frame=\(close.frame) hittable=\(close.isHittable)")
        close.tap()
        sleep(1)
        print("CLOSE-DIAG after tap exists=\(close.exists)\n\(app.debugDescription.prefix(1500))")
        let gone2 = XCTNSPredicateExpectation(predicate: NSPredicate(format: "exists == false"), object: close)
        XCTAssertEqual(XCTWaiter.wait(for: [gone2], timeout: 5), .completed, "✕ closes")
    }
}
