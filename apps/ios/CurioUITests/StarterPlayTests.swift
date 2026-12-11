import XCTest

/// Plays every bundled starter in the real runtime (WKWebView on the curio-app scheme, CSP,
/// hostkit shim, WebRTC stripping): opens it, starts it, plays a little, and checks that the
/// screen reacts and no "Something broke" chip appears. Costs nothing: no API calls.
final class StarterPlayTests: XCTestCase {
    static let titles = ["Lantern Drift", "Springline", "Sway Tower", "Lumen Lanes", "Pocket Groove", "Table Night"]

    @MainActor func testEveryStarterPlays() throws {
        let app = XCUIApplication()
        app.launchArguments = ["-resetState", "-skipOnboarding", "-appearance", "light"]
        app.launch()
        try? FileManager.default.createDirectory(atPath: "/tmp/curio-shots", withIntermediateDirectories: true)

        for (i, title) in Self.titles.enumerated() {
            let cover = app.descendants(matching: .any).matching(identifier: "cover.\(title)").firstMatch
            var tries = 0
            while !(cover.exists && cover.isHittable) && tries < 8 { app.swipeUp(velocity: .slow); tries += 1 }
            XCTAssertTrue(cover.waitForExistence(timeout: 5), "\(title): cover on the shelf")
            cover.tap()

            let close = app.buttons["player.close"]
            XCTAssertTrue(close.waitForExistence(timeout: 8), "\(title): player opens")
            sleep(2)
            let before = XCUIScreen.main.screenshot()
            try? before.pngRepresentation.write(to: URL(filePath: "/tmp/curio-shots/s\(i)-\(slug(title))-title.png"))

            // Start: the game's own start control if the web view exposes one, else mid-screen.
            let web = app.webViews.firstMatch
            let start = web.descendants(matching: .any)
                .matching(NSPredicate(format: "label CONTAINS[c] 'start' OR label CONTAINS[c] 'play' OR label CONTAINS[c] 'begin'"))
                .firstMatch
            if start.exists && start.isHittable { start.tap() } else {
                app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.62)).tap()
            }
            sleep(1)
            // Play a little: taps across the board and a couple of horizontal drags.
            for (x, y) in [(0.3, 0.7), (0.7, 0.7), (0.5, 0.5), (0.3, 0.4), (0.7, 0.55)] {
                app.coordinate(withNormalizedOffset: CGVector(dx: x, dy: y)).tap()
            }
            app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.72))
                .press(forDuration: 0.05, thenDragTo: app.coordinate(withNormalizedOffset: CGVector(dx: 0.2, dy: 0.72)))
            app.coordinate(withNormalizedOffset: CGVector(dx: 0.2, dy: 0.72))
                .press(forDuration: 0.05, thenDragTo: app.coordinate(withNormalizedOffset: CGVector(dx: 0.8, dy: 0.72)))
            sleep(2)
            let after = XCUIScreen.main.screenshot()
            try? after.pngRepresentation.write(to: URL(filePath: "/tmp/curio-shots/s\(i)-\(slug(title))-playing.png"))

            XCTAssertFalse(app.buttons["player.fixIt"].exists, "\(title): no 'Something broke' chip")
            XCTAssertNotEqual(before.pngRepresentation, after.pngRepresentation, "\(title): screen reacts to play")

            // Back to the shelf (the ✕ is always tappable, even dimmed).
            close.tap()
            let gone = XCTNSPredicateExpectation(predicate: NSPredicate(format: "exists == false"), object: close)
            XCTAssertEqual(XCTWaiter.wait(for: [gone], timeout: 5), .completed, "\(title): player closes")
            sleep(1)
        }
    }

    private func slug(_ s: String) -> String { s.lowercased().replacingOccurrences(of: " ", with: "-") }
}
