import SwiftUI
import os

/// The app's object graph. One instance, injected into the environment.
@Observable
@MainActor
final class AppModel {
    enum AccountState: Equatable {
        case unknown
        case loading
        case loaded(Account)
        case unreachable
    }

    let settings: AppSettings
    let store: CurioStore
    let api: APIClient
    let jobs: JobRunner
    let purchases: PurchaseManager
    let router: Router
    let toasts: ToastCenter

    private(set) var account: AccountState = .unknown

    /// What the person was doing when the paywall stopped them; resumed after a purchase.
    enum Blocked: Equatable {
        case make(prompt: String)
        case change(curioID: UUID, instruction: String)
        case share(curioID: UUID)
    }
    private(set) var blocked: Blocked?

    /// A change that just landed in the curio being played: the Player shows a
    /// "TAKE 4 · summary · Undo" slip for it (instead of a toast, which can't take taps over a game).
    struct LandedTake: Equatable {
        let id = UUID()
        var curioID: UUID
        var take: Int
        var summary: String
        var previous: Int?
    }
    var landedTake: LandedTake?

    /// The Build screen is on screen (it handles done/failed itself). When it isn't, a finished
    /// make lands quietly in the collection with a toast.
    var isBuildScreenVisible = false
    /// The Change sheet on screen for this curio, if any.
    var changeSheetCurio: UUID?
    /// "Making a link…" in flight.
    private(set) var sharingCurio: UUID?
    private let log = Logger(subsystem: "com.aristu.curio", category: "app")

    init(launch: LaunchOptions = .current, defaults: UserDefaults = .standard) {
        #if DEBUG
        // Test tooling only: a Release build never wipes the collection because of a launch argument.
        if launch.resetState {
            Self.resetPersistentState(defaults: defaults)
        }
        #endif
        settings = AppSettings(defaults: defaults)
        if launch.skipOnboarding { settings.hasOnboarded = true }
        if let a = launch.appearance { settings.appearance = a }
        store = CurioStore(defaults: defaults)
        #if DEBUG
        if launch.demoAPI {
            DemoURLProtocol.configure(buildSeconds: launch.demoBuildSeconds, freeMakes: launch.demoFreeMakes,
                                      failure: launch.demoFail)
            api = APIClient(baseURL: URL(string: "http://demo.invalid")!, session: DemoURLProtocol.session())
        } else {
            api = APIClient(baseURL: Self.launchAPIBase(launch) ?? settings.effectiveAPIBase)
        }
        #else
        api = APIClient(baseURL: settings.effectiveAPIBase)
        #endif
        jobs = JobRunner(api: api, store: store, defaults: defaults)
        purchases = PurchaseManager()
        router = Router()
        toasts = ToastCenter()

        store.onDelete = { CurioRuntime.purgeWebsiteData(for: $0) }
        api.entitlement = { [weak purchases] in purchases?.entitlementJWS }
        #if DEBUG
        api.debugTier = Self.effectiveDebugTier(launch: launch, settings: settings)
        #endif
        jobs.onFinish = { [weak self] state in self?.jobFinished(state) }
        // Cancelled too late: the server finished (and charged) it, so it was kept. Say so.
        jobs.onRecovered = { [weak self] state in
            guard let self else { return }
            Task { await self.refreshAccount() }
            switch state.kind {
            case .make: self.toasts.show(state.meta?.title ?? "It's ready", label: "NEW")
            case .change:
                guard let id = state.curioID, let take = state.take else { break }
                let summary = state.summary ?? state.input
                if self.router.playing == id {
                    // Same as a normal landing: the Player reloads and offers Undo back to the base take.
                    self.landedTake = LandedTake(curioID: id, take: take, summary: summary, previous: state.baseTake)
                } else {
                    self.toasts.show(summary, label: "TAKE \(take)")
                }
            }
        }

        store.seedStarters(from: Self.startersFolder)
        #if DEBUG
        if launch.seedFixtures { seedDevFixtures() }
        if ProcessInfo.processInfo.arguments.contains("-seedBroken") { seedBrokenCurio() }
        #endif
        DisplayFont.logStatus()
    }

    /// Async start-up work (products, entitlements, account, pending jobs).
    func start() async {
        jobs.resumeIfNeeded()
        await purchases.start()
        await refreshAccount()
    }

    func didBecomeActive() {
        jobs.resumeIfNeeded()
        Task { await purchases.refreshEntitlements() }
    }

    func refreshAccount() async {
        if case .loaded = account {} else { account = .loading }
        do {
            account = .loaded(try await api.account())
        } catch {
            log.notice("account unavailable: \(error.localizedDescription, privacy: .public)")
            account = .unreachable
        }
    }

    /// Re-reads DEBUG overrides into the client.
    func applyDebugOverrides() {
        let launch = LaunchOptions.current
        #if DEBUG
        if !launch.demoAPI { api.baseURL = Self.launchAPIBase(launch) ?? settings.effectiveAPIBase }
        api.debugTier = Self.effectiveDebugTier(launch: launch, settings: settings)
        #else
        api.baseURL = settings.effectiveAPIBase
        #endif
        Task { await refreshAccount() }
    }

    #if DEBUG
    /// `-apiBase` / `-debugTier` apply to this launch only (never written to UserDefaults, so a
    /// test run can't leave the app pointed at a mock server).
    static func launchAPIBase(_ launch: LaunchOptions) -> URL? {
        launch.apiBase.flatMap(URL.init(string:)).flatMap { $0.scheme == nil ? nil : $0 }
    }

    static func effectiveDebugTier(launch: LaunchOptions, settings: AppSettings) -> String? {
        if let tier = launch.debugTier { return tier == "none" ? nil : tier }
        return settings.debugTier.isEmpty ? nil : settings.debugTier
    }
    #endif

    // MARK: Curio actions (Shelf context menu, Player)

    func duplicate(_ id: UUID) {
        do {
            let copy = try store.duplicate(id)
            Haptics.tap()
            toasts.show("Made a copy", label: copy.title.uppercased())
        } catch {
            toasts.show(error.localizedDescription, isError: true)
        }
    }

    func rename(_ id: UUID, to title: String) {
        try? store.rename(id, to: title)
    }

    func delete(_ id: UUID) {
        if router.playing == id { router.closePlayer() }
        store.delete(id)
        Haptics.play("rigid")
    }

    func exportHTML(_ id: UUID) {
        do { router.exportURL = try store.exportHTML(id) } catch { toasts.show(error.localizedDescription, isError: true) }
    }

    /// Share link (`POST /v1/share`, Pro): uploads the current take, then the system share sheet.
    /// Free → the paywall, and the share continues after a purchase.
    func shareLink(_ id: UUID) {
        guard sharingCurio == nil, let curio = store.curio(id),
              let data = try? store.currentHTML(for: id), let html = String(data: data, encoding: .utf8) else { return }
        if isKnownFree {
            showPaywall(.shareLink, blocked: .share(curioID: id))
            return
        }
        sharingCurio = id
        toasts.show("Making a link…", isBusy: true, duration: .seconds(30))
        Task {
            defer { sharingCurio = nil }
            do {
                let result = try await api.share(html: html, meta: curio.meta)
                toasts.dismiss()
                Haptics.tap()
                router.exportURL = result.url
            } catch let error as APIError {
                toasts.dismiss()
                if error.failure.code == .paywall {
                    showPaywall(.shareLink, blocked: .share(curioID: id))
                } else {
                    toasts.show(error.failure.code == .unreachable ? "Can't reach Curio right now." : error.failure.message, isError: true)
                }
            } catch {
                toasts.show("Couldn't make a link.", isError: true)
            }
        }
    }

    // MARK: Plan + paywall

    var isPro: Bool {
        if purchases.isPro { return true }
        if case .loaded(let a) = account { return a.isPro }
        return false
    }

    /// The account says free (not merely unknown).
    var isKnownFree: Bool {
        guard !purchases.isPro, case .loaded(let a) = account else { return false }
        return !a.isPro
    }

    /// Free makes left, or nil when unlimited/unknown.
    var freeMakesLeft: Int? {
        guard isKnownFree, case .loaded(let a) = account else { return nil }
        return a.makesLeft
    }

    /// Starts a make, or shows the paywall when the account has no makes left.
    /// Returns true when a build started.
    @discardableResult
    func make(_ prompt: String) -> Bool {
        let prompt = prompt.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !prompt.isEmpty else { return false }
        if let left = freeMakesLeft, left <= 0 {
            showPaywall(.makeLimit, blocked: .make(prompt: prompt))
            return false
        }
        jobs.dismiss()
        guard jobs.startMake(prompt: prompt) else { return false }
        Haptics.make()
        return true
    }

    /// Starts a change, or shows the paywall when the account has no changes left.
    @discardableResult
    func change(_ id: UUID, instruction: String) -> Bool {
        let instruction = instruction.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !instruction.isEmpty else { return false }
        if isKnownFree, case .loaded(let a) = account, let left = a.changesLeft, left <= 0 {
            showPaywall(.changeLimit, blocked: .change(curioID: id, instruction: instruction))
            return false
        }
        jobs.dismiss()
        guard jobs.startChange(curioID: id, instruction: instruction) else { return false }
        Haptics.make()
        return true
    }

    /// A job was refused for plan reasons (paywall, or quota on a free plan): forget the failed
    /// job and show the paywall with what they were doing kept.
    func handlePlanFailure(_ state: JobRunner.State) {
        guard let code = state.failure?.code, code == .paywall || (code == .quota && !isPro) else { return }
        jobs.dismiss()
        switch state.kind {
        case .make: showPaywall(.makeLimit, blocked: .make(prompt: state.input))
        case .change:
            if let id = state.curioID { showPaywall(.changeLimit, blocked: .change(curioID: id, instruction: state.input)) }
        }
        Task { await refreshAccount() }
    }

    func showPaywall(_ reason: PaywallReason, blocked: Blocked?) {
        self.blocked = blocked
        router.presentPaywall(reason: reason)
    }

    /// After a purchase: refresh, close the paywall, and carry on with what was blocked.
    func purchaseCompleted() async {
        Haptics.done()
        await refreshAccount()
        let next = blocked
        blocked = nil
        router.dismissSheet()
        guard let next else { return }
        try? await Task.sleep(for: .milliseconds(550)) // let the paywall finish dismissing
        switch next {
        case .make(let prompt):
            if make(prompt) { router.presentWorkbench() }
        case .change(let id, let instruction):
            router.presentChange(for: id, prefill: instruction, autoSend: true)
        case .share(let id):
            shareLink(id)
        }
    }

    /// Closed without buying: go back to what they were doing, with their words kept.
    func paywallClosed() {
        let previous = blocked
        blocked = nil
        router.dismissSheet()
        guard let previous else { return }
        Task {
            try? await Task.sleep(for: .milliseconds(550))
            switch previous {
            case .make(let prompt): router.presentWorkbench(prefill: prompt)
            case .change(let id, let instruction): router.presentChange(for: id, prefill: instruction)
            case .share: break
            }
        }
    }

    // MARK: Takes

    /// Switches the current take (restore / undo). Creates no new version.
    func restoreTake(_ n: Int, of id: UUID) {
        guard let curio = store.curio(id), curio.currentTake != n else { return }
        do {
            try store.setCurrentTake(n, for: id)
            Haptics.restore()
        } catch {
            toasts.show(error.localizedDescription, isError: true)
        }
    }

    func restoreStarters() -> Int {
        let n = store.restoreStarters(from: Self.startersFolder)
        if n > 0 { Haptics.restore() }
        return n
    }

    /// DEBUG "clear all data".
    func clearAllData() async {
        jobs.cancel()
        router.closePlayer()
        store.deleteAll()
        await CurioRuntime.purgeAllWebsiteData()
        store.seedStarters(from: Self.startersFolder)
    }

    private func jobFinished(_ state: JobRunner.State) {
        switch state.stage {
        case .done:
            Haptics.done()
            Task { await refreshAccount() }
            switch state.kind {
            case .make:
                // The Build screen moves into the Player itself. Off screen, it lands quietly.
                if !isBuildScreenVisible {
                    jobs.dismiss()
                    toasts.show(state.meta?.title ?? "It's ready", label: "NEW")
                }
            case .change:
                guard let id = state.curioID, let take = state.take else { break }
                let summary = state.summary ?? state.input
                if router.playing == id {
                    // Shown by the Player as a slip with Undo once the Change sheet closes.
                    landedTake = LandedTake(curioID: id, take: take, summary: summary, previous: state.baseTake)
                } else {
                    toasts.show(summary, label: "TAKE \(take)")
                }
                if changeSheetCurio != id { jobs.dismiss() }
            }
        case .failed:
            if state.resumable { break } // picks up again on foreground; not a failure to report
            if state.failure?.code == .paywall || state.failure?.code == .quota {
                if !(isBuildScreenVisible || changeSheetCurio != nil) { handlePlanFailure(state) }
                break
            }
            Haptics.play("error")
            if state.kind == .make && !isBuildScreenVisible {
                toasts.show("A build didn't finish. Tap the cover to try again.", isError: true)
            }
        default: break
        }
    }

    // MARK: Bundled content

    /// `Starters/` in the bundle (copied from toybox/starters). DEBUG falls back to dev fixtures.
    static var startersFolder: URL? {
        if let url = Bundle.main.url(forResource: "Starters", withExtension: nil),
           !CurioStore.starterFolders(in: url).isEmpty {
            return url
        }
        #if DEBUG
        return Bundle.main.url(forResource: "DevFixtures", withExtension: nil)
        #else
        return nil
        #endif
    }

    static func resetPersistentState(defaults: UserDefaults) {
        try? FileManager.default.removeItem(at: CurioStore.defaultRoot)
        if let domain = Bundle.main.bundleIdentifier { defaults.removePersistentDomain(forName: domain) }
        Task { await CurioRuntime.purgeAllWebsiteData() }
    }

    #if DEBUG
    /// `-seedBroken`: take 1 works, take 2 (current) throws shortly after loading.
    /// Exercises "Something broke · Fix it", take restore, reload and thumbnails.
    private func seedBrokenCurio() {
        let id = CurioStore.starterID("fixture:broken")
        guard store.curio(id) == nil else { return }
        func page(_ text: String, script: String = "") -> String {
            """
            <!DOCTYPE html><html><head><meta charset="utf-8"></head>
            <body style="margin:0;height:100vh;background:#1d3557;color:#f1e6d0;font:600 22px -apple-system;display:grid;place-items:center">
            <div>\(text)</div><script>\(script)</script></body></html>
            """
        }
        let meta = CurioMeta(title: "Broken Lamp", tagline: "Throws on purpose", kind: .toy,
                             cover: CoverSpec(palette: ["#1d3557", "#f1e6d0", "#ff4d1c"], pattern: "rings", seed: 9))
        _ = try? store.add(meta: meta, html: page("Take one works"), prompt: "test", summary: "Works",
                           id: id, createdAt: .now.addingTimeInterval(60))
        _ = try? store.addTake(to: id, html: page("Broken on purpose", script: "setTimeout(function () { missingScoreBoard.update(1); }, 300);"),
                               meta: nil, summary: "Broke the lamp", instruction: "Break it")
    }

    /// `-seedFixtures`: the dev fixtures as user-made curios, one with a few takes.
    private func seedDevFixtures() {
        guard let folder = Bundle.main.url(forResource: "DevFixtures", withExtension: nil) else { return }
        for (i, (slug, dir)) in CurioStore.starterFolders(in: folder).enumerated() {
            let id = CurioStore.starterID("fixture:\(slug)")
            guard store.curio(id) == nil, let bundled = try? CurioStore.readBundledCurio(dir) else { continue }
            let (meta, html) = (bundled.meta, bundled.html)
            let created = Date.now.addingTimeInterval(TimeInterval(-3600 * (i + 1)))
            _ = try? store.add(meta: meta, html: html, prompt: bundled.prompt, id: id, createdAt: created)
            if i == 0 {
                _ = try? store.addTake(to: id, html: html, meta: meta, summary: "Made the river wind more", instruction: "Make the river wind more")
                _ = try? store.addTake(to: id, html: html, meta: meta, summary: "Added a lantern streak bonus", instruction: "Reward catching lanterns in a row")
            }
        }
    }
    #endif
}
