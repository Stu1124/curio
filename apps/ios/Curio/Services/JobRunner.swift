import Foundation
import UIKit
import os

/// Runs make/change jobs against the API and lands results in the store.
///
/// Observable state for Phase 2's Build screen and Change sheet: read `state` (nil when idle).
/// Builds survive backgrounding: the in-flight job is persisted, a background task keeps the
/// stream alive as long as iOS allows, and `resumeIfNeeded()` (called on launch and on
/// foreground) reattaches via `GET /v1/jobs/:id`, which replays every event from the start.
@Observable
@MainActor
final class JobRunner {
    enum Kind: String, Codable, Sendable { case make, change }

    enum Stage: Equatable, Sendable {
        /// Request sent, no events yet.
        case connecting
        /// Model is planning (no text yet) — show "Planning it out".
        case thinking
        /// Text is streaming.
        case writing
        case finishing
        /// Landed in the store. `curioID`/`take` on the state say where.
        case done
        case failed
    }

    /// Everything a build/change UI needs to render.
    struct State: Equatable {
        var kind: Kind
        /// The make prompt or the change instruction.
        var input: String
        /// Target curio for a change; the new curio's id once a make is done.
        var curioID: UUID?
        var jobID: String?
        var stage: Stage
        /// Title, tagline, kind and cover as soon as the `meta` event lands.
        var meta: CurioMeta?
        /// Step markers in order ("Drawing the river").
        var steps: [String] = []
        /// Streamed characters so far.
        var chars = 0
        var startedAt: Date
        var finishedAt: Date?
        /// Change summary from the model ("Made the ball faster").
        var summary: String?
        /// The take that was written (1 for a make).
        var take: Int?
        /// For a change: the take that was current when it started (what "Undo" goes back to).
        var baseTake: Int?
        var failure: JobFailure?
        /// Failed only in the sense that the stream dropped; the job is still on the server and
        /// `resumeIfNeeded()` (foreground) picks it back up. Never offer "Try again" for this —
        /// that would start a second generation.
        var resumable = false

        /// 0…1, eased and capped at 0.92 until done.
        var progress: Double {
            if stage == .done { return 1 }
            let x = min(Double(chars) / JobRunner.expectedChars, 1)
            return 0.92 * (1 - pow(1 - x, 2.2)) // ease-out
        }

        var isTerminal: Bool { stage == .done || stage == .failed }
    }

    /// Persisted so a job survives the app being killed.
    struct Pending: Codable, Equatable {
        var jobID: String?
        var kind: Kind
        var input: String
        var curioID: UUID?
        var startedAt: Date
        var baseTake: Int? = nil
    }

    /// Expected output size (brief: 10–14k chars).
    static let expectedChars = 14_000.0

    private(set) var state: State?
    /// True while a job is in flight — including a resumable one (stream dropped, job still on the
    /// server). One job at a time.
    var isRunning: Bool { state.map { !$0.isTerminal || $0.resumable } ?? false }

    /// Called once when a job lands (done) or fails. AppModel uses it for toasts/haptics.
    var onFinish: ((State) -> Void)?

    private let api: APIClient
    private let store: CurioStore
    private let defaults: UserDefaults
    private let log = Logger(subsystem: "com.aristu.curio", category: "jobs")
    private var streamTask: Task<Void, Never>?
    private var token = UUID()
    private var backgroundTask: UIBackgroundTaskIdentifier = .invalid
    /// Streams cancelled before their `job` event: they send the server cancel when it arrives.
    private var cancelWhenIDArrives: [UUID: Pending] = [:]

    /// A cancelled job that the server finished (and charged) anyway landed quietly in the store.
    var onRecovered: ((State) -> Void)?
    /// Job ids with a cancel or recovery request on the wire.
    private var cancelsInFlight: Set<String> = []
    private var reconnectTask: Task<Void, Never>?
    private var reconnectAttempt = 0

    private static let pendingKey = "curio.pendingJob"
    private static let completedKey = "curio.completedJobs"
    private static let cancellingKey = "curio.cancellingJobs"

    init(api: APIClient, store: CurioStore, defaults: UserDefaults = .standard) {
        self.api = api
        self.store = store
        self.defaults = defaults
    }

    // MARK: Public API

    /// Starts a make. Replaces any finished/failed state. Returns false (and does nothing) while
    /// another job runs — one at a time.
    @discardableResult
    func startMake(prompt: String) -> Bool {
        let prompt = prompt.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !prompt.isEmpty, !isRunning else { return false }
        let pending = Pending(jobID: nil, kind: .make, input: prompt, curioID: nil, startedAt: .now)
        begin(pending, request: api.makeRequest(prompt: prompt))
        return true
    }

    /// Starts a change on a curio's current take. Returns false while another job runs.
    @discardableResult
    func startChange(curioID: UUID, instruction: String) -> Bool {
        let instruction = instruction.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !instruction.isEmpty, !isRunning, let curio = store.curio(curioID),
              let data = try? store.currentHTML(for: curioID), let html = String(data: data, encoding: .utf8) else { return false }
        let pending = Pending(jobID: nil, kind: .change, input: instruction, curioID: curioID, startedAt: .now,
                              baseTake: curio.currentTake)
        let req = api.changeRequest(html: html, meta: curio.meta, instruction: instruction, history: store.history(for: curioID))
        begin(pending, request: req)
        return true
    }

    /// Stops the job: the UI forgets it at once, and the server is told to abort it
    /// (`POST /v1/jobs/:id/cancel`, never charged). If the server hasn't sent the job id yet,
    /// the stream is kept open in the background just long enough to learn it.
    func cancel() {
        let jobID = state?.jobID
        let pending = loadPending() ?? state.map {
            Pending(jobID: $0.jobID, kind: $0.kind, input: $0.input, curioID: $0.curioID, startedAt: $0.startedAt, baseTake: $0.baseTake)
        }
        // A resumable job (stream dropped) is still running on the server.
        let running = state.map { !$0.isTerminal || $0.resumable } ?? false
        if running, jobID == nil, streamTask != nil, let pending {
            cancelWhenIDArrives[token] = pending // the old stream sends the cancel once it learns the id
        } else {
            streamTask?.cancel()
        }
        if running, let jobID { sendServerCancel(jobID, pending: pending) }
        reconnectTask?.cancel()
        reconnectTask = nil
        token = UUID()
        streamTask = nil
        savePending(nil)
        endBackgroundTask()
        state = nil
    }

    /// Tells the server to stop a job. Until the server answers, the cancel is kept in defaults
    /// (`cancellingKey`) and retried by `resumeIfNeeded()`: a cancel that never arrives (offline,
    /// app killed) would otherwise leave a job running that gets charged and then thrown away.
    private func sendServerCancel(_ jobID: String, pending: Pending?) {
        var pending = pending ?? Pending(jobID: jobID, kind: .make, input: "", curioID: nil, startedAt: .now)
        pending.jobID = jobID
        rememberCancelling(pending)
        guard cancelsInFlight.insert(jobID).inserted else { return }
        let api = api
        let log = log
        let job = pending
        Task { [weak self] in
            do {
                let status = try await api.cancelJob(id: jobID)
                self?.cancelsInFlight.remove(jobID)
                // The job finished before the cancel reached it (or is landing): it was charged, so
                // keep the result instead of throwing away something that was paid for.
                if let status, status != "error" {
                    self?.recover(job)
                } else {
                    self?.forgetCancelling(jobID)
                }
            } catch let error as APIError where error.isNotFound {
                self?.cancelsInFlight.remove(jobID)
                self?.forgetCancelling(jobID) // gone (expired): nothing left to stop or keep
            } catch {
                self?.cancelsInFlight.remove(jobID)
                log.notice("server cancel failed: \(error.localizedDescription, privacy: .public)")
            }
        }
    }

    /// Fetches a finished job that lost the race with cancel() and lands it without touching
    /// `state` (another job may be on screen by now). A network failure keeps the cancel record,
    /// so the next foreground tries again.
    private func recover(_ pending: Pending) {
        guard let jobID = pending.jobID else { return }
        guard completed()[jobID] == nil else { forgetCancelling(jobID); return }
        guard cancelsInFlight.insert(jobID).inserted else { return }
        let stream = api.stream(api.jobRequest(id: jobID))
        Task { [weak self] in
            defer { self?.cancelsInFlight.remove(jobID) }
            do {
                for try await event in stream {
                    guard let self else { return }
                    if case .error = event { self.forgetCancelling(jobID); return }
                    guard case .done(let done) = event else { continue }
                    self.forgetCancelling(jobID)
                    guard self.completed()[jobID] == nil else { return }
                    var s = State(kind: pending.kind, input: pending.input, curioID: pending.curioID, jobID: jobID,
                                  stage: .done, startedAt: pending.startedAt, baseTake: pending.baseTake)
                    do {
                        (s.curioID, s.take) = try self.write(done, kind: pending.kind, input: pending.input, curioID: pending.curioID)
                    } catch {
                        self.log.error("recovering \(jobID, privacy: .public) failed: \(error.localizedDescription, privacy: .public)")
                        return
                    }
                    self.recordCompleted(jobID: jobID, curioID: s.curioID, take: s.take)
                    s.meta = done.meta
                    s.summary = done.summary
                    s.finishedAt = .now
                    self.onRecovered?(s)
                    return
                }
            } catch let error as APIError where error.isNotFound {
                self?.forgetCancelling(jobID)
            } catch {
                self?.log.notice("recovering \(jobID, privacy: .public) failed: \(error.localizedDescription, privacy: .public)")
            }
        }
    }

    /// Re-sends cancels the server never acknowledged (launch / foreground).
    private func retryCancels() {
        for p in cancelling() {
            guard let id = p.jobID, !cancelsInFlight.contains(id) else { continue }
            sendServerCancel(id, pending: p)
        }
    }

    /// Clears a finished or failed state so the UI can return to idle.
    func dismiss() {
        // A resumable job is still running on the server: only cancel() lets go of it.
        guard let state, state.isTerminal, !state.resumable else { return }
        if state.stage == .failed { savePending(nil) }
        self.state = nil
    }

    /// Reattaches to a persisted job (launch / foreground). Safe to call repeatedly.
    func resumeIfNeeded() {
        retryCancels()
        guard streamTask == nil, let pending = loadPending() else { return }
        guard let jobID = pending.jobID else {
            // The app died before the server assigned an id; nothing to resume.
            savePending(nil)
            return
        }
        if let done = completed()[jobID] {
            // Already landed (e.g. done arrived just before the app was killed).
            savePending(nil)
            let curio = done.curioID.flatMap { store.curio($0) }
            let s = State(kind: pending.kind, input: pending.input, curioID: done.curioID, jobID: jobID,
                          stage: .done, meta: curio?.meta, startedAt: pending.startedAt, finishedAt: .now,
                          summary: curio?.takes.first { $0.n == done.take }?.summary, take: done.take,
                          baseTake: pending.baseTake)
            state = s
            onFinish?(s)
            return
        }
        log.info("resuming job \(jobID, privacy: .public)")
        begin(pending, request: api.jobRequest(id: jobID), isResume: true)
    }

    // MARK: Streaming

    private func begin(_ pending: Pending, request: URLRequest, isResume: Bool = false) {
        token = UUID()
        let myToken = token
        streamTask?.cancel()
        if !isResume { reconnectAttempt = 0 } // a new job starts with a fresh backoff
        savePending(pending)
        // A resume replays from the start: reset everything derived from events.
        state = State(kind: pending.kind, input: pending.input, curioID: pending.curioID, jobID: pending.jobID,
                      stage: .connecting, startedAt: pending.startedAt, baseTake: pending.baseTake)
        beginBackgroundTask()
        let stream = api.stream(request)
        streamTask = Task { [weak self] in
            do {
                for try await event in stream {
                    guard let self else { return }
                    guard self.token == myToken else {
                        // Cancelled before the server said which job this is: the first event is
                        // `job`, so cancel that on the server, then stop reading.
                        if let cancelled = self.cancelWhenIDArrives.removeValue(forKey: myToken), case .job(let id) = event {
                            self.sendServerCancel(id, pending: cancelled)
                        }
                        return
                    }
                    self.apply(event)
                    if self.state?.isTerminal == true { break }
                }
                self?.cancelWhenIDArrives[myToken] = nil
                guard let self, self.token == myToken else { return }
                if self.state?.isTerminal != true {
                    self.fail(JobFailure(code: .upstream, message: "The connection dropped. It will pick up when you're back."), keepPending: true)
                }
            } catch {
                self?.cancelWhenIDArrives[myToken] = nil
                guard let self, self.token == myToken else { return }
                if error is CancellationError { return }
                let apiError = error as? APIError ?? .unreachable(error.localizedDescription)
                if isResume, apiError.isNotFound {
                    self.fail(JobFailure(code: .expired, message: "That build expired. Try again."), keepPending: false)
                } else {
                    let failure = apiError.failure
                    // Network trouble with a known job id: keep it so foreground can resume.
                    let keep = failure.code == .unreachable && self.state?.jobID != nil
                    self.fail(failure, keepPending: keep)
                }
            }
            self?.streamTask = nil
        }
    }

    private func apply(_ event: JobEvent) {
        guard var s = state else { return }
        switch event {
        case .job(let id):
            s.jobID = id
            if var p = loadPending() { p.jobID = id; savePending(p) }
        case .status(let phase):
            switch phase {
            case .thinking: s.stage = .thinking
            case .writing: s.stage = .writing
            case .finishing: s.stage = .finishing
            }
        case .meta(let meta):
            s.meta = meta
        case .step(let text):
            if s.steps.last != text { s.steps.append(text) }
            if s.stage == .connecting || s.stage == .thinking { s.stage = .writing }
        case .progress(let chars):
            s.chars = max(s.chars, chars)
            if s.stage == .connecting || s.stage == .thinking { s.stage = .writing }
        case .done(let done):
            state = s
            land(done)
            return
        case .error(let failure):
            state = s
            fail(failure, keepPending: false)
            return
        }
        state = s
    }

    /// Writes the result into the store exactly once per job id.
    private func land(_ done: JobDone) {
        guard var s = state else { return }
        let jobID = s.jobID ?? UUID().uuidString
        if let prior = completed()[jobID] {
            s.curioID = prior.curioID
            s.take = prior.take
        } else {
            do {
                (s.curioID, s.take) = try write(done, kind: s.kind, input: s.input, curioID: s.curioID)
                recordCompleted(jobID: jobID, curioID: s.curioID, take: s.take)
            } catch {
                state = s
                fail(JobFailure(code: .unknown, message: error.localizedDescription), keepPending: false)
                return
            }
        }
        s.meta = done.meta
        s.summary = done.summary
        s.stage = .done
        s.finishedAt = .now
        state = s
        savePending(nil)
        endBackgroundTask()
        onFinish?(s)
    }

    /// Stores a result: a new curio for a make, a new take for a change. Returns where it went.
    private func write(_ done: JobDone, kind: Kind, input: String, curioID: UUID?) throws -> (UUID?, Int?) {
        switch kind {
        case .make:
            let curio = try store.add(meta: done.meta, html: done.html, prompt: input, summary: done.summary ?? "First take")
            return (curio.id, 1)
        case .change:
            guard let id = curioID else { throw CurioStore.StoreError.notFound }
            let take = try store.addTake(to: id, html: done.html, meta: done.meta,
                                         summary: done.summary ?? input, instruction: input)
            return (id, take.n)
        }
    }

    private func fail(_ failure: JobFailure, keepPending: Bool) {
        guard var s = state else { return }
        s.stage = .failed
        s.failure = failure
        s.resumable = keepPending && s.jobID != nil
        s.finishedAt = .now
        state = s
        if !keepPending { savePending(nil) }
        endBackgroundTask()
        onFinish?(s)
        if s.resumable { scheduleReconnect() }
    }

    // MARK: Reconnect

    /// A dropped stream while the app is in the foreground reattaches by itself, backing off
    /// 1, 2, 4… up to 30s. (In the background it waits for `resumeIfNeeded()` on foreground.)
    private func scheduleReconnect() {
        reconnectTask?.cancel()
        let delay = min(30, pow(2, Double(reconnectAttempt)))
        reconnectAttempt += 1
        reconnectTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(delay))
            guard let self, !Task.isCancelled, self.state?.resumable == true,
                  UIApplication.shared.applicationState != .background else { return }
            self.resumeIfNeeded()
        }
    }

    // MARK: Background time

    private func beginBackgroundTask() {
        endBackgroundTask()
        backgroundTask = UIApplication.shared.beginBackgroundTask(withName: "curio-job") { [weak self] in
            // Out of time: the stream will drop; the pending job resumes on foreground.
            MainActor.assumeIsolated { self?.endBackgroundTask() }
        }
    }

    private func endBackgroundTask() {
        guard backgroundTask != .invalid else { return }
        UIApplication.shared.endBackgroundTask(backgroundTask)
        backgroundTask = .invalid
    }

    // MARK: Persistence

    func loadPending() -> Pending? {
        defaults.data(forKey: Self.pendingKey).flatMap { try? JSONDecoder().decode(Pending.self, from: $0) }
    }

    private func savePending(_ p: Pending?) {
        if let p, let data = try? JSONEncoder().encode(p) { defaults.set(data, forKey: Self.pendingKey) }
        else { defaults.removeObject(forKey: Self.pendingKey) }
    }

    /// Cancels sent but not yet answered by the server (oldest dropped after the server's 24h retention).
    func cancelling() -> [Pending] {
        let all = defaults.data(forKey: Self.cancellingKey).flatMap { try? JSONDecoder().decode([Pending].self, from: $0) } ?? []
        return all.filter { $0.startedAt > Date.now.addingTimeInterval(-24 * 3600) }
    }

    private func rememberCancelling(_ p: Pending) {
        var all = cancelling().filter { $0.jobID != p.jobID }
        all.append(p)
        saveCancelling(Array(all.suffix(10)))
    }

    private func forgetCancelling(_ jobID: String) {
        saveCancelling(cancelling().filter { $0.jobID != jobID })
    }

    private func saveCancelling(_ all: [Pending]) {
        if all.isEmpty { defaults.removeObject(forKey: Self.cancellingKey) }
        else if let data = try? JSONEncoder().encode(all) { defaults.set(data, forKey: Self.cancellingKey) }
    }

    private struct Completed: Codable { var curioID: UUID?; var take: Int?; var at: Date }

    private func completed() -> [String: Completed] {
        defaults.data(forKey: Self.completedKey).flatMap { try? JSONDecoder().decode([String: Completed].self, from: $0) } ?? [:]
    }

    private func recordCompleted(jobID: String, curioID: UUID?, take: Int?) {
        var all = completed()
        all[jobID] = Completed(curioID: curioID, take: take, at: .now)
        if all.count > 40 {
            for (k, _) in all.sorted(by: { $0.value.at < $1.value.at }).prefix(all.count - 40) { all[k] = nil }
        }
        if let data = try? JSONEncoder().encode(all) { defaults.set(data, forKey: Self.completedKey) }
    }
}
