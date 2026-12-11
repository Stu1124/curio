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

    static let current = LaunchOptions(arguments: ProcessInfo.processInfo.arguments)

    init(arguments: [String]) {
        resetState = arguments.contains("-resetState")
        seedFixtures = arguments.contains("-seedFixtures")
        skipOnboarding = arguments.contains("-skipOnboarding")
        coverLab = arguments.contains("-coverLab")
        if let i = arguments.firstIndex(of: "-appearance"), i + 1 < arguments.count {
            appearance = Appearance(rawValue: arguments[i + 1])
        }
        if let i = arguments.firstIndex(of: "-runtimeProbe"), i + 1 < arguments.count {
            runtimeProbe = arguments[i + 1]
        }
    }
}
