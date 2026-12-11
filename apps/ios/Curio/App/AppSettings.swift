import SwiftUI

enum Appearance: String, CaseIterable, Identifiable {
    case auto, light, dark
    var id: String { rawValue }
    var label: String { rawValue.capitalized }
    var colorScheme: ColorScheme? {
        switch self {
        case .auto: nil
        case .light: .light
        case .dark: .dark
        }
    }
}

/// User preferences backed by UserDefaults.
@Observable
@MainActor
final class AppSettings {
    private let defaults: UserDefaults

    var appearance: Appearance { didSet { defaults.set(appearance.rawValue, forKey: Keys.appearance) } }
    var hasOnboarded: Bool { didSet { defaults.set(hasOnboarded, forKey: Keys.onboarded) } }
    /// DEBUG: overrides Info.plist `CurioAPIBase` when non-empty.
    var apiBaseOverride: String { didSet { defaults.set(apiBaseOverride, forKey: Keys.apiBase) } }
    /// DEBUG: "free" | "pro" | "" (none) → x-curio-debug-tier.
    var debugTier: String { didSet { defaults.set(debugTier, forKey: Keys.debugTier) } }

    enum Keys {
        static let appearance = "curio.appearance"
        static let onboarded = "curio.hasOnboarded"
        static let apiBase = "curio.debug.apiBase"
        static let debugTier = "curio.debug.tier"
    }

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        appearance = Appearance(rawValue: defaults.string(forKey: Keys.appearance) ?? "") ?? .auto
        hasOnboarded = defaults.bool(forKey: Keys.onboarded)
        apiBaseOverride = defaults.string(forKey: Keys.apiBase) ?? ""
        debugTier = defaults.string(forKey: Keys.debugTier) ?? ""
    }

    var effectiveAPIBase: URL {
        #if DEBUG
        if let url = URL(string: apiBaseOverride.trimmingCharacters(in: .whitespaces)), url.scheme != nil { return url }
        #endif
        return APIClient.infoPlistBase
    }
}

/// Launch arguments used by UI tests and DEBUG tooling.
struct LaunchOptions {
    var resetState = false
    var seedFixtures = false
    var skipOnboarding = false
    var appearance: Appearance?
    /// DEBUG runtime verification: "write" | "read".
    var runtimeProbe: String?
    /// DEBUG: open straight into the cover lab.
    var coverLab = false
    /// DEBUG: `-debugTier free|pro` → x-curio-debug-tier (outranks a StoreKit entitlement on the server).
    var debugTier: String?
    /// DEBUG: `-apiBase http://…` overrides the API base URL.
    var apiBase: String?
    /// DEBUG: `-demoAPI` answers every API call in-process with canned, timed streams (no network,
    /// no spend). `-demoBuildSeconds N` (default 8), `-demoFreeMakes N` (default 1).
    var demoAPI = false
    var demoBuildSeconds: Double = 8
    var demoFreeMakes = 1
    /// DEBUG: `-demoFail upstream|paywall` makes the demo API fail makes and changes that way
    /// (upstream: mid-stream after the first step; paywall: refused up front by the server).
    var demoFail: String?

    static let current = LaunchOptions(arguments: ProcessInfo.processInfo.arguments)

    init(arguments: [String]) {
        func value(_ flag: String) -> String? {
            guard let i = arguments.firstIndex(of: flag), i + 1 < arguments.count else { return nil }
            return arguments[i + 1]
        }
        resetState = arguments.contains("-resetState")
        seedFixtures = arguments.contains("-seedFixtures")
        skipOnboarding = arguments.contains("-skipOnboarding")
        coverLab = arguments.contains("-coverLab")
        demoAPI = arguments.contains("-demoAPI")
        appearance = value("-appearance").flatMap(Appearance.init(rawValue:))
        runtimeProbe = value("-runtimeProbe")
        debugTier = value("-debugTier")
        apiBase = value("-apiBase")
        if let s = value("-demoBuildSeconds").flatMap(Double.init) { demoBuildSeconds = s }
        if let n = value("-demoFreeMakes").flatMap(Int.init) { demoFreeMakes = n }
        demoFail = value("-demoFail")
    }
}
