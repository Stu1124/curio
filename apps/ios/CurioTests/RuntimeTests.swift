import XCTest
import WebKit
@testable import Curio

final class RuntimeTests: XCTestCase {
    func testBlankSnapshotDetection() {
        let flat = UIGraphicsImageRenderer(size: CGSize(width: 40, height: 80)).image { ctx in
            UIColor.white.setFill(); ctx.fill(CGRect(x: 0, y: 0, width: 40, height: 80))
        }
        let drawn = UIGraphicsImageRenderer(size: CGSize(width: 40, height: 80)).image { ctx in
            UIColor(red: 0.06, green: 0.1, blue: 0.2, alpha: 1).setFill(); ctx.fill(CGRect(x: 0, y: 0, width: 40, height: 80))
            UIColor.systemYellow.setFill(); ctx.fill(CGRect(x: 8, y: 30, width: 24, height: 20))
        }
        XCTAssertTrue(CurioRuntime.isBlank(flat))
        XCTAssertFalse(CurioRuntime.isBlank(drawn))
    }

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

    /// Error messages posted straight to the handler (bypassing the shim) are capped natively, so
    /// "Fix it" never sends an instruction the API rejects (> 1000 chars).
    func testNativeErrorMessageValidation() {
        let long = CurioRuntime.runtimeError(from: ["type": "error", "message": String(repeating: "x", count: 50_000),
                                                    "line": NSNumber(value: 1e300), "col": NSNumber(value: Double.nan)])
        XCTAssertEqual(long.message.count, 500)
        XCTAssertEqual(long.line, 10_000_000)
        XCTAssertEqual(long.col, 0)
        XCTAssertLessThanOrEqual(long.fixInstruction.count, 1000)

        let junk = CurioRuntime.runtimeError(from: ["type": "error", "message": 42, "line": "7", "col": NSNumber(value: -3)])
        XCTAssertEqual(junk, RuntimeError(message: "Unknown error", line: 0, col: 0))
    }

    /// WebRTC bypasses CSP (ICE/STUN/TURN isn't `connect-src`), so it must not exist in a curio —
    /// not in the page, and not via a fresh iframe's globals either.
    @MainActor func testWebRTCIsUnavailable() async throws {
        let html = """
        <!DOCTYPE html><html><head></head><body><script>
        var out = {type:'probe', main: typeof RTCPeerConnection, frame: 'n/a', srcdoc: 'n/a', cands: 0};
        try { var f = document.createElement('iframe'); document.body.appendChild(f);
              out.frame = typeof f.contentWindow.RTCPeerConnection; } catch (e) { out.frame = 'threw'; }
        try { var Ctor = (out.frame === 'function') ? f.contentWindow.RTCPeerConnection : window.RTCPeerConnection;
              var pc = new Ctor({iceServers:[{urls:'stun:127.0.0.1:3478'}]}); pc.createDataChannel('x');
              pc.onicecandidate = function(e){ if (e.candidate) out.cands++; };
              pc.createOffer().then(function(o){ return pc.setLocalDescription(o); }).catch(function(){});
        } catch (e) {}
        var s = document.createElement('iframe'); s.srcdoc = '<script>parent.__srcdoc = typeof RTCPeerConnection<\\/script>';
        document.body.appendChild(s);
        setTimeout(function(){ out.srcdoc = String(window.__srcdoc); webkit.messageHandlers.hostkit.postMessage(out); }, 1500);
        </script></body></html>
        """
        let runtime = CurioRuntime(resolve: { _, _ in CurioSchemeHandler.Resource(data: Data(html.utf8)) })
        let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 390, height: 844))
        window.addSubview(runtime.webView)
        runtime.webView.frame = window.bounds
        window.isHidden = false
        let probe = expectation(description: "probe")
        var msg: [String: Any] = [:]
        runtime.onMessage = { m in if m["type"] as? String == "probe" { msg = m; probe.fulfill() } }
        runtime.load(host: "rtc-probe")
        await fulfillment(of: [probe], timeout: 15)
        XCTAssertEqual(msg["main"] as? String, "undefined", "\(msg)")
        XCTAssertNotEqual(msg["frame"] as? String, "function", "\(msg)")
        XCTAssertNotEqual(msg["srcdoc"] as? String, "function", "\(msg)")
        XCTAssertEqual((msg["cands"] as? NSNumber)?.intValue, 0, "no ICE gathering: \(msg)")
    }

    /// A curio can't navigate away (https or another curio's origin) or open windows.
    @MainActor func testNavigationLockdown() async throws {
        let id = UUID()
        let html = """
        <!DOCTYPE html><html><head></head><body><script>
        function post(m){ webkit.messageHandlers.hostkit.postMessage(m); }
        post({type:'probe', step:'start', origin: location.origin});
        setTimeout(function(){ location.href = 'https://example.com/'; }, 50);
        setTimeout(function(){ location.href = 'curio-app://other-curio/index.html'; }, 300);
        setTimeout(function(){ var w = window.open('https://example.com/'); post({type:'probe', step:'open', opened: !!w}); }, 600);
        setTimeout(function(){ post({type:'probe', step:'alive', origin: location.origin}); }, 1200);
        </script></body></html>
        """
        let runtime = CurioRuntime(resolve: { _, _ in CurioSchemeHandler.Resource(data: Data(html.utf8)) })
        let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 390, height: 844))
        window.addSubview(runtime.webView)
        runtime.webView.frame = window.bounds
        window.isHidden = false

        var messages: [[String: Any]] = []
        let alive = expectation(description: "alive")
        runtime.onMessage = { msg in
            guard msg["type"] as? String == "probe" else { return }
            messages.append(msg)
            if msg["step"] as? String == "alive" { alive.fulfill() }
        }
        runtime.load(id, take: 1)
        await fulfillment(of: [alive], timeout: 10)
        let host = "curio-app://\(id.uuidString.lowercased())"
        XCTAssertEqual(messages.filter { $0["step"] as? String == "start" }.count, 1, "page never reloaded elsewhere")
        XCTAssertEqual(messages.first { $0["step"] as? String == "open" }?["opened"] as? Bool, false, "window.open blocked")
        XCTAssertEqual(messages.last?["origin"] as? String, host, "still on its own origin")
        XCTAssertEqual(runtime.webView.url?.host(), id.uuidString.lowercased())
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
