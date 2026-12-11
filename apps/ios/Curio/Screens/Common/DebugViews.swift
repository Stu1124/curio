#if DEBUG
import SwiftUI
import os

/// Every pattern family × a few palettes, rendered natively. Compare with
/// `node shared/cover/contact-sheet.mjs` (same seeds) to check the two renderers agree.
struct CoverLabView: View {
    static let palettes: [[String]] = [
        ["#10232b", "#f4ead5", "#f2a541"],
        ["#f4efe3", "#2f7f8f", "#f2a541"],
        ["#f1e6d0", "#1d3557", "#e63946"],
        ["#ffd23f", "#1f1f1f", "#ee4266"],
        ["#e8eee9", "#0f5132", "#f4a259"],
        ["#2d1e2f", "#f7b32b", "#e4572e"],
    ]
    static let patterns = ["bands", "dots", "arcs", "grid", "waves", "burst", "blocks", "rings", "stripes", "orbits"]
    static let titles = ["Lantern Drift", "Tiny Orbit", "Paper Wolf", "Moss", "Night Market", "Fold", "Gravel Run", "Quiet Hours"]

    var columns = 3

    var body: some View {
        ScrollView {
            CoverLabGrid(columns: columns).padding(14)
        }
        .background(PaperBackground())
        .navigationTitle("Cover lab")
    }
}

/// Non-lazy grid so ImageRenderer can draw it in tests.
struct CoverLabGrid: View {
    var columns = 3
    var paletteOffset = 0

    var body: some View {
        Grid(horizontalSpacing: 10, verticalSpacing: 14) {
            ForEach(Array(CoverLabView.patterns.enumerated()), id: \.offset) { pi, pattern in
                GridRow {
                    ForEach(0..<columns, id: \.self) { col in
                        let i = col + paletteOffset
                        let seed = 1000 + pi * 97 + i * 13
                        VStack(alignment: .leading, spacing: 4) {
                            CoverView(spec: CoverSpec(palette: CoverLabView.palettes[i % CoverLabView.palettes.count], pattern: pattern, seed: CoverSeed(String(seed))),
                                      title: CoverLabView.titles[(pi + i) % CoverLabView.titles.count])
                            MonoLabel(text: "\(pattern) · \(seed)", size: 8.5)
                        }
                    }
                }
            }
        }
    }
}

/// Verify-first checks for the runtime (brief §3), runnable from Settings or `-runtimeProbe write|read`.
///
/// (a) localStorage isolation: origin A writes, origin B must not see it, A must read it back;
///     a second launch in `read` mode must still read A's value (persistence across relaunch).
/// (b) CSP: a page served with the CSP header tries fetch (no-cors) and an https image and listens
///     for `securitypolicyviolation`; a control page without the header runs the same requests.
struct RuntimeProbeView: View {
    let mode: String
    @State private var runtime: CurioRuntime
    @State private var lines: [String] = []
    @State private var summary = "running"
    @State private var done = false

    private static let log = Logger(subsystem: "com.aristu.curio", category: "probe")

    init(mode: String) {
        self.mode = mode
        _runtime = State(initialValue: CurioRuntime(resolve: { host, _ in
            switch host {
            case "probe-a", "probe-b": CurioSchemeHandler.Resource(data: Data(Self.storagePage(host: host).utf8))
            case "probe-csp": CurioSchemeHandler.Resource(data: Data(Self.networkPage(step: "csp").utf8))
            case "probe-control": CurioSchemeHandler.Resource(data: Data(Self.networkPage(step: "control").utf8), applyCSP: false)
            default: nil
            }
        }))
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Runtime probe · \(mode)").mono(12, weight: .semibold)
            Text(summary)
                .font(.system(.footnote, design: .monospaced))
                .accessibilityIdentifier("probe.summary")
            ForEach(Array(lines.enumerated()), id: \.offset) { _, line in
                Text(line).font(.system(size: 10, design: .monospaced)).foregroundStyle(Theme.ink2)
            }
            if done { Text("done").mono(10).accessibilityIdentifier("probe.done") }
            CurioWebView(runtime: runtime).frame(height: 80).opacity(0.3)
            Spacer()
        }
        .padding()
        .background(PaperBackground())
        .task { await run() }
    }

    private func run() async {
        var result: [String: String] = ["mode": mode]
        if mode == "read" {
            let a = await step(host: "probe-a", expect: "a")
            let b = await step(host: "probe-b", expect: "b")
            result["a.persisted"] = a["before"] ?? "null"
            result["b.persisted"] = b["before"] ?? "null"
            result["a.origin"] = a["origin"] ?? "?"
        } else {
            let a = await step(host: "probe-a", path: "/index.html?write=1", expect: "a")
            let b = await step(host: "probe-b", path: "/index.html?write=1", expect: "b")
            let a2 = await step(host: "probe-a", expect: "a")
            let written = a["after"] ?? ""
            result["a.origin"] = a["origin"] ?? "?"
            result["b.origin"] = b["origin"] ?? "?"
            result["a.written"] = written
            result["b.written"] = b["after"] ?? ""
            result["b.sawA"] = String(b["before"] == written)
            result["a.readBack"] = String(a2["before"] == written)
            let csp = await step(host: "probe-csp", expect: "csp")
            let control = await step(host: "probe-control", expect: "control")
            for (prefix, r) in [("csp", csp), ("control", control)] {
                result["\(prefix).fetch"] = r["fetch"] ?? "?"
                result["\(prefix).img"] = r["img"] ?? "?"
                result["\(prefix).violations"] = r["violations"] ?? "0"
            }
        }
        let json = (try? JSONSerialization.data(withJSONObject: result, options: [.sortedKeys])).flatMap { String(data: $0, encoding: .utf8) } ?? "{}"
        Self.log.notice("PROBE \(json, privacy: .public)")
        summary = json
        done = true
    }

    /// Loads a probe host and waits for its `{type:"probe"}` message (8s timeout).
    /// Values are flattened to strings (arrays → their count, null → "null").
    private func step(host: String, path: String = "/index.html", expect: String) async -> [String: String] {
        await withCheckedContinuation { (cont: CheckedContinuation<[String: String], Never>) in
            var finished = false
            let finish: ([String: String]) -> Void = { msg in
                guard !finished else { return }
                finished = true
                runtime.onMessage = nil
                lines.append("\(host): \(msg.filter { $0.key != "type" }.sorted { $0.key < $1.key })")
                cont.resume(returning: msg)
            }
            runtime.onMessage = { raw in
                guard raw["type"] as? String == "probe", raw["step"] as? String == expect else { return }
                var msg: [String: String] = [:]
                for (k, v) in raw {
                    switch v {
                    case let s as String: msg[k] = s
                    case let a as [Any]: msg[k] = String(a.count)
                    case is NSNull: msg[k] = "null"
                    default: msg[k] = "\(v)"
                    }
                }
                finish(msg)
            }
            runtime.load(host: host, path: path)
            Task {
                try? await Task.sleep(for: .seconds(8))
                finish(["timeout": "true"])
            }
        }
    }

    /// Reads `curio-probe` from localStorage; `?write=1` first writes a value unique to the origin.
    private static func storagePage(host: String) -> String {
        let step = host == "probe-a" ? "a" : "b"
        let value = host == "probe-a" ? "'A-' + Date.now()" : "'B-' + Date.now()"
        return """
        <!DOCTYPE html><html><head><meta charset="utf-8"></head><body><script>
        var before = localStorage.getItem('curio-probe');
        if (location.search.indexOf('write=1') >= 0) localStorage.setItem('curio-probe', \(value));
        webkit.messageHandlers.hostkit.postMessage({type:'probe', step:'\(step)', origin: location.origin,
          before: before, after: localStorage.getItem('curio-probe')});
        </script></body></html>
        """
    }

    private static func networkPage(step: String) -> String {
        """
        <!DOCTYPE html><html><head><meta charset="utf-8"></head><body><script>
        var violations = [];
        document.addEventListener('securitypolicyviolation', function (e) { violations.push(e.violatedDirective + ' ' + e.blockedURI); });
        var r = {};
        var f = fetch('https://example.com/?' + Date.now(), {mode: 'no-cors'})
          .then(function (x) { r.fetch = 'ok:' + x.type; })
          .catch(function (e) { r.fetch = 'blocked:' + e.message; });
        var i = new Promise(function (res) {
          var img = new Image();
          img.onload = function () { r.img = 'loaded'; res(); };
          img.onerror = function () { r.img = 'error'; res(); };
          img.src = 'https://www.apple.com/favicon.ico?' + Date.now();
        });
        Promise.all([f, i]).then(function () {
          setTimeout(function () {
            webkit.messageHandlers.hostkit.postMessage({type:'probe', step:'\(step)', fetch: r.fetch, img: r.img, violations: violations, origin: location.origin});
          }, 300);
        });
        </script></body></html>
        """
    }
}
#endif
