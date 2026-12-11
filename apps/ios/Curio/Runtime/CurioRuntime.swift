import SwiftUI
import WebKit
import os

/// An error a running curio reported through the shim.
nonisolated struct RuntimeError: Equatable, Sendable {
    var message: String
    var line: Int
    var col: Int

    /// Instruction for a "Fix it" change.
    var fixInstruction: String {
        line > 0 ? "Fix this error: \(message) (line \(line))" : "Fix this error: \(message)"
    }
}

/// Owns one locked-down WKWebView that runs curios.
///
/// - Each curio is served from `curio-app://<uuid>/` (own origin → own localStorage).
/// - CSP response header blocks all network; navigation away from the curio's origin is cancelled.
/// - `hostkit-runtime.js` is injected at document start; it reports errors and haptics back here.
@Observable
@MainActor
final class CurioRuntime: NSObject {
    let webView: WKWebView
    private(set) var loadedKey: LoadKey?
    private(set) var isLoaded = false
    private(set) var lastError: RuntimeError?
    private(set) var isPaused = false

    /// Called for every error the page reports (after de-dupe in the shim).
    var onError: ((RuntimeError) -> Void)?
    /// DEBUG probes receive their raw messages here.
    var onMessage: (([String: Any]) -> Void)?

    struct LoadKey: Equatable { var id: UUID; var take: Int }

    private let log = Logger(subsystem: "com.aristu.curio", category: "runtime")
    private let schemeHandler: CurioSchemeHandler
    private var lastHaptic = Date.distantPast

    init(resolve: @escaping CurioSchemeHandler.Resolver, safeArea: UIEdgeInsets = .zero) {
        let handler = CurioSchemeHandler(resolve: resolve)
        schemeHandler = handler

        let config = WKWebViewConfiguration()
        config.setURLSchemeHandler(handler, forURLScheme: CurioSchemeHandler.scheme)
        config.websiteDataStore = .default()
        config.allowsInlineMediaPlayback = true
        config.mediaTypesRequiringUserActionForPlayback = []
        config.allowsPictureInPictureMediaPlayback = false
        config.preferences.isElementFullscreenEnabled = false
        config.preferences.javaScriptCanOpenWindowsAutomatically = false
        config.dataDetectorTypes = []
        config.userContentController.addUserScript(Self.networkLockScript)
        config.userContentController.addUserScript(Self.runtimeScript(safeArea: safeArea))

        webView = WKWebView(frame: .zero, configuration: config)
        super.init()

        config.userContentController.add(WeakScriptHandler(self), name: "hostkit")
        webView.navigationDelegate = self
        webView.uiDelegate = self
        webView.allowsLinkPreview = false
        webView.allowsBackForwardNavigationGestures = false
        webView.isOpaque = false
        webView.backgroundColor = .clear
        webView.scrollView.bounces = false
        webView.scrollView.alwaysBounceVertical = false
        webView.scrollView.contentInsetAdjustmentBehavior = .never
        webView.scrollView.showsVerticalScrollIndicator = false
        webView.scrollView.showsHorizontalScrollIndicator = false
        webView.scrollView.pinchGestureRecognizer?.isEnabled = false
        #if DEBUG
        webView.isInspectable = true
        #endif
    }

    /// WebRTC is not covered by CSP (`connect-src` doesn't apply to ICE/STUN/TURN), and WKWebView
    /// exposes it on the curio origin (a secure context), so a page could send UDP to any host.
    /// Curios never need it: remove it in every frame before page code runs.
    static let networkLockScript = WKUserScript(source: """
        (function(){["RTCPeerConnection","webkitRTCPeerConnection","RTCIceTransport","RTCDtlsTransport","RTCSctpTransport"].forEach(function(n){try{delete window[n]}catch(e){}try{if(n in window)Object.defineProperty(window,n,{value:undefined,writable:false,configurable:false})}catch(e){}})})();
        """, injectionTime: .atDocumentStart, forMainFrameOnly: false)

    static func runtimeScript(safeArea: UIEdgeInsets) -> WKUserScript {
        let shim = Bundle.main.url(forResource: "hostkit-runtime", withExtension: "js")
            .flatMap { try? String(contentsOf: $0, encoding: .utf8) } ?? ""
        let initJS = "window.__HOSTKIT_INIT__={safeArea:{top:\(Int(safeArea.top)),right:\(Int(safeArea.right)),bottom:\(Int(safeArea.bottom)),left:\(Int(safeArea.left))}};\n"
        return WKUserScript(source: initJS + shim, injectionTime: .atDocumentStart, forMainFrameOnly: true)
    }

    // MARK: Loading

    /// Loads a curio's take. No-op if that exact take is already loaded.
    func load(_ id: UUID, take: Int, force: Bool = false) {
        let key = LoadKey(id: id, take: take)
        guard force || key != loadedKey else { return }
        loadedKey = key
        isLoaded = false
        lastError = nil
        // isPaused is kept: a take that lands under a sheet starts paused (re-applied on "ready").
        let request = URLRequest(url: CurioSchemeHandler.url(for: id, take: take), cachePolicy: .reloadIgnoringLocalCacheData)
        webView.load(request)
    }

    /// Loads an arbitrary host on the curio scheme (DEBUG probes).
    func load(host: String, path: String = "/index.html") {
        loadedKey = nil
        isLoaded = false
        webView.load(URLRequest(url: URL(string: "\(CurioSchemeHandler.scheme)://\(host)\(path)")!))
    }

    func reload() {
        guard let key = loadedKey else { return }
        load(key.id, take: key.take, force: true)
    }

    // MARK: Pause / resume

    func pause() {
        guard !isPaused else { return }
        isPaused = true
        webView.evaluateJavaScript("window.__hostkit_pause && window.__hostkit_pause()")
    }

    func resume() {
        guard isPaused else { return }
        isPaused = false
        webView.evaluateJavaScript("window.__hostkit_resume && window.__hostkit_resume()")
    }

    func updateSafeArea(_ insets: UIEdgeInsets) {
        let js = "window.__hostkit_setSafeArea && window.__hostkit_setSafeArea({top:\(Int(insets.top)),right:\(Int(insets.right)),bottom:\(Int(insets.bottom)),left:\(Int(insets.left))})"
        webView.evaluateJavaScript(js)
    }

    func clearError() { lastError = nil }

    // MARK: Snapshot

    /// A small snapshot of the running game, for take thumbnails.
    func snapshot(width: CGFloat = 240) async -> UIImage? {
        guard webView.bounds.width > 0 else { return nil }
        let config = WKSnapshotConfiguration()
        config.snapshotWidth = NSNumber(value: Double(width))
        config.afterScreenUpdates = false
        return try? await webView.takeSnapshot(configuration: config)
    }

    /// True when an image is one flat colour (a web view that hadn't painted yet). Samples an 8×8
    /// downscale and compares the brightest and darkest samples.
    nonisolated static func isBlank(_ image: UIImage) -> Bool {
        guard let cg = image.cgImage else { return true }
        let n = 8
        var px = [UInt8](repeating: 0, count: n * n * 4)
        let drawn = px.withUnsafeMutableBytes { buf -> Bool in
            guard let ctx = CGContext(data: buf.baseAddress, width: n, height: n, bitsPerComponent: 8, bytesPerRow: n * 4,
                                      space: CGColorSpaceCreateDeviceRGB(),
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return false }
            ctx.interpolationQuality = .medium
            ctx.draw(cg, in: CGRect(x: 0, y: 0, width: n, height: n))
            return true
        }
        guard drawn else { return true }
        var lo = Int.max, hi = Int.min
        for i in 0..<(n * n) {
            let v = Int(px[i * 4]) + Int(px[i * 4 + 1]) + Int(px[i * 4 + 2])
            lo = min(lo, v)
            hi = max(hi, v)
        }
        return hi - lo < 12
    }

    // MARK: Messages

    fileprivate func receive(_ body: Any) {
        guard let msg = body as? [String: Any], let type = msg["type"] as? String else { return }
        onMessage?(msg)
        switch type {
        case "haptic":
            // Rate-limit so a runaway loop can't buzz the phone continuously.
            let now = Date()
            guard now.timeIntervalSince(lastHaptic) > 0.04, let kind = msg["kind"] as? String else { return }
            lastHaptic = now
            Haptics.play(kind)
        case "error":
            let err = Self.runtimeError(from: msg)
            log.error("curio error: \(err.message, privacy: .public) line \(err.line)")
            if lastError == nil { lastError = err }
            onError?(err)
        case "ready":
            isLoaded = true
            if isPaused { webView.evaluateJavaScript("window.__hostkit_pause && window.__hostkit_pause()") }
        default:
            break
        }
    }

    /// Page code can call `webkit.messageHandlers.hostkit.postMessage` directly, skipping the shim's
    /// limits, so native re-applies them: the message is capped like the shim does (500 chars, so a
    /// "Fix it" instruction stays under the API's 1000-char limit) and line/col are sane integers.
    nonisolated static func runtimeError(from msg: [String: Any]) -> RuntimeError {
        func int(_ v: Any?) -> Int {
            guard let d = (v as? NSNumber)?.doubleValue, d.isFinite else { return 0 }
            return Int(min(max(d, 0), 10_000_000))
        }
        let raw = (msg["message"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return RuntimeError(message: raw.isEmpty ? "Unknown error" : String(raw.prefix(500)),
                            line: int(msg["line"]), col: int(msg["col"]))
    }

    // MARK: Website data

    /// Removes localStorage etc. for one curio origin (on delete). Best effort.
    static func purgeWebsiteData(for id: UUID) {
        let store = WKWebsiteDataStore.default()
        let host = id.uuidString.lowercased()
        store.fetchDataRecords(ofTypes: WKWebsiteDataStore.allWebsiteDataTypes()) { records in
            let matching = records.filter { $0.displayName.lowercased().contains(host) }
            guard !matching.isEmpty else { return }
            store.removeData(ofTypes: WKWebsiteDataStore.allWebsiteDataTypes(), for: matching) {}
        }
    }

    /// Removes all website data (clear all data).
    static func purgeAllWebsiteData() async {
        await WKWebsiteDataStore.default().removeData(ofTypes: WKWebsiteDataStore.allWebsiteDataTypes(), modifiedSince: .distantPast)
    }
}

// MARK: - Navigation lockdown

extension CurioRuntime: WKNavigationDelegate {
    func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction) async -> WKNavigationActionPolicy {
        guard let url = action.request.url else { return .cancel }
        let scheme = url.scheme?.lowercased() ?? ""
        let isMain = action.targetFrame?.isMainFrame ?? false
        if scheme == CurioSchemeHandler.scheme {
            // Main frame may only stay on the curio it was given (or a DEBUG probe host).
            if !isMain { return .allow }
            if let key = loadedKey { return url.host()?.lowercased() == key.id.uuidString.lowercased() ? .allow : .cancel }
            return .allow
        }
        // Subframes may use about:blank / srcdoc / blob: documents; nothing else, anywhere.
        if !isMain, ["about", "blob", "data"].contains(scheme) { return .allow }
        log.notice("blocked navigation to \(url.absoluteString, privacy: .public)")
        return .cancel
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        isLoaded = true
    }

    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
        log.error("web content process terminated; reloading")
        reload()
    }
}

// MARK: - JS dialogs (alert/confirm/prompt) and window.open

extension CurioRuntime: WKUIDelegate {
    func webView(_ webView: WKWebView, createWebViewWith configuration: WKWebViewConfiguration,
                 for navigationAction: WKNavigationAction, windowFeatures: WKWindowFeatures) -> WKWebView? {
        nil // no popups
    }

    func webView(_ webView: WKWebView, runJavaScriptAlertPanelWithMessage message: String,
                 initiatedByFrame frame: WKFrameInfo) async {
        await withCheckedContinuation { (cont: CheckedContinuation<Void, Never>) in
            let alert = UIAlertController(title: nil, message: message, preferredStyle: .alert)
            alert.addAction(UIAlertAction(title: "OK", style: .default) { _ in cont.resume() })
            guard present(alert, from: webView) else { cont.resume(); return }
        }
    }

    func webView(_ webView: WKWebView, runJavaScriptConfirmPanelWithMessage message: String,
                 initiatedByFrame frame: WKFrameInfo) async -> Bool {
        await withCheckedContinuation { (cont: CheckedContinuation<Bool, Never>) in
            let alert = UIAlertController(title: nil, message: message, preferredStyle: .alert)
            alert.addAction(UIAlertAction(title: "Cancel", style: .cancel) { _ in cont.resume(returning: false) })
            alert.addAction(UIAlertAction(title: "OK", style: .default) { _ in cont.resume(returning: true) })
            guard present(alert, from: webView) else { cont.resume(returning: false); return }
        }
    }

    func webView(_ webView: WKWebView, runJavaScriptTextInputPanelWithPrompt prompt: String,
                 defaultText: String?, initiatedByFrame frame: WKFrameInfo) async -> String? {
        await withCheckedContinuation { (cont: CheckedContinuation<String?, Never>) in
            let alert = UIAlertController(title: nil, message: prompt, preferredStyle: .alert)
            alert.addTextField { $0.text = defaultText }
            alert.addAction(UIAlertAction(title: "Cancel", style: .cancel) { _ in cont.resume(returning: nil) })
            alert.addAction(UIAlertAction(title: "OK", style: .default) { [weak alert] _ in
                cont.resume(returning: alert?.textFields?.first?.text)
            })
            guard present(alert, from: webView) else { cont.resume(returning: nil); return }
        }
    }

    private func present(_ alert: UIAlertController, from view: UIView) -> Bool {
        var top = view.window?.rootViewController
        while let next = top?.presentedViewController { top = next }
        guard let top else { return false }
        top.present(alert, animated: true)
        return true
    }
}

/// Breaks the WKUserContentController → handler retain cycle.
private final class WeakScriptHandler: NSObject, WKScriptMessageHandler {
    weak var runtime: CurioRuntime?
    init(_ runtime: CurioRuntime) { self.runtime = runtime }

    func userContentController(_ controller: WKUserContentController, didReceive message: WKScriptMessage) {
        // The shim (and hostkit) live in the main frame only; a subframe has no business here.
        guard message.frameInfo.isMainFrame else { return }
        runtime?.receive(message.body)
    }
}

// MARK: - SwiftUI host

/// Puts a runtime's web view on screen.
struct CurioWebView: UIViewRepresentable {
    let runtime: CurioRuntime

    func makeUIView(context: Context) -> WKWebView { runtime.webView }
    func updateUIView(_ uiView: WKWebView, context: Context) {}
}
