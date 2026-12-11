import XCTest

/// End-to-end flows that need a real Worker but not a real model. They run against the mock
/// stack (no spend):
///
///     node services/api/scripts/mock-anthropic.mjs 8790 40 &
///     npx wrangler dev --port 8788 --var ANTHROPIC_BASE_URL:http://127.0.0.1:8790 \
///       --var ALLOW_DEBUG_TIER:true --var ALLOW_UNVERIFIED_ENTITLEMENTS:true --var FREE_MAKES:0 \
///       --persist-to /tmp/curio-mock-persist
///
/// Skipped when http://localhost:8788 isn't answering. Shelf share links use -demoAPI and always run.
final class FlowTests: XCTestCase {
    static let mockBase = "http://localhost:8788"
    static let shots = URL(filePath: "/tmp/curio-shots")

    override func setUp() {
        continueAfterFailure = false
        try? FileManager.default.createDirectory(at: Self.shots, withIntermediateDirectories: true)
        StoreKitReset.clear()
    }

    override func tearDown() {
        StoreKitReset.clear() // don't leave a Pro purchase behind for later runs
    }

    private func requireMockStack() throws {
        let sem = DispatchSemaphore(value: 0)
        nonisolated(unsafe) var ok = false
        var req = URLRequest(url: URL(string: "\(Self.mockBase)/health")!)
        req.timeoutInterval = 2
        URLSession.shared.dataTask(with: req) { _, resp, _ in
            ok = (resp as? HTTPURLResponse)?.statusCode == 200
            sem.signal()
        }.resume()
        _ = sem.wait(timeout: .now() + 3)
        try XCTSkipUnless(ok, "mock Worker not running on \(Self.mockBase)")
    }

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

    @MainActor private func startMake(_ app: XCUIApplication) {
        XCTAssertTrue(el(app, "makeBar").waitForExistence(timeout: 10))
        sleep(2) // account
        el(app, "makeBar").tap()
        if !el(app, "workbench.editor").waitForExistence(timeout: 5) {
            shot("99-flow-debug-no-workbench")
            XCTFail("Workbench didn't open")
        }
        el(app, "idea.Keeper").tap()
        el(app, "workbench.make").tap()
    }

    /// Taps through the StoreKit test confirmation sheet, wherever it is hosted.
    @MainActor private func confirmPurchase(_ app: XCUIApplication) -> Bool {
        let springboard = XCUIApplication(bundleIdentifier: "com.apple.springboard")
        let labels = ["Subscribe", "Confirm", "Purchase", "Buy", "Start Free Trial", "Try It Free"]
        var tapped = false
        let deadline = Date().addingTimeInterval(30)
        while Date() < deadline {
            var found: XCUIElement?
            for host in [app, springboard] {
                for label in labels where found == nil {
                    let b = host.buttons[label]
                    if b.exists && b.isHittable { found = b }
                }
            }
            guard let button = found else {
                if tapped { break } // sheet gone after our tap
                usleep(400_000)
                continue
            }
            sleep(1) // let the sheet finish presenting; an early tap is dropped
            button.tap()
            tapped = true
            sleep(3)
        }
        // A "You're all set" alert may follow.
        for ok in [springboard.buttons["OK"], app.buttons["OK"]] where ok.waitForExistence(timeout: 2) { ok.tap() }
        return tapped
    }

    /// Free, no makes left → paywall → StoreKit test purchase → the blocked make continues and
    /// lands in the Player. Real Worker (quota + unverified local JWS), mock model.
    @MainActor func testFreeGatePurchaseThenMakeContinues() throws {
        try requireMockStack()
        let app = XCUIApplication()
        app.launchArguments = ["-resetState", "-skipOnboarding", "-appearance", "light", "-apiBase", Self.mockBase, "-debugTier", "none"]
        app.launch()
        startMake(app)
        if !el(app, "paywall.headline").waitForExistence(timeout: 8) {
            shot("99-flow-debug-no-paywall")
            XCTFail("0 free makes → paywall instead of a build")
            return
        }
        XCTAssertTrue(el(app, "paywall.cta").waitForExistence(timeout: 8))
        sleep(2)
        shot("90-flow-paywall")
        el(app, "paywall.cta").tap()
        XCTAssertTrue(confirmPurchase(app), "StoreKit confirmation")
        // Purchase → paywall closes → the same make starts on its own.
        if !el(app, "build").waitForExistence(timeout: 20) {
            shot("99-flow-debug-after-purchase")
            print("HIERARCHY:\n\(app.debugDescription)")
            XCTFail("blocked make continued after purchase")
            return
        }
        sleep(3)
        shot("91-flow-after-purchase-building")
        XCTAssertTrue(app.buttons["player.close"].waitForExistence(timeout: 90), "landed in the Player")
        sleep(2)
        shot("92-flow-after-purchase-player")
    }

    /// Home mid-build, come back: still lands (job lives in the Durable Object; the app reattaches).
    @MainActor func testBackgroundMidBuildStillLands() throws {
        try requireMockStack()
        let app = XCUIApplication()
        app.launchArguments = ["-resetState", "-skipOnboarding", "-appearance", "light", "-apiBase", Self.mockBase, "-debugTier", "pro"]
        app.launch()
        startMake(app)
        XCTAssertTrue(el(app, "build").waitForExistence(timeout: 8))
        sleep(6)
        shot("93-flow-before-background")
        XCUIDevice.shared.press(.home)
        sleep(25)
        app.activate()
        XCTAssertTrue(el(app, "build").waitForExistence(timeout: 5) || app.buttons["player.close"].exists,
                      "Build screen is still there after coming back")
        shot("94-flow-after-foreground")
        XCTAssertTrue(app.buttons["player.close"].waitForExistence(timeout: 90), "landed in the Player")
    }

    /// Killed mid-build, relaunched: the printing tile is on the shelf, then the curio lands.
    @MainActor func testRelaunchMidBuildLandsInCabinet() throws {
        try requireMockStack()
        let app = XCUIApplication()
        let args = ["-skipOnboarding", "-appearance", "light", "-apiBase", Self.mockBase, "-debugTier", "pro"]
        app.launchArguments = ["-resetState"] + args
        app.launch()
        startMake(app)
        XCTAssertTrue(el(app, "build").waitForExistence(timeout: 8))
        sleep(8) // the job id is known and persisted
        app.terminate()
        app.launchArguments = args
        app.launch()
        XCTAssertTrue(el(app, "shelf.printing").waitForExistence(timeout: 10), "printing tile after relaunch")
        sleep(1)
        shot("95-flow-relaunch-printing")
        XCTAssertTrue(el(app, "cover.Mock Pond").waitForExistence(timeout: 90), "landed in the cabinet")
        XCTAssertFalse(el(app, "shelf.printing").exists, "tile replaced by the real cover")
        shot("96-flow-relaunch-landed")
    }

    /// Share link: free → paywall (share reason); Pro → the system share sheet with the link.
    @MainActor func testShareLink() throws {
        func menuShare(_ app: XCUIApplication) {
            let cover = el(app, "cover.Paper Drift")
            XCTAssertTrue(cover.waitForExistence(timeout: 10))
            sleep(2) // account
            cover.press(forDuration: 1.2)
            let item = el(app, "Share link")
            XCTAssertTrue(item.waitForExistence(timeout: 5))
            item.tap()
        }
        let free = XCUIApplication()
        free.launchArguments = ["-resetState", "-skipOnboarding", "-seedFixtures", "-appearance", "light", "-demoAPI"]
        free.launch()
        menuShare(free)
        XCTAssertTrue(el(free, "paywall.reason").waitForExistence(timeout: 6), "free → paywall")
        XCTAssertTrue(el(free, "paywall.reason").label.uppercased().contains("SHARE"))
        free.terminate()

        let pro = XCUIApplication()
        pro.launchArguments = ["-resetState", "-skipOnboarding", "-seedFixtures", "-appearance", "light", "-demoAPI", "-debugTier", "pro"]
        pro.launch()
        menuShare(pro)
        let sheet = pro.otherElements["ActivityListView"].firstMatch
        XCTAssertTrue(sheet.waitForExistence(timeout: 8) || pro.navigationBars["UIActivityContentView"].waitForExistence(timeout: 2),
                      "share sheet with the link")
        sleep(1)
        shot("97-share-link-sheet")
    }
}
