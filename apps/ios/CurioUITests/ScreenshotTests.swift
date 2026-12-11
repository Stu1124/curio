import XCTest

/// Captures every Phase 1 screen (light, dark, larger text) to XCTAttachments and /tmp/curio-shots/.
final class ScreenshotTests: XCTestCase {
    static let outDir = URL(filePath: "/tmp/curio-shots")

    override func setUp() {
        continueAfterFailure = true
        try? FileManager.default.createDirectory(at: Self.outDir, withIntermediateDirectories: true)
        StoreKitReset.clear() // free-tier screens need a free account
    }

    @MainActor private func launch(_ extra: [String] = [], seed: Bool = true) -> XCUIApplication {
        let app = XCUIApplication()
        app.launchArguments = ["-resetState", "-skipOnboarding", "-demoAPI"] + (seed ? ["-seedFixtures"] : []) + extra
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

    // MARK: Phase 2 screens (all on -demoAPI: canned, timed streams; no network, no spend)

    /// Polls until `element.label` satisfies `match` (labels change as a build streams).
    @MainActor private func waitForLabel(_ element: XCUIElement, timeout: TimeInterval, _ match: (String) -> Bool) -> Bool {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if element.exists && match(element.label) { return true }
            usleep(150_000)
        }
        return false
    }

    /// Workbench → Build (start, mid, done) → Player → shelf, in one appearance.
    @MainActor private func makeFlow(_ appearance: String, prefix: Int) {
        let app = launch(["-appearance", appearance, "-demoBuildSeconds", "16"], seed: false)
        XCTAssertTrue(el(app, "makeBar").waitForExistence(timeout: 10))
        el(app, "makeBar").tap()
        XCTAssertTrue(el(app, "workbench.editor").waitForExistence(timeout: 5))
        sleep(1)
        shot("\(prefix)-workbench-\(appearance)")

        el(app, "idea.Keeper").tap()
        sleep(1)
        shot("\(prefix + 1)-workbench-idea-\(appearance)")

        el(app, "workbench.make").tap()
        XCTAssertTrue(el(app, "build").waitForExistence(timeout: 5), "Build screen")
        usleep(700_000)
        shot("\(prefix + 2)-build-start-\(appearance)")
        XCTAssertTrue(waitForLabel(el(app, "build.steps"), timeout: 12) { $0.uppercased().contains("BOATS") || $0.uppercased().contains("SCORING") },
                      "steps stream in")
        shot("\(prefix + 3)-build-mid-\(appearance)")
        XCTAssertTrue(waitForLabel(el(app, "build.elapsed"), timeout: 20) { $0.uppercased().hasPrefix("DONE") }, "done")
        usleep(500_000)
        shot("\(prefix + 4)-build-done-\(appearance)")

        // Hands over to the Player by itself.
        XCTAssertTrue(app.buttons["player.close"].waitForExistence(timeout: 8), "auto-transition into the Player")
        sleep(2)
        shot("\(prefix + 5)-player-new-\(appearance)")
        app.buttons["player.close"].tap()
        XCTAssertTrue(el(app, "cover.Harbor Light").waitForExistence(timeout: 5), "the new curio is on the shelf")
        sleep(1)
        shot("\(prefix + 6)-shelf-after-make-\(appearance)")
    }

    @MainActor func testMakeFlowLight() throws { makeFlow("light", prefix: 40) }
    @MainActor func testMakeFlowDark() throws { makeFlow("dark", prefix: 50) }

    @MainActor func testWorkbenchXXLAndPrintingTile() throws {
        let app = launch(["-appearance", "light", "-demoBuildSeconds", "30",
                          "-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryXXL"], seed: false)
        XCTAssertTrue(el(app, "makeBar").waitForExistence(timeout: 10))
        el(app, "makeBar").tap()
        XCTAssertTrue(el(app, "workbench.editor").waitForExistence(timeout: 5))
        sleep(1)
        shot("47-workbench-xxl")
        el(app, "workbench.shuffle").tap()
        sleep(1)
        el(app, "workbench.make").tap()
        XCTAssertTrue(el(app, "build.background").waitForExistence(timeout: 5))
        sleep(3)
        shot("48-build-xxl")
        // Keep building in the background → the shelf shows a printing cover; tap returns to Build.
        el(app, "build.background").tap()
        let tile = el(app, "shelf.printing")
        XCTAssertTrue(tile.waitForExistence(timeout: 5), "printing tile on the shelf")
        sleep(2)
        shot("49-shelf-printing-xxl")
        tile.tap()
        XCTAssertTrue(el(app, "build").waitForExistence(timeout: 5), "tile reopens the Build screen")
        el(app, "build.cancel").tap()
        XCTAssertTrue(el(app, "workbench.editor").waitForExistence(timeout: 5), "cancel returns to the editor")
    }

    /// A make that fails mid-stream: plain message, Try again / Edit the idea, prompt kept.
    @MainActor private func buildFailure(_ appearance: String, name: String) {
        let app = launch(["-appearance", appearance, "-demoFail", "upstream", "-demoBuildSeconds", "4"], seed: false)
        XCTAssertTrue(el(app, "makeBar").waitForExistence(timeout: 10))
        el(app, "makeBar").tap()
        el(app, "idea.Keeper").tap()
        el(app, "workbench.make").tap()
        XCTAssertTrue(el(app, "build.failure").waitForExistence(timeout: 15), "failure shown")
        XCTAssertTrue(el(app, "build.retry").exists && el(app, "build.edit").exists)
        sleep(1)
        shot(name)
        el(app, "build.edit").tap()
        let editor = el(app, "workbench.editor")
        XCTAssertTrue(editor.waitForExistence(timeout: 5))
        XCTAssertTrue((editor.value as? String ?? "").contains("lighthouse keeper"), "prompt kept: \(String(describing: editor.value))")
    }

    @MainActor func testBuildFailureLight() throws { buildFailure("light", name: "46-build-failed-light") }
    @MainActor func testBuildFailureDark() throws { buildFailure("dark", name: "56b-build-failed-dark") }

    /// A change that fails: inline message with Try again; the curio is unchanged.
    @MainActor func testChangeFailure() throws {
        let app = launch(["-appearance", "light", "-demoFail", "upstream", "-demoBuildSeconds", "4"])
        XCTAssertTrue(el(app, "cover.Lantern Drift").waitForExistence(timeout: 10))
        el(app, "cover.Lantern Drift").press(forDuration: 1.2)
        el(app, "Change").tap()
        let chip = app.buttons["change.chip.Add sound"]
        XCTAssertTrue(chip.waitForExistence(timeout: 5))
        chip.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
        XCTAssertTrue(el(app, "change.failure").waitForExistence(timeout: 15), "failure line")
        XCTAssertTrue(el(app, "change.retry").exists)
        XCTAssertFalse(el(app, "take.4").exists, "no new take")
        sleep(1)
        shot("69-change-failed-light")
    }

    /// The server says paywall mid-flow (the client thought a free make was left): paywall with
    /// the prompt kept; closing it returns to the editor with the prompt.
    @MainActor func testServerPaywallMidFlow() throws {
        let app = launch(["-appearance", "light", "-demoFail", "paywall"], seed: false)
        XCTAssertTrue(el(app, "makeBar").waitForExistence(timeout: 10))
        sleep(2)
        el(app, "makeBar").tap()
        el(app, "idea.Keeper").tap()
        el(app, "workbench.make").tap()
        XCTAssertTrue(el(app, "paywall.reason").waitForExistence(timeout: 8), "server paywall → paywall")
        sleep(1)
        el(app, "paywall.close").tap()
        let editor = el(app, "workbench.editor")
        XCTAssertTrue(editor.waitForExistence(timeout: 6), "back to the editor")
        XCTAssertTrue((editor.value as? String ?? "").contains("lighthouse keeper"), "prompt kept: \(String(describing: editor.value))")
    }

    /// Group tabs scroll the deck to that group; Shuffle fills the editor.
    @MainActor func testIdeaDeckTabsAndShuffle() throws {
        let app = launch(["-appearance", "light"], seed: false)
        XCTAssertTrue(el(app, "makeBar").waitForExistence(timeout: 10))
        el(app, "makeBar").tap()
        XCTAssertTrue(el(app, "workbench.editor").waitForExistence(timeout: 5))
        el(app, "Tools").tap()
        sleep(1)
        XCTAssertTrue(el(app, "idea.Twenty-Five").waitForExistence(timeout: 3) && el(app, "idea.Twenty-Five").isHittable,
                      "Tools tab brings the Tools cards into view")
        shot("47b-workbench-tools")
        el(app, "workbench.shuffle").tap()
        sleep(1)
        XCTAssertFalse((el(app, "workbench.editor").value as? String ?? "").isEmpty, "shuffle filled the editor")
        // Keyboard up at XXL is covered separately.
    }

    @MainActor func testWorkbenchKeyboardXXL() throws {
        let app = launch(["-appearance", "light", "-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryXXL"], seed: false)
        XCTAssertTrue(el(app, "makeBar").waitForExistence(timeout: 10))
        el(app, "makeBar").tap()
        let editor = el(app, "workbench.editor")
        XCTAssertTrue(editor.waitForExistence(timeout: 5))
        editor.tap()
        editor.typeText("A pocket metronome with a swinging pendulum")
        sleep(1)
        XCTAssertTrue(el(app, "workbench.make").isHittable, "Make it stays above the keyboard")
        shot("47c-workbench-keyboard-xxl")
    }

    @MainActor private func changeFlow(_ appearance: String, prefix: Int) {
        let app = launch(["-appearance", appearance])
        XCTAssertTrue(el(app, "cover.Lantern Drift").waitForExistence(timeout: 10))
        el(app, "cover.Lantern Drift").tap()
        XCTAssertTrue(app.buttons["player.change"].waitForExistence(timeout: 8))
        sleep(2)
        app.buttons["player.change"].tap()
        XCTAssertTrue(el(app, "take.1").waitForExistence(timeout: 5))
        sleep(1)
        shot("\(prefix)-change-medium-\(appearance)")
        // Chips sit in a horizontal scroll view inside the sheet; XCUITest sometimes calls them
        // not hittable there, so tap the element's centre.
        let chip = app.buttons["change.chip.Make it harder"]
        XCTAssertTrue(chip.waitForExistence(timeout: 3))
        chip.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
        XCTAssertTrue(el(app, "change.working").waitForExistence(timeout: 5))
        usleep(1_600_000)
        shot("\(prefix + 1)-change-working-\(appearance)")
        XCTAssertTrue(app.buttons["player.undo"].waitForExistence(timeout: 15), "landed slip")
        usleep(400_000)
        shot("\(prefix + 2)-player-landed-\(appearance)")
        // Takes list at the large detent, with the new take on top.
        app.buttons["player.change"].tap()
        XCTAssertTrue(el(app, "take.4").waitForExistence(timeout: 5), "new take listed")
        app.swipeUp()
        sleep(1)
        shot("\(prefix + 3)-change-takes-\(appearance)")
    }

    @MainActor func testChangeFlowLight() throws { changeFlow("light", prefix: 60) }
    @MainActor func testChangeFlowDark() throws { changeFlow("dark", prefix: 65) }

    @MainActor private func paywall(_ extra: [String], name: String) {
        let app = launch(["-demoFreeMakes", "0"] + extra, seed: false)
        XCTAssertTrue(el(app, "makeBar").waitForExistence(timeout: 10))
        sleep(2) // account loads: 0 free makes
        el(app, "makeBar").tap()
        el(app, "idea.Keeper").tap()
        el(app, "workbench.make").tap()
        XCTAssertTrue(el(app, "paywall.headline").waitForExistence(timeout: 6), "no makes left → paywall")
        sleep(3) // products + a turn of the cover fan
        shot(name)
    }

    @MainActor func testPaywallLight() throws { paywall(["-appearance", "light"], name: "70-paywall-light") }
    @MainActor func testPaywallDark() throws { paywall(["-appearance", "dark"], name: "71-paywall-dark") }
    @MainActor func testPaywallXXL() throws {
        paywall(["-appearance", "light", "-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryXXL"], name: "72-paywall-xxl")
    }

    @MainActor private func onboarding(_ appearance: String, prefix: Int) {
        let app = XCUIApplication()
        app.launchArguments = ["-resetState", "-demoAPI", "-appearance", appearance]
        app.launch()
        XCTAssertTrue(el(app, "onboarding.next").waitForExistence(timeout: 10))
        sleep(3)
        shot("\(prefix)-onboarding-1-\(appearance)")
        el(app, "onboarding.next").tap()
        sleep(2)
        shot("\(prefix + 1)-onboarding-2-\(appearance)")
        el(app, "onboarding.next").tap()
        sleep(2)
        shot("\(prefix + 2)-onboarding-3-\(appearance)")
        el(app, "onboarding.start").tap()
        XCTAssertTrue(el(app, "makeBar").waitForExistence(timeout: 5), "ends on the Shelf")
    }

    @MainActor func testOnboardingLight() throws { onboarding("light", prefix: 80) }
    @MainActor func testOnboardingDark() throws { onboarding("dark", prefix: 85) }

    @MainActor func testCoverLab() throws {
        let app = XCUIApplication()
        app.launchArguments = ["-coverLab", "-appearance", "light"]
        app.launch()
        sleep(3)
        shot("30-cover-lab")
    }
}
