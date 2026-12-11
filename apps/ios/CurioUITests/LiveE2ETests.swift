import XCTest

/// A real make and a real change through the UI, then restoring take 1. Spends real generations,
/// so it only runs when asked:
///
///     TEST_RUNNER_CURIO_LIVE=1 xcodebuild test … -only-testing:CurioUITests/LiveE2ETests
///
/// `TEST_RUNNER_CURIO_LIVE_BASE` overrides the API (default http://localhost:8787, the live-key
/// worker from scripts/dev.sh). Point it at the mock worker (:8788) to rehearse for free.
/// Uses -debugTier pro so quota never gets in the way.
final class LiveE2ETests: XCTestCase {
    static let shots = URL(filePath: "/tmp/curio-shots")

    @MainActor private func el(_ app: XCUIApplication, _ id: String) -> XCUIElement {
        app.descendants(matching: .any).matching(NSPredicate(format: "identifier == %@ OR label == %@", id, id)).firstMatch
    }

    @MainActor private func shot(_ name: String) {
        let png = XCUIScreen.main.screenshot().pngRepresentation
        let a = XCTAttachment(data: png, uniformTypeIdentifier: "public.png")
        a.name = name
        a.lifetime = .keepAlways
        add(a)
        try? png.write(to: Self.shots.appending(path: "\(name).png"))
    }

    private func log(_ start: Date, _ what: String) {
        print(String(format: "LIVE %6.1fs  %@", Date().timeIntervalSince(start), what))
    }

    @MainActor func testRealMakeChangeRestore() throws {
        let env = ProcessInfo.processInfo.environment
        try XCTSkipUnless(env["CURIO_LIVE"] == "1", "set TEST_RUNNER_CURIO_LIVE=1 to spend real generations")
        let base = env["CURIO_LIVE_BASE"] ?? "http://localhost:8787"
        let prefix = base.contains("8787") ? "live" : "rehearsal"
        continueAfterFailure = false

        let app = XCUIApplication()
        app.launchArguments = ["-resetState", "-skipOnboarding", "-appearance", "light", "-apiBase", base, "-debugTier", "pro"]
        app.launch()
        XCTAssertTrue(el(app, "makeBar").waitForExistence(timeout: 10))
        sleep(2)

        // Make: type a prompt and tap Make it.
        el(app, "makeBar").tap()
        let editor = el(app, "workbench.editor")
        XCTAssertTrue(editor.waitForExistence(timeout: 5))
        editor.tap()
        editor.typeText("A lighthouse keeper game: drag the beam across a night sea to guide small boats past the rocks into the harbor. Boats come faster over time.")
        shot("\(prefix)-01-workbench")
        let start = Date()
        el(app, "workbench.make").tap()
        log(start, "make tapped")
        XCTAssertTrue(el(app, "build").waitForExistence(timeout: 10))

        // Watch it build: first title, first step, a mid-way frame, done.
        let title = el(app, "build.title")
        let deadlineMeta = Date().addingTimeInterval(120)
        while Date() < deadlineMeta, title.exists, title.label == "Planning it out" { usleep(250_000) }
        log(start, "meta: \(title.exists ? title.label : "?")")
        shot("\(prefix)-02-build-meta")
        sleep(15)
        log(start, "step: \(el(app, "build.steps").label)")
        shot("\(prefix)-03-build-mid")
        let elapsed = el(app, "build.elapsed")
        let deadlineDone = Date().addingTimeInterval(300)
        var sawDone = false
        while Date() < deadlineDone {
            if elapsed.exists, elapsed.label.uppercased().hasPrefix("DONE") { sawDone = true; break }
            if el(app, "build.failure").exists { break }
            if app.buttons["player.close"].exists { break }
            usleep(200_000)
        }
        if el(app, "build.failure").exists {
            shot("\(prefix)-xx-build-failed")
            XCTFail("make failed: \(el(app, "build.failure").label)")
            return
        }
        log(start, "done (saw Done frame: \(sawDone)) \(elapsed.exists ? elapsed.label : "")")
        if sawDone { shot("\(prefix)-04-build-done") }
        XCTAssertTrue(app.buttons["player.close"].waitForExistence(timeout: 15), "auto-transition into the Player")
        log(start, "in the Player")
        sleep(4) // title screen + thumbnail capture
        shot("\(prefix)-05-player")

        // Change: through the Change sheet.
        app.buttons["player.change"].tap()
        let field = app.textFields["change.field"].exists ? app.textFields["change.field"] : app.textViews["change.field"]
        XCTAssertTrue(field.waitForExistence(timeout: 5))
        field.tap()
        field.typeText("Make the boats a little slower for the first 20 seconds and show the score bigger at the top")
        app.buttons["change.send"].tap()
        let changeStart = Date()
        log(start, "change sent")
        XCTAssertTrue(el(app, "change.working").waitForExistence(timeout: 10))
        let undo = app.buttons["player.undo"]
        var tookWorkingShot = false
        let deadlineChange = Date().addingTimeInterval(300)
        while Date() < deadlineChange && !undo.exists {
            if !tookWorkingShot && Date().timeIntervalSince(changeStart) > 8 && el(app, "change.working").exists {
                shot("\(prefix)-06-change-working")
                tookWorkingShot = true
            }
            if el(app, "change.failure").exists { break }
            usleep(250_000)
        }
        if el(app, "change.failure").exists {
            shot("\(prefix)-xx-change-failed")
            XCTFail("change failed: \(el(app, "change.failure").label)")
            return
        }
        XCTAssertTrue(undo.exists, "landed slip")
        log(changeStart, "change landed: \(el(app, "player.landed").label)")
        shot("\(prefix)-07-player-take2")
        sleep(4)

        // Takes: restore take 1.
        app.buttons["player.change"].tap()
        XCTAssertTrue(el(app, "take.2").waitForExistence(timeout: 5))
        app.swipeUp()
        sleep(1)
        shot("\(prefix)-08-takes")
        el(app, "take.1").tap()
        sleep(1)
        XCTAssertTrue(el(app, "take.1").label.lowercased().contains("playing"), "take 1 is current again: \(el(app, "take.1").label)")
        shot("\(prefix)-09-restored-take1")
        app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.05)).tap()
        sleep(3)
        shot("\(prefix)-10-player-take1")
        log(start, "restored take 1")
    }
}
