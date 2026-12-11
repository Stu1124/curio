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
    private let log = Logger(subsystem: "com.aristu.curio", category: "app")

    init(launch: LaunchOptions = .current, defaults: UserDefaults = .standard) {
        if launch.resetState {
            Self.resetPersistentState(defaults: defaults)
        }
        settings = AppSettings(defaults: defaults)
        if launch.skipOnboarding { settings.hasOnboarded = true }
        if let a = launch.appearance { settings.appearance = a }

        store = CurioStore(defaults: defaults)
        api = APIClient(baseURL: settings.effectiveAPIBase)
        jobs = JobRunner(api: api, store: store, defaults: defaults)
        purchases = PurchaseManager()
        router = Router()
        toasts = ToastCenter()

        store.onDelete = { CurioRuntime.purgeWebsiteData(for: $0) }
        api.entitlement = { [weak purchases] in purchases?.entitlementJWS }
        #if DEBUG
        api.debugTier = settings.debugTier.isEmpty ? nil : settings.debugTier
        #endif
        jobs.onFinish = { [weak self] state in self?.jobFinished(state) }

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
        api.baseURL = settings.effectiveAPIBase
        #if DEBUG
        api.debugTier = settings.debugTier.isEmpty ? nil : settings.debugTier
        #endif
        Task { await refreshAccount() }
    }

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

    /// PHASE2: share links (`POST /v1/share`, Pro). Stubbed until the Share flow lands.
    func shareLink(_ id: UUID) {
        toasts.show("Share links are coming soon.")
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
            if state.kind == .change, let take = state.take {
                toasts.show(state.summary ?? "Updated", label: "TAKE \(take)")
            }
        case .failed:
            Haptics.play("error")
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
