import XCTest
import WebKit
@testable import Curio

final class RuntimeTests: XCTestCase {
    func testViewportInjectedOnlyWhenMissing() {
        let without = Data("<!DOCTYPE html><html><head><title>x</title></head><body></body></html>".utf8)
        let out = String(data: CurioSchemeHandler.prepareHTML(without), encoding: .utf8)!
        XCTAssertTrue(out.contains(#"<head><meta name="viewport""#))
        XCTAssertTrue(out.contains("viewport-fit=cover"))

        let with = Data(#"<html><head><meta name="viewport" content="width=device-width"></head></html>"#.utf8)
        XCTAssertEqual(CurioSchemeHandler.prepareHTML(with), with)
    }

    func testCSPForbidsNetwork() {
        let csp = CurioSchemeHandler.contentSecurityPolicy
        XCTAssertTrue(csp.contains("default-src 'none'"))
        XCTAssertTrue(csp.contains("connect-src 'none'"))
        XCTAssertFalse(csp.contains("http"))
    }

    func testCurioURLIsPerCurioOriginWithTakeQuery() {
        let id = UUID()
        let url = CurioSchemeHandler.url(for: id, take: 3)
        XCTAssertEqual(url.scheme, "curio-app")
        XCTAssertEqual(url.host(), id.uuidString.lowercased())
        XCTAssertEqual(url.path(), "/index.html")
        XCTAssertEqual(url.query(), "take=3")
    }

    func testRuntimeErrorFixInstruction() {
        XCTAssertEqual(RuntimeError(message: "x is undefined", line: 42, col: 3).fixInstruction, "Fix this error: x is undefined (line 42)")
        XCTAssertEqual(RuntimeError(message: "boom", line: 0, col: 0).fixInstruction, "Fix this error: boom")
    }

    /// Loads a page that throws and checks the shim reports it, and that hostkit exists.
    @MainActor func testShimReportsErrorsAndExposesHostkit() async throws {
        let html = """
        <!DOCTYPE html><html><head></head><body><script>
        webkit.messageHandlers.hostkit.postMessage({type:'probe', has: typeof window.hostkit, v: hostkit.version,
          sa: typeof hostkit.safeArea.top, sel: getComputedStyle(document.body).webkitUserSelect || ''});
        setTimeout(function(){ undefinedFunction(); }, 10);
        </script></body></html>
        """
        let runtime = CurioRuntime(resolve: { _, _ in CurioSchemeHandler.Resource(data: Data(html.utf8)) },
                                   safeArea: UIEdgeInsets(top: 59, left: 0, bottom: 34, right: 0))
        let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 390, height: 844))
        window.addSubview(runtime.webView)
        runtime.webView.frame = window.bounds
        window.isHidden = false

        let probe = expectation(description: "probe")
        let error = expectation(description: "error")
        var probeMsg: [String: Any] = [:]
        runtime.onMessage = { msg in
            if msg["type"] as? String == "probe" { probeMsg = msg; probe.fulfill() }
        }
        runtime.onError = { _ in error.fulfill() }
        runtime.load(host: "test-shim")
        await fulfillment(of: [probe, error], timeout: 10)
        XCTAssertEqual(probeMsg["has"] as? String, "object")
        XCTAssertEqual((probeMsg["v"] as? NSNumber)?.intValue, 1)
        XCTAssertEqual(probeMsg["sa"] as? String, "number")
        XCTAssertTrue(runtime.lastError?.message.contains("undefinedFunction") == true, "\(String(describing: runtime.lastError))")
        XCTAssertGreaterThan(runtime.lastError?.line ?? 0, 0)
    }
}
