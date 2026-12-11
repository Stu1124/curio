import XCTest

/// Verify-first (brief §3): per-curio localStorage isolation that survives relaunch, and CSP enforcement.
final class RuntimeProbeUITests: XCTestCase {
    @MainActor private func runProbe(_ mode: String) throws -> [String: String] {
        let app = XCUIApplication()
        app.launchArguments = ["-runtimeProbe", mode]
        app.launch()
        XCTAssertTrue(app.staticTexts["probe.done"].waitForExistence(timeout: 60), "probe did not finish")
        let json = app.staticTexts["probe.summary"].label
        let result = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(json.utf8)) as? [String: String], json)
        let attachment = XCTAttachment(string: json)
        attachment.name = "probe-\(mode)"
        attachment.lifetime = .keepAlways
        add(attachment)
        sleep(2) // let WebKit flush localStorage before the app goes away
        app.terminate()
        return result
    }

    @MainActor func testIsolationPersistenceAndCSP() throws {
        let write = try runProbe("write")
        XCTAssertEqual(write["a.origin"], "curio-app://probe-a")
        XCTAssertEqual(write["b.origin"], "curio-app://probe-b")
        XCTAssertEqual(write["b.sawA"], "false", "origin B must not see origin A's storage")
        XCTAssertEqual(write["a.readBack"], "true", "origin A reads its own value back")

        XCTAssertTrue(write["csp.fetch"]?.hasPrefix("blocked") == true, "CSP must block fetch: \(write)")
        XCTAssertEqual(write["csp.img"], "error", "CSP must block remote images")
        XCTAssertGreaterThanOrEqual(Int(write["csp.violations"] ?? "0") ?? 0, 2, "violations reported")
        XCTAssertEqual(write["control.violations"], "0")

        let read = try runProbe("read")
        XCTAssertEqual(read["a.persisted"], write["a.written"], "localStorage survives relaunch")
        XCTAssertEqual(read["b.persisted"], write["b.written"])
    }
}
