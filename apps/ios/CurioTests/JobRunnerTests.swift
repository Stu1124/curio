import XCTest
@testable import Curio

/// Serves canned SSE responses, delivered in small chunks.
final class MockURLProtocol: URLProtocol, @unchecked Sendable {
    struct Reply: Sendable {
        var status = 200
        var body: String
        var contentType = "text/event-stream"
        var chunkSize = 7
    }

    nonisolated(unsafe) static var handler: (@Sendable (URLRequest, Data?) -> Reply)?
    nonisolated(unsafe) static var requests: [(URLRequest, Data?)] = []
    private static let lock = NSLock()

    static func reset() {
        lock.lock(); defer { lock.unlock() }
        handler = nil
        requests = []
    }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        // URLSession moves the body to httpBodyStream; read it back for assertions.
        var body = request.httpBody
        if body == nil, let stream = request.httpBodyStream {
            stream.open()
            var data = Data()
            var buf = [UInt8](repeating: 0, count: 4096)
            while stream.hasBytesAvailable {
                let n = stream.read(&buf, maxLength: buf.count)
                if n <= 0 { break }
                data.append(buf, count: n)
            }
            stream.close()
            body = data
        }
        Self.lock.lock()
        Self.requests.append((request, body))
        let handler = Self.handler
        Self.lock.unlock()
        guard let reply = handler?(request, body) else {
            client?.urlProtocol(self, didFailWithError: URLError(.cannotConnectToHost))
            return
        }
        let response = HTTPURLResponse(url: request.url!, statusCode: reply.status, httpVersion: "HTTP/1.1",
                                       headerFields: ["Content-Type": reply.contentType])!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        let data = Data(reply.body.utf8)
        var i = 0
        while i < data.count {
            let end = min(i + reply.chunkSize, data.count)
            client?.urlProtocol(self, didLoad: data.subdata(in: i..<end))
            i = end
        }
        client?.urlProtocolDidFinishLoading(self)
    }

    override func stopLoading() {}
}

final class JobRunnerTests: XCTestCase {
    private var root: URL!
    private var suite: String!
    private var defaults: UserDefaults!

    override func setUp() {
        super.setUp()
        MockURLProtocol.reset()
        root = FileManager.default.temporaryDirectory.appending(path: "jobs-\(UUID().uuidString)")
        suite = "curio-jobs-\(UUID().uuidString)"
        defaults = UserDefaults(suiteName: suite)
    }

    override func tearDown() {
        MockURLProtocol.reset()
        try? FileManager.default.removeItem(at: root)
        defaults.removePersistentDomain(forName: suite)
        super.tearDown()
    }

    @MainActor private func makeRunner() -> (JobRunner, CurioStore, APIClient) {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [MockURLProtocol.self]
        let api = APIClient(baseURL: URL(string: "http://api.test")!, deviceID: "device-123", session: URLSession(configuration: config))
        api.entitlement = { "jws-token" }
        let store = CurioStore(root: root, defaults: defaults)
        return (JobRunner(api: api, store: store, defaults: defaults), store, api)
    }

    static let meta = ##"{"title":"Lantern Drift","tagline":"Steer a boat","kind":"game","cover":{"palette":["#10232b","#f4ead5","#f2a541"],"pattern":"waves","seed":4127}}"##

    static func sse(_ events: [(String, String)]) -> String {
        events.map { "event: \($0.0)\ndata: \($0.1)\n\n" }.joined(separator: ": keep-alive\n\n")
    }

    static func makeStream(jobID: String = "job-1", html: String = "<!DOCTYPE html><html><body>v1</body></html>") -> String {
        sse([
            ("job", #"{"id":"\#(jobID)"}"#),
            ("status", #"{"phase":"thinking"}"#),
            ("meta", meta),
            ("status", #"{"phase":"writing"}"#),
            ("step", #"{"text":"Drawing the river"}"#),
            ("progress", #"{"chars":4000}"#),
            ("step", #"{"text":"Writing the scoring"}"#),
            ("progress", #"{"chars":9000}"#),
            ("status", #"{"phase":"finishing"}"#),
            ("done", #"{"html":\#(jsonString(html)),"meta":\#(meta),"usage":{"inputTokens":10,"outputTokens":20}}"#),
        ])
    }

    static func jsonString(_ s: String) -> String {
        String(data: try! JSONEncoder().encode(s), encoding: .utf8)!
    }

    @MainActor private func waitUntilTerminal(_ runner: JobRunner, timeout: TimeInterval = 5) async throws {
        let deadline = Date().addingTimeInterval(timeout)
        while runner.state?.isTerminal != true {
            if Date() > deadline { XCTFail("timed out in \(String(describing: runner.state?.stage))"); return }
            try await Task.sleep(for: .milliseconds(20))
        }
    }

    // MARK: Make

    @MainActor func testMakeLandsCurio() async throws {
        let (runner, store, _) = makeRunner()
        MockURLProtocol.handler = { _, _ in .init(body: Self.makeStream()) }
        var finished: [JobRunner.State] = []
        runner.onFinish = { finished.append($0) }

        runner.startMake(prompt: "  a paper boat game  ")
        XCTAssertEqual(runner.state?.stage, .connecting)
        try await waitUntilTerminal(runner)

        let s = try XCTUnwrap(runner.state)
        XCTAssertEqual(s.stage, .done)
        XCTAssertEqual(s.jobID, "job-1")
        XCTAssertEqual(s.steps, ["Drawing the river", "Writing the scoring"])
        XCTAssertEqual(s.chars, 9000)
        XCTAssertEqual(s.progress, 1)
        XCTAssertEqual(s.meta?.title, "Lantern Drift")
        let id = try XCTUnwrap(s.curioID)
        let curio = try XCTUnwrap(store.curio(id))
        XCTAssertEqual(curio.prompt, "a paper boat game")
        XCTAssertEqual(curio.cover.pattern, "waves")
        XCTAssertEqual(String(data: try store.currentHTML(for: id), encoding: .utf8), "<!DOCTYPE html><html><body>v1</body></html>")
        XCTAssertNil(runner.loadPending(), "pending cleared on done")
        XCTAssertEqual(finished.map(\.stage), [.done])

        // Request shape and headers.
        let (req, body) = try XCTUnwrap(MockURLProtocol.requests.first)
        XCTAssertEqual(req.url?.path(), "/v1/make")
        XCTAssertEqual(req.httpMethod, "POST")
        XCTAssertEqual(req.value(forHTTPHeaderField: "x-curio-device"), "device-123")
        XCTAssertEqual(req.value(forHTTPHeaderField: "x-curio-entitlement"), "jws-token")
        XCTAssertEqual(req.value(forHTTPHeaderField: "Accept"), "text/event-stream")
        let json = try JSONSerialization.jsonObject(with: try XCTUnwrap(body)) as? [String: Any]
        XCTAssertEqual(json?["prompt"] as? String, "a paper boat game")
    }

    @MainActor func testProgressIsEasedAndCappedUntilDone() {
        var s = JobRunner.State(kind: .make, input: "x", stage: .writing, startedAt: .now)
        XCTAssertEqual(s.progress, 0)
        s.chars = 7000
        XCTAssertGreaterThan(s.progress, 0.5)
        XCTAssertLessThan(s.progress, 0.92)
        s.chars = 50_000
        XCTAssertEqual(s.progress, 0.92, accuracy: 0.0001)
        s.stage = .done
        XCTAssertEqual(s.progress, 1)
    }

    @MainActor func testErrorEventFailsWithoutWriting() async throws {
        let (runner, store, _) = makeRunner()
        MockURLProtocol.handler = { _, _ in
            .init(body: Self.sse([("job", #"{"id":"j2"}"#), ("error", #"{"code":"quota","message":"No makes left."}"#)]))
        }
        runner.startMake(prompt: "anything")
        try await waitUntilTerminal(runner)
        XCTAssertEqual(runner.state?.stage, .failed)
        XCTAssertEqual(runner.state?.failure?.code, .quota)
        XCTAssertTrue(store.curios.isEmpty)
        XCTAssertNil(runner.loadPending())
        runner.dismiss()
        XCTAssertNil(runner.state)
    }

    /// The API's pre-job errors: HTTP 4xx whose body is a single SSE `error` event, no `job` event.
    @MainActor func testPreJobSSEErrorWith4xx() async throws {
        let (runner, store, _) = makeRunner()
        MockURLProtocol.handler = { _, _ in
            .init(status: 402, body: Self.sse([("error", #"{"code":"paywall","message":"Make as many as you want with Pro."}"#)]))
        }
        runner.startMake(prompt: "x")
        try await waitUntilTerminal(runner)
        XCTAssertEqual(runner.state?.failure?.code, .paywall)
        XCTAssertEqual(runner.state?.failure?.message, "Make as many as you want with Pro.")
        XCTAssertNil(runner.loadPending())
        XCTAssertTrue(store.curios.isEmpty)
    }

    @MainActor func testJSONErrorBodyBecomesTypedFailure() async throws {
        let (runner, _, _) = makeRunner()
        MockURLProtocol.handler = { _, _ in
            .init(status: 429, body: #"{"error":{"code":"quota","message":"Slow down."}}"#, contentType: "application/json")
        }
        runner.startMake(prompt: "x")
        try await waitUntilTerminal(runner)
        XCTAssertEqual(runner.state?.failure?.code, .quota)
    }

    @MainActor func testUnreachableAfterJobIDKeepsPendingForResume() async throws {
        let (runner, _, _) = makeRunner()
        // Stream ends after the job id without a terminal event (connection dropped).
        MockURLProtocol.handler = { _, _ in .init(body: Self.sse([("job", #"{"id":"j-drop"}"#), ("status", #"{"phase":"writing"}"#)])) }
        runner.startMake(prompt: "x")
        try await waitUntilTerminal(runner)
        XCTAssertEqual(runner.state?.stage, .failed)
        XCTAssertEqual(runner.loadPending()?.jobID, "j-drop", "kept for resume")
    }

    @MainActor func testNoServerAtAll() async throws {
        let (runner, _, _) = makeRunner()
        MockURLProtocol.handler = nil // → cannotConnectToHost
        runner.startMake(prompt: "x")
        try await waitUntilTerminal(runner)
        XCTAssertEqual(runner.state?.failure?.code, .unreachable)
        XCTAssertNil(runner.loadPending(), "no job id → nothing to resume")
    }

    // MARK: Change

    @MainActor func testChangeAddsTakeAndSendsHistory() async throws {
        let (runner, store, _) = makeRunner()
        let meta = try JSONDecoder().decode(CurioMeta.self, from: Data(Self.meta.utf8))
        let c = try store.add(meta: meta, html: "<html>v1</html>", prompt: "p")
        try store.addTake(to: c.id, html: "<html>v2</html>", meta: nil, summary: "Faster", instruction: "make it faster")

        MockURLProtocol.handler = { _, _ in
            .init(body: Self.sse([
                ("job", #"{"id":"c1"}"#),
                ("meta", Self.meta),
                ("step", #"{"text":"Adding sound"}"#),
                ("done", #"{"html":"<html>v3</html>","meta":\#(Self.meta),"summary":"Added sound"}"#),
            ]))
        }
        runner.startChange(curioID: c.id, instruction: "add sound")
        try await waitUntilTerminal(runner)

        XCTAssertEqual(runner.state?.stage, .done)
        XCTAssertEqual(runner.state?.take, 3)
        XCTAssertEqual(runner.state?.summary, "Added sound")
        let updated = try XCTUnwrap(store.curio(c.id))
        XCTAssertEqual(updated.currentTake, 3)
        XCTAssertEqual(updated.takes.last?.summary, "Added sound")
        XCTAssertEqual(updated.takes.last?.instruction, "add sound")
        XCTAssertEqual(String(data: try store.currentHTML(for: c.id), encoding: .utf8), "<html>v3</html>")

        let (req, body) = try XCTUnwrap(MockURLProtocol.requests.first)
        XCTAssertEqual(req.url?.path(), "/v1/change")
        let json = try XCTUnwrap(JSONSerialization.jsonObject(with: try XCTUnwrap(body)) as? [String: Any])
        XCTAssertEqual(json["html"] as? String, "<html>v2</html>")
        XCTAssertEqual(json["instruction"] as? String, "add sound")
        XCTAssertEqual(json["history"] as? [String], ["make it faster"])
        XCTAssertEqual((json["meta"] as? [String: Any])?["title"] as? String, "Lantern Drift")
    }

    // MARK: Resume

    @MainActor func testResumeReplaysAndLandsOnceOnly() async throws {
        let (runner, store, _) = makeRunner()
        // Simulate a job that was in flight when the app died.
        let pending = JobRunner.Pending(jobID: "job-r", kind: .make, input: "boat", curioID: nil, startedAt: .now)
        defaults.set(try JSONEncoder().encode(pending), forKey: "curio.pendingJob")
        MockURLProtocol.handler = { req, _ in
            XCTAssertEqual(req.url?.path(), "/v1/jobs/job-r")
            XCTAssertEqual(req.httpMethod, "GET")
            return .init(body: Self.makeStream(jobID: "job-r"))
        }
        runner.resumeIfNeeded()
        try await waitUntilTerminal(runner)
        XCTAssertEqual(runner.state?.stage, .done)
        XCTAssertEqual(runner.state?.steps.count, 2, "replay starts fresh, no duplicated steps")
        XCTAssertEqual(store.yours.count, 1)
        XCTAssertNil(runner.loadPending())

        // The same job replayed again (e.g. pending restored by a crash before it was cleared).
        defaults.set(try JSONEncoder().encode(pending), forKey: "curio.pendingJob")
        runner.dismiss()
        runner.resumeIfNeeded()
        XCTAssertEqual(runner.state?.stage, .done, "known job id short-circuits")
        XCTAssertEqual(store.yours.count, 1, "never lands twice")
        XCTAssertNil(runner.loadPending())
    }

    @MainActor func testResumeOf404ClearsPending() async throws {
        let (runner, _, _) = makeRunner()
        let pending = JobRunner.Pending(jobID: "gone", kind: .make, input: "x", curioID: nil, startedAt: .now)
        defaults.set(try JSONEncoder().encode(pending), forKey: "curio.pendingJob")
        MockURLProtocol.handler = { _, _ in .init(status: 404, body: #"{"code":"bad_request","message":"Unknown job"}"#, contentType: "application/json") }
        runner.resumeIfNeeded()
        try await waitUntilTerminal(runner)
        XCTAssertEqual(runner.state?.failure?.code, .expired)
        XCTAssertNil(runner.loadPending())
    }

    @MainActor func testPendingWithoutJobIDIsDropped() throws {
        let (runner, _, _) = makeRunner()
        let pending = JobRunner.Pending(jobID: nil, kind: .make, input: "x", curioID: nil, startedAt: .now)
        defaults.set(try JSONEncoder().encode(pending), forKey: "curio.pendingJob")
        runner.resumeIfNeeded()
        XCTAssertNil(runner.state)
        XCTAssertNil(runner.loadPending())
    }

    @MainActor func testCancelForgetsJob() async throws {
        let (runner, store, _) = makeRunner()
        MockURLProtocol.handler = { _, _ in .init(body: Self.makeStream(), chunkSize: 3) }
        runner.startMake(prompt: "x")
        runner.cancel()
        XCTAssertNil(runner.state)
        XCTAssertNil(runner.loadPending())
        try await Task.sleep(for: .milliseconds(300))
        XCTAssertNil(runner.state, "late events are ignored after cancel")
        XCTAssertTrue(store.curios.isEmpty)
    }

    /// Cancel after the job id is known: POST /v1/jobs/:id/cancel goes out right away.
    @MainActor func testCancelTellsServer() async throws {
        let (runner, _, _) = makeRunner()
        MockURLProtocol.handler = { req, _ in
            if req.url?.path.hasSuffix("/cancel") == true {
                return .init(body: #"{"ok":true,"status":"error"}"#, contentType: "application/json")
            }
            // Only the job event, then nothing: the build is "in progress".
            return .init(body: Self.sse([("job", #"{"id":"job-77"}"#), ("status", #"{"phase":"writing"}"#)]), chunkSize: 64)
        }
        runner.startMake(prompt: "x")
        let deadline = Date().addingTimeInterval(3)
        while runner.state?.jobID == nil && Date() < deadline { try await Task.sleep(for: .milliseconds(20)) }
        XCTAssertEqual(runner.state?.jobID, "job-77")
        runner.cancel()
        XCTAssertNil(runner.state)
        try await Task.sleep(for: .milliseconds(300))
        let cancels = MockURLProtocol.requests.filter { $0.0.url?.path == "/v1/jobs/job-77/cancel" }
        XCTAssertEqual(cancels.count, 1, "server cancel sent once")
        XCTAssertEqual(cancels.first?.0.httpMethod, "POST")
        XCTAssertEqual(cancels.first?.0.value(forHTTPHeaderField: "x-curio-device"), "device-123")
    }

    /// Cancel loses the race with `done`: the server says the job already finished (it was charged),
    /// so the result is fetched and kept instead of being thrown away.
    @MainActor func testCancelAfterServerFinishedKeepsTheResult() async throws {
        let (runner, store, _) = makeRunner()
        MockURLProtocol.handler = { req, _ in
            if req.url?.path == "/v1/jobs/job-late-done/cancel" {
                return .init(body: #"{"ok":true,"status":"done"}"#, contentType: "application/json")
            }
            if req.url?.path == "/v1/jobs/job-late-done" { return .init(body: Self.makeStream(jobID: "job-late-done")) }
            // The live stream: job id, then nothing yet (done is still in flight).
            return .init(body: Self.sse([("job", #"{"id":"job-late-done"}"#), ("status", #"{"phase":"writing"}"#)]), chunkSize: 64)
        }
        var recovered: [JobRunner.State] = []
        runner.onRecovered = { recovered.append($0) }
        runner.startMake(prompt: "a boat")
        var deadline = Date().addingTimeInterval(3)
        while runner.state?.jobID == nil && Date() < deadline { try await Task.sleep(for: .milliseconds(20)) }
        runner.cancel()
        XCTAssertNil(runner.state)
        deadline = Date().addingTimeInterval(4)
        while recovered.isEmpty && Date() < deadline { try await Task.sleep(for: .milliseconds(20)) }
        XCTAssertEqual(store.yours.count, 1, "the charged result is kept")
        XCTAssertEqual(store.yours.first?.prompt, "a boat")
        XCTAssertEqual(recovered.first?.take, 1)
        XCTAssertNil(runner.state, "it lands quietly; the UI stays cancelled")

        // A later replay of the same job never lands it twice.
        let pending = JobRunner.Pending(jobID: "job-late-done", kind: .make, input: "a boat", curioID: nil, startedAt: .now)
        defaults.set(try JSONEncoder().encode(pending), forKey: "curio.pendingJob")
        runner.resumeIfNeeded()
        XCTAssertEqual(store.yours.count, 1)
    }

    /// A cancelled change that the server finished anyway becomes the next take, based on the take
    /// it started from (so Undo can go back).
    @MainActor func testCancelledChangeThatFinishedLandsAsTake() async throws {
        let (runner, store, _) = makeRunner()
        let c = try store.add(meta: CurioMeta(title: "T", tagline: "", kind: .game, cover: .placeholder),
                              html: "<!DOCTYPE html><html><body>v1</body></html>", prompt: "p")
        MockURLProtocol.handler = { req, _ in
            if req.url?.path == "/v1/jobs/job-ch/cancel" { return .init(body: #"{"ok":true,"status":"done"}"#, contentType: "application/json") }
            if req.url?.path == "/v1/jobs/job-ch" {
                return .init(body: Self.makeStream(jobID: "job-ch", html: "<!DOCTYPE html><html><body>v2</body></html>"))
            }
            return .init(body: Self.sse([("job", #"{"id":"job-ch"}"#), ("status", #"{"phase":"writing"}"#)]), chunkSize: 64)
        }
        var recovered: [JobRunner.State] = []
        runner.onRecovered = { recovered.append($0) }
        XCTAssertTrue(runner.startChange(curioID: c.id, instruction: "faster"))
        var deadline = Date().addingTimeInterval(3)
        while runner.state?.jobID == nil && Date() < deadline { try await Task.sleep(for: .milliseconds(20)) }
        runner.cancel()
        deadline = Date().addingTimeInterval(4)
        while recovered.isEmpty && Date() < deadline { try await Task.sleep(for: .milliseconds(20)) }
        XCTAssertEqual(recovered.first?.kind, .change)
        XCTAssertEqual(recovered.first?.curioID, c.id)
        XCTAssertEqual(recovered.first?.take, 2)
        XCTAssertEqual(recovered.first?.baseTake, 1)
        XCTAssertEqual(store.curio(c.id)?.currentTake, 2)
        XCTAssertEqual(store.curio(c.id)?.takes.last?.instruction, "faster")
        XCTAssertTrue(runner.cancelling().isEmpty)
    }

    /// A cancel that can't reach the server is kept and retried on foreground; if the job had
    /// finished meanwhile (and was charged), its result is kept.
    @MainActor func testUnsentCancelIsRetriedOnResume() async throws {
        let (runner, store, _) = makeRunner()
        final class Flag: @unchecked Sendable { var on = true }
        let online = Flag()
        MockURLProtocol.handler = { req, _ in
            if req.url?.path == "/v1/jobs/job-off/cancel" {
                // Offline: the cancel never gets an answer (a gateway error here; same path as unreachable).
                return online.on ? .init(body: #"{"ok":true,"status":"done"}"#, contentType: "application/json")
                    : .init(status: 503, body: "", contentType: "text/plain")
            }
            if req.url?.path == "/v1/jobs/job-off" { return .init(body: Self.makeStream(jobID: "job-off")) }
            return .init(body: Self.sse([("job", #"{"id":"job-off"}"#), ("status", #"{"phase":"writing"}"#)]), chunkSize: 64)
        }
        runner.startMake(prompt: "offline boat")
        var deadline = Date().addingTimeInterval(3)
        while runner.state?.jobID == nil && Date() < deadline { try await Task.sleep(for: .milliseconds(20)) }
        online.on = false
        runner.cancel()
        try await Task.sleep(for: .milliseconds(400))
        XCTAssertTrue(store.curios.isEmpty)
        XCTAssertEqual(runner.cancelling().map(\.jobID), ["job-off"], "the unsent cancel is remembered")

        online.on = true
        runner.resumeIfNeeded()
        deadline = Date().addingTimeInterval(4)
        while store.yours.isEmpty && Date() < deadline { try await Task.sleep(for: .milliseconds(20)) }
        XCTAssertEqual(store.yours.first?.prompt, "offline boat")
        try await Task.sleep(for: .milliseconds(100))
        XCTAssertTrue(runner.cancelling().isEmpty)
        runner.resumeIfNeeded()
        try await Task.sleep(for: .milliseconds(200))
        XCTAssertEqual(store.yours.count, 1, "never lands twice")
    }

    /// A cancel the server honoured ("error") never fetches or lands anything.
    @MainActor func testHonouredCancelLandsNothing() async throws {
        let (runner, store, _) = makeRunner()
        MockURLProtocol.handler = { req, _ in
            if req.url?.path.hasSuffix("/cancel") == true {
                return .init(body: #"{"ok":true,"status":"error"}"#, contentType: "application/json")
            }
            if req.url?.path == "/v1/jobs/job-stop" { return .init(body: Self.makeStream(jobID: "job-stop")) }
            return .init(body: Self.sse([("job", #"{"id":"job-stop"}"#), ("status", #"{"phase":"writing"}"#)]), chunkSize: 64)
        }
        runner.startMake(prompt: "x")
        let deadline = Date().addingTimeInterval(3)
        while runner.state?.jobID == nil && Date() < deadline { try await Task.sleep(for: .milliseconds(20)) }
        runner.cancel()
        try await Task.sleep(for: .milliseconds(400))
        XCTAssertTrue(store.curios.isEmpty)
        XCTAssertFalse(MockURLProtocol.requests.contains { $0.0.url?.path == "/v1/jobs/job-stop" })
        XCTAssertTrue(runner.cancelling().isEmpty, "an acknowledged cancel is forgotten")
    }

    /// Cancel before the server has said which job it is: the cancel goes out once `job` arrives.
    @MainActor func testCancelBeforeJobIDStillCancelsOnServer() async throws {
        let (runner, store, _) = makeRunner()
        MockURLProtocol.handler = { req, _ in
            if req.url?.path.hasSuffix("/cancel") == true {
                return .init(body: #"{"ok":true,"status":"error"}"#, contentType: "application/json")
            }
            Thread.sleep(forTimeInterval: 0.3) // the job event arrives after the cancel
            return .init(body: Self.makeStream(jobID: "job-late"), chunkSize: 4096)
        }
        runner.startMake(prompt: "x")
        runner.cancel()
        XCTAssertNil(runner.state)
        let deadline = Date().addingTimeInterval(4)
        while !MockURLProtocol.requests.contains(where: { $0.0.url?.path == "/v1/jobs/job-late/cancel" }) && Date() < deadline {
            try await Task.sleep(for: .milliseconds(50))
        }
        XCTAssertTrue(MockURLProtocol.requests.contains { $0.0.url?.path == "/v1/jobs/job-late/cancel" }, "cancel sent once the id arrived")
        XCTAssertNil(runner.state, "the cancelled stream never surfaces")
        XCTAssertTrue(store.curios.isEmpty, "nothing lands")
    }

    /// A dropped stream with a known job id is resumable, not a failure to retry.
    @MainActor func testDroppedStreamIsResumable() async throws {
        let (runner, _, _) = makeRunner()
        MockURLProtocol.handler = { _, _ in
            .init(body: Self.sse([("job", #"{"id":"job-d"}"#), ("status", #"{"phase":"writing"}"#)]))
        }
        runner.startMake(prompt: "x")
        try await waitUntilTerminal(runner)
        XCTAssertEqual(runner.state?.stage, .failed)
        XCTAssertEqual(runner.state?.resumable, true)
        XCTAssertEqual(runner.loadPending()?.jobID, "job-d")
    }

    /// A drop in the foreground reattaches on its own (GET /v1/jobs/:id replays) and lands.
    @MainActor func testDroppedStreamReconnectsByItselfAndLands() async throws {
        let (runner, store, _) = makeRunner()
        MockURLProtocol.handler = { req, _ in
            if req.url?.path == "/v1/jobs/job-auto" { return .init(body: Self.makeStream(jobID: "job-auto")) }
            return .init(body: Self.sse([("job", #"{"id":"job-auto"}"#), ("status", #"{"phase":"writing"}"#)]))
        }
        runner.startMake(prompt: "x")
        XCTAssertTrue(runner.isRunning)
        let deadline = Date().addingTimeInterval(6)
        while runner.state?.stage != .done && Date() < deadline { try await Task.sleep(for: .milliseconds(50)) }
        XCTAssertEqual(runner.state?.stage, .done, "landed without a manual resume")
        XCTAssertEqual(store.curios.count, 1)
        XCTAssertTrue(MockURLProtocol.requests.contains { $0.0.url?.path == "/v1/jobs/job-auto" }, "reattached via the replay endpoint")
    }

    /// A resumable job counts as running: no second job, and dismiss() doesn't drop it.
    @MainActor func testResumableJobBlocksNewJobsAndSurvivesDismiss() async throws {
        let (runner, _, _) = makeRunner()
        MockURLProtocol.handler = { _, _ in
            .init(body: Self.sse([("job", #"{"id":"job-held"}"#), ("status", #"{"phase":"writing"}"#)]))
        }
        runner.startMake(prompt: "x")
        try await waitUntilTerminal(runner)
        XCTAssertEqual(runner.state?.resumable, true)
        XCTAssertTrue(runner.isRunning)
        XCTAssertFalse(runner.startMake(prompt: "another"), "one job at a time")
        runner.dismiss()
        XCTAssertNotNil(runner.state, "dismiss leaves a resumable job alone")
        XCTAssertEqual(runner.loadPending()?.jobID, "job-held")
        runner.cancel()
        XCTAssertNil(runner.loadPending())
    }

    /// A change records the take it started from (what Undo goes back to).
    @MainActor func testChangeRecordsBaseTake() async throws {
        let (runner, store, _) = makeRunner()
        let c = try store.add(meta: CurioMeta(title: "T", tagline: "", kind: .game, cover: .placeholder),
                              html: "<!DOCTYPE html><html><body>v1</body></html>", prompt: "p")
        MockURLProtocol.handler = { _, _ in .init(body: Self.makeStream(jobID: "job-c", html: "<!DOCTYPE html><html><body>v2</body></html>")) }
        XCTAssertTrue(runner.startChange(curioID: c.id, instruction: "faster"))
        XCTAssertEqual(runner.state?.baseTake, 1)
        XCTAssertFalse(runner.startMake(prompt: "another"), "one job at a time")
        try await waitUntilTerminal(runner)
        XCTAssertEqual(runner.state?.take, 2)
        XCTAssertEqual(runner.state?.baseTake, 1)
    }

    @MainActor func testAccountDecodes() async throws {
        let (_, _, api) = makeRunner()
        MockURLProtocol.handler = { _, _ in .init(body: #"{"tier":"free","makesLeft":1,"changesLeft":5}"#, contentType: "application/json") }
        let account = try await api.account()
        XCTAssertEqual(account, Account(tier: "free", makesLeft: 1, changesLeft: 5))
        XCTAssertFalse(account.isPro)

        MockURLProtocol.handler = { _, _ in .init(body: #"{"tier":"pro","makesLeft":null,"changesLeft":null,"dailyLeft":37}"#, contentType: "application/json") }
        let pro = try await api.account()
        XCTAssertTrue(pro.isPro)
        XCTAssertNil(pro.makesLeft)
        XCTAssertEqual(pro.dailyLeft, 37)
    }
}
