#if DEBUG
import Foundation

/// `-demoAPI`: answers every API call in-process with canned, timed responses shaped exactly like
/// the Worker's (brief §4) — SSE streams for make/change/jobs, JSON for account/share/cancel.
/// No network, no spend. Used by UI tests and screenshots; the real API is covered by live runs.
///
/// Rules it mirrors: a free device has `-demoFreeMakes` makes (default 1); a request with an
/// `x-curio-entitlement` (StoreKit) or `x-curio-debug-tier: pro` is Pro; share is Pro-only;
/// quota is spent only when a job completes; a cancelled job ends with `error {code:"cancelled"}`.
nonisolated final class DemoURLProtocol: URLProtocol, @unchecked Sendable {
    private static let lock = NSLock()
    nonisolated(unsafe) private static var freeMakesLeft = 1
    nonisolated(unsafe) private static var freeChangesLeft = 5
    nonisolated(unsafe) private static var buildSeconds = 8.0
    /// Finished jobs by id → their full event list (for `GET /v1/jobs/:id` replays).
    nonisolated(unsafe) private static var finished: [String: [(String, String)]] = [:]
    nonisolated(unsafe) private static var cancelled: Set<String> = []

    /// "upstream" | "paywall" | nil
    nonisolated(unsafe) private static var failure: String?

    static func configure(buildSeconds: Double, freeMakes: Int, failure: String? = nil) {
        lock.withLock {
            self.buildSeconds = buildSeconds
            self.freeMakesLeft = freeMakes
            self.failure = failure
        }
    }

    /// The make/change script cut short by an upstream error after the first step.
    private static func failedMidway(_ events: [(String, String)]) -> [(String, String)] {
        let cut = (events.firstIndex { $0.0 == "step" } ?? 2) + 2
        return Array(events.prefix(cut)) + [("error", #"{"code":"upstream","message":"Something went wrong while building. Try again."}"#)]
    }

    static func session() -> URLSession {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [DemoURLProtocol.self]
        config.timeoutIntervalForRequest = 60
        return URLSession(configuration: config)
    }

    private var work: Task<Void, Never>?

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        let req = request
        let body = Self.body(of: req)
        let path = req.url?.path ?? ""
        let isPro = req.value(forHTTPHeaderField: "x-curio-entitlement") != nil
            || req.value(forHTTPHeaderField: "x-curio-debug-tier") == "pro"

        switch (req.httpMethod ?? "GET", path) {
        case ("GET", "/v1/account"):
            let json = Self.lock.withLock {
                isPro ? #"{"tier":"pro","makesLeft":null,"changesLeft":null,"dailyLeft":38}"#
                    : #"{"tier":"free","makesLeft":\#(Self.freeMakesLeft),"changesLeft":\#(Self.freeChangesLeft)}"#
            }
            respond(200, json, type: "application/json")

        case ("POST", "/v1/make"):
            let prompt = (try? JSONDecoder().decode([String: String].self, from: body ?? Data()))?["prompt"] ?? ""
            let failure = Self.lock.withLock { Self.failure }
            let allowed = Self.lock.withLock { isPro || Self.freeMakesLeft > 0 }
            guard allowed && failure != "paywall" else {
                return respond(402, Self.sse([("error", #"{"code":"paywall","message":"You've used your free make."}"#)]))
            }
            let events = Self.makeEvents(prompt: prompt)
            stream(failure == "upstream" ? Self.failedMidway(events) : events, seconds: Self.lock.withLock { Self.buildSeconds }) {
                if !isPro { Self.lock.withLock { Self.freeMakesLeft = max(0, Self.freeMakesLeft - 1) } }
            }

        case ("POST", "/v1/change"):
            struct Body: Decodable { var instruction: String; var meta: CurioMeta }
            guard let b = try? JSONDecoder().decode(Body.self, from: body ?? Data()) else {
                return respond(400, Self.sse([("error", #"{"code":"bad_request","message":"Say what should change."}"#)]))
            }
            let failure = Self.lock.withLock { Self.failure }
            let allowed = Self.lock.withLock { isPro || Self.freeChangesLeft > 0 }
            guard allowed && failure != "paywall" else {
                return respond(402, Self.sse([("error", #"{"code":"paywall","message":"You've used your free changes."}"#)]))
            }
            let seconds = max(3, Self.lock.withLock { Self.buildSeconds } * 0.5)
            let events = Self.changeEvents(instruction: b.instruction, meta: b.meta)
            stream(failure == "upstream" ? Self.failedMidway(events) : events, seconds: seconds) {
                if !isPro { Self.lock.withLock { Self.freeChangesLeft = max(0, Self.freeChangesLeft - 1) } }
            }

        case ("POST", let p) where p.hasPrefix("/v1/jobs/") && p.hasSuffix("/cancel"):
            let id = p.dropFirst("/v1/jobs/".count).dropLast("/cancel".count)
            Self.lock.withLock { _ = Self.cancelled.insert(String(id)) }
            respond(200, #"{"ok":true,"status":"error"}"#, type: "application/json")

        case ("GET", let p) where p.hasPrefix("/v1/jobs/"):
            let id = String(p.dropFirst("/v1/jobs/".count))
            if let events = Self.lock.withLock({ Self.finished[id] }) {
                respond(200, Self.sse(events))
            } else {
                respond(404, Self.sse([("error", #"{"code":"bad_request","message":"No such job."}"#)]))
            }

        case ("POST", "/v1/share"):
            if isPro {
                let id = String(UUID().uuidString.replacingOccurrences(of: "-", with: "").prefix(10))
                respond(200, #"{"id":"\#(id)","url":"https://curio.invalid/p/\#(id)"}"#, type: "application/json")
            } else {
                respond(402, #"{"error":{"code":"paywall","message":"Share links are part of Pro."}}"#, type: "application/json")
            }

        default:
            respond(404, #"{"error":{"code":"bad_request","message":"Not found."}}"#, type: "application/json")
        }
    }

    override func stopLoading() {
        work?.cancel()
    }

    // MARK: Responses

    private func respond(_ status: Int, _ body: String, type: String = "text/event-stream") {
        guard let url = request.url,
              let response = HTTPURLResponse(url: url, statusCode: status, httpVersion: "HTTP/1.1",
                                             headerFields: ["Content-Type": type]) else { return }
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data(body.utf8))
        client?.urlProtocolDidFinishLoading(self)
    }

    /// Sends `events` spread over `seconds`: the first event at once, `done` last.
    private func stream(_ events: [(String, String)], seconds: Double, onDone: @escaping @Sendable () -> Void) {
        guard let url = request.url,
              let response = HTTPURLResponse(url: url, statusCode: 200, httpVersion: "HTTP/1.1",
                                             headerFields: ["Content-Type": "text/event-stream"]) else { return }
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        let jobID = events.first.flatMap { Self.jobID(in: $0.1) } ?? ""
        let gap = seconds / Double(max(1, events.count - 1))
        let target = WeakProtocol(self)
        let names = events.map(\.0), payloads = events.map(\.1)
        work = Task.detached {
            await Self.play(names: names, payloads: payloads, gap: gap, jobID: jobID, to: target, onDone: onDone)
        }
    }

    private final class WeakProtocol: @unchecked Sendable {
        weak var value: DemoURLProtocol?
        init(_ value: DemoURLProtocol) { self.value = value }
        func send(_ text: String) {
            guard let p = value else { return }
            p.client?.urlProtocol(p, didLoad: Data(text.utf8))
        }
        func finish() {
            guard let p = value else { return }
            p.client?.urlProtocolDidFinishLoading(p)
        }
    }

    private static func play(names: [String], payloads: [String], gap: Double, jobID: String,
                             to target: WeakProtocol, onDone: @Sendable () -> Void) async {
        var sent: [(String, String)] = []
        for i in names.indices {
            if i > 0 { try? await Task.sleep(for: .seconds(gap)) }
            guard !Task.isCancelled, target.value != nil else { return }
            if lock.withLock({ cancelled.contains(jobID) }) {
                target.send(sse([("error", #"{"code":"cancelled","message":"Stopped."}"#)]))
                target.finish()
                return
            }
            let event = (names[i], payloads[i])
            if event.0 == "done" {
                onDone()
                let all = sent + [event]
                lock.withLock { finished[jobID] = all }
            }
            sent.append(event)
            target.send(sse([event]))
        }
        target.finish()
    }

    // MARK: Scripts

    static func sse(_ events: [(String, String)]) -> String {
        events.map { "event: \($0.0)\ndata: \($0.1)\n\n" }.joined()
    }

    private static func jobID(in json: String) -> String? {
        (try? JSONDecoder().decode([String: String].self, from: Data(json.utf8)))?["id"]
    }

    private static func newJobID() -> String {
        (UUID().uuidString + UUID().uuidString).replacingOccurrences(of: "-", with: "").lowercased()
    }

    private static func json<T: Encodable>(_ value: T) -> String {
        String(data: (try? JSONEncoder().encode(value)) ?? Data("{}".utf8), encoding: .utf8) ?? "{}"
    }

    struct DemoPiece { var meta: CurioMeta; var steps: [String] }

    static let pieces: [DemoPiece] = [
        DemoPiece(meta: CurioMeta(title: "Harbor Light", tagline: "Guide the boats home", kind: .game,
                                  cover: CoverSpec(palette: ["#13293d", "#f4ead5", "#ff6b35"], pattern: "rings", seed: 48_213)),
                  steps: ["Setting the night colors", "Drawing the harbor", "Sweeping the beam", "Sending out the boats",
                          "Writing the scoring", "Adding the foghorn", "Building the start screen"]),
        DemoPiece(meta: CurioMeta(title: "Bee Line", tagline: "Follow the pollen", kind: .game,
                                  cover: CoverSpec(palette: ["#f6e7c1", "#2b2d42", "#e9a400"], pattern: "dots", seed: 7_301)),
                  steps: ["Mixing the meadow colors", "Growing the flowers", "Teaching the bee to fly", "Spinning the webs",
                          "Writing the scoring", "Adding the buzz", "Building the start screen"]),
        DemoPiece(meta: CurioMeta(title: "Sand Garden", tagline: "Rake slow patterns", kind: .toy,
                                  cover: CoverSpec(palette: ["#efe4d0", "#6b4f3a", "#c8553d"], pattern: "waves", seed: 90_114)),
                  steps: ["Laying the sand", "Shaping the rake", "Placing the stones", "Letting the wind in",
                          "Adding the hush", "Saving your garden", "Building the start screen"]),
    ]

    static func piece(for prompt: String) -> DemoPiece {
        let p = prompt.lowercased()
        if p.contains("lighthouse") || p.contains("boat") || p.contains("harbor") { return pieces[0] }
        if p.contains("bee") || p.contains("pollen") || p.contains("flower") { return pieces[1] }
        if p.contains("sand") || p.contains("garden") || p.contains("zen") { return pieces[2] }
        let sum = prompt.unicodeScalars.reduce(0) { $0 + Int($1.value) }
        return pieces[sum % pieces.count]
    }

    static func makeEvents(prompt: String) -> [(String, String)] {
        let piece = piece(for: prompt)
        let meta = json(piece.meta)
        var events: [(String, String)] = [
            ("job", #"{"id":"\#(newJobID())"}"#),
            ("status", #"{"phase":"thinking"}"#),
            ("status", #"{"phase":"writing"}"#),
            ("meta", meta),
        ]
        var chars = 600
        for step in piece.steps {
            events.append(("step", json(["text": step])))
            for _ in 0..<2 {
                chars += 850
                events.append(("progress", #"{"chars":\#(chars)}"#))
            }
        }
        events.append(("status", #"{"phase":"finishing"}"#))
        struct Done: Encodable { var html: String; var meta: CurioMeta; var summary: String; var usage: [String: Int] }
        events.append(("done", json(Done(html: demoHTML(piece.meta, note: "Take 1"), meta: piece.meta, summary: "First take",
                                         usage: ["inputTokens": 3100, "outputTokens": 3600]))))
        return events
    }

    static func changeEvents(instruction: String, meta: CurioMeta) -> [(String, String)] {
        let lower = instruction.lowercased()
        var newMeta = meta
        let summary: String
        if lower.contains("harder") { summary = "Made it harder" }
        else if lower.contains("easier") { summary = "Made it gentler" }
        else if lower.contains("sound") { summary = "Added sounds" }
        else if lower.contains("look") {
            summary = "Gave it a new look"
            newMeta.cover.seed = CoverSeed(String(Int(newMeta.cover.seed.text).map { $0 + 7919 } ?? 7919))
            newMeta.cover.palette = ["#1e2a24", "#e8dcc4", "#e4572e"]
        }
        else if lower.contains("fix") || lower.contains("broken") { summary = "Fixed the error" }
        else { summary = "Made the change" }
        var events: [(String, String)] = [
            ("job", #"{"id":"\#(newJobID())"}"#),
            ("status", #"{"phase":"thinking"}"#),
            ("status", #"{"phase":"writing"}"#),
            ("meta", json(newMeta)),
            ("step", json(["text": "Reading the current version"])),
            ("progress", #"{"chars":1200}"#),
            ("step", json(["text": summary])),
            ("progress", #"{"chars":2600}"#),
            ("step", json(["text": "Checking it still plays"])),
            ("progress", #"{"chars":3400}"#),
            ("status", #"{"phase":"finishing"}"#),
        ]
        struct Done: Encodable { var html: String; var meta: CurioMeta; var summary: String; var mode: String }
        events.append(("done", json(Done(html: demoHTML(newMeta, note: summary), meta: newMeta, summary: summary, mode: "patch"))))
        return events
    }

    /// A small, real, playable toy in the piece's palette: tap to drop rings, score counts up.
    static func demoHTML(_ meta: CurioMeta, note: String) -> String {
        let p = meta.cover.palette + ["#f3efe6", "#17150f", "#ff4d1c"]
        return """
        <!DOCTYPE html><html><head><meta charset="utf-8"><meta name="viewport" content="width=device-width, initial-scale=1, viewport-fit=cover">
        <title>\(meta.title)</title><style>html,body{margin:0;height:100dvh;background:\(p[0]);color:\(p[1]);font-family:-apple-system,system-ui,sans-serif;overflow:hidden}
        canvas{display:block;width:100vw;height:100dvh}#t{position:fixed;left:0;right:0;top:36%;text-align:center}
        #t h1{font-size:44px;margin:0 0 8px;letter-spacing:-1px}#t p{margin:0;opacity:.7;font-size:17px}
        #s{position:fixed;top:calc(env(safe-area-inset-top) + 64px);right:24px;font:700 22px ui-rounded,system-ui}</style></head>
        <body><canvas id="c"></canvas><div id="t"><h1>\(meta.title)</h1><p>\(meta.tagline)</p><p style="margin-top:28px;font-weight:600">Tap to start</p><p style="margin-top:6px;font-size:13px">\(note)</p></div><div id="s"></div>
        <script>
        const c=document.getElementById('c'),x=c.getContext('2d');let W=0,H=0,rings=[],on=false,score=0;
        function fit(){const d=devicePixelRatio||1;W=innerWidth;H=innerHeight;c.width=W*d;c.height=H*d;x.setTransform(d,0,0,d,0,0)}fit();addEventListener('resize',fit);
        addEventListener('pointerdown',e=>{if(!on){on=true;document.getElementById('t').style.display='none'}rings.push({x:e.clientX,y:e.clientY,r:6});score++;document.getElementById('s').textContent=score;window.hostkit?.haptic?.('light')});
        let last=performance.now(),paused=false;window.hostkit?.onPause?.(()=>paused=true);window.hostkit?.onResume?.(()=>{paused=false;last=performance.now()});
        function loop(t){const dt=Math.min(.05,(t-last)/1000);last=t;if(!paused){x.fillStyle='\(p[0])';x.fillRect(0,0,W,H);
        for(const r of rings){r.r+=140*dt;x.strokeStyle='\(p[1])';x.lineWidth=4;x.beginPath();x.arc(r.x,r.y,r.r,0,7);x.stroke()}rings=rings.filter(r=>r.r<420);
        x.fillStyle='\(p[2])';x.beginPath();x.arc(W/2+Math.sin(t/600)*W*.3,H*.72,22,0,7);x.fill()}requestAnimationFrame(loop)}requestAnimationFrame(loop);
        </script></body></html>
        """
    }

    // MARK: Helpers

    private static func body(of request: URLRequest) -> Data? {
        if let b = request.httpBody { return b }
        guard let stream = request.httpBodyStream else { return nil }
        stream.open()
        defer { stream.close() }
        var data = Data()
        var buf = [UInt8](repeating: 0, count: 16_384)
        while stream.hasBytesAvailable {
            let n = stream.read(&buf, maxLength: buf.count)
            if n <= 0 { break }
            data.append(buf, count: n)
        }
        return data
    }
}
#endif
