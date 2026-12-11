import SwiftUI
import StoreKit

struct SettingsView: View {
    @Environment(AppModel.self) private var app
    @Environment(\.dismiss) private var dismiss
    @Environment(\.openURL) private var openURL
    @State private var showManage = false
    @State private var restoring = false
    @State private var confirmClear = false

    static let privacyURL = URL(string: "https://curio.invalid/privacy")!
    static let termsURL = URL(string: "https://curio.invalid/terms")!

    var body: some View {
        @Bindable var settings = app.settings
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    HStack(alignment: .center) {
                        Text("Settings")
                            .display(34, weight: 800, width: 80, relativeTo: .largeTitle)
                            .foregroundStyle(Theme.ink)
                            .accessibilityAddTraits(.isHeader)
                        Spacer()
                        Button { dismiss() } label: {
                            Text("Done")
                                .font(.subheadline.weight(.semibold))
                                .foregroundStyle(Theme.ink)
                                .padding(.horizontal, Space.l)
                                .frame(height: 36)
                                .background(Theme.well, in: Capsule())
                        }
                        .buttonStyle(PressStyle())
                        .accessibilityIdentifier("settings.done")
                    }
                    .padding(.top, Space.xl)

                    CardCaption(text: "Plan")
                    planCard

                    CardCaption(text: "This period")
                    usageCard

                    CardCaption(text: "Appearance")
                    PaperSegmented(options: Appearance.allCases, selection: $settings.appearance) { $0.label }
                        .accessibilityIdentifier("settings.appearance")

                    CardCaption(text: "Collection")
                    PaperCard {
                        SettingsRow(title: "Restore starter curios", systemImage: "arrow.counterclockwise") {
                            let n = app.restoreStarters()
                            app.toasts.show(n == 0 ? "All starters are already here." : n == 1 ? "Restored 1 starter." : "Restored \(n) starters.")
                        }
                        .accessibilityIdentifier("settings.restoreStarters")
                    }

                    CardCaption(text: "About")
                    PaperCard {
                        SettingsRow(title: "Privacy", systemImage: "arrow.up.right") { openURL(Self.privacyURL) }
                        Hairline()
                        SettingsRow(title: "Terms", systemImage: "arrow.up.right") { openURL(Self.termsURL) }
                        Hairline()
                        HStack {
                            Text("Version").foregroundStyle(Theme.ink)
                            Spacer()
                            MonoLabel(text: Self.versionString, size: 12)
                        }
                        .frame(minHeight: 44)
                    }

                    #if DEBUG
                    DebugSettingsSection(confirmClear: $confirmClear)
                    #endif
                }
                .padding(.horizontal, Space.gutter)
                .padding(.bottom, Space.xxl)
            }
            .scrollIndicators(.hidden)
            .background(PaperBackground())
            .toolbar(.hidden, for: .navigationBar)
            .manageSubscriptionsSheet(isPresented: $showManage)
            .task { await app.refreshAccount() }
        }
    }

    // MARK: Plan

    private var isPro: Bool {
        if app.purchases.isPro { return true }
        if case .loaded(let a) = app.account { return a.isPro }
        return false
    }

    private var planCard: some View {
        PaperCard {
            HStack(alignment: .firstTextBaseline) {
                Text(isPro ? "Curio Pro" : "Free")
                    .display(34, weight: 800, width: 80, relativeTo: .largeTitle)
                    .foregroundStyle(Theme.ink)
                Spacer()
                if isPro {
                    MonoLabel(text: "Active", color: Theme.signal, size: 11)
                }
            }
            Text(planDetail)
                .font(.subheadline)
                .foregroundStyle(Theme.ink2)
                .padding(.top, Space.xs)
                .fixedSize(horizontal: false, vertical: true)

            VStack(spacing: Space.s) {
                if isPro {
                    PillButton(title: "Manage subscription", style: .secondary, large: true) { showManage = true }
                } else {
                    PillButton(title: "Get Curio Pro", large: true) { app.router.presentPaywall(reason: .settings) }
                        .accessibilityIdentifier("settings.getPro")
                }
                Button {
                    Task {
                        restoring = true
                        defer { restoring = false }
                        do {
                            try await app.purchases.restore()
                            Haptics.restore()
                            app.toasts.show(app.purchases.isPro ? "Pro restored." : "No purchases to restore.")
                        } catch {
                            app.toasts.show("Couldn't restore purchases.", isError: true)
                        }
                    }
                } label: {
                    HStack(spacing: 6) {
                        if restoring { ProgressView().controlSize(.small) }
                        Text("Restore purchases")
                    }
                    .font(.subheadline.weight(.medium))
                    .foregroundStyle(Theme.ink2)
                    .frame(maxWidth: .infinity, minHeight: 40)
                }
                .disabled(restoring)
                .accessibilityIdentifier("settings.restore")
            }
            .padding(.top, Space.l)
        }
    }

    private var planDetail: String {
        if isPro {
            let plan = app.purchases.activeProductID == PurchaseManager.monthlyID ? "Monthly" : "Yearly"
            if let exp = app.purchases.expiresAt {
                return "\(plan) plan. Renews \(exp.formatted(date: .abbreviated, time: .omitted))."
            }
            return "Up to 40 makes and changes a day, and share links."
        }
        if let yearly = app.purchases.yearly {
            let monthly = app.purchases.monthly.map { " or \($0.displayPrice)/month" } ?? ""
            return "Pro is \(yearly.displayPrice)/year\(monthly). Up to 40 makes and changes a day."
        }
        return "Pro gives you up to 40 makes and changes a day."
    }

    // MARK: Usage

    @ViewBuilder
    private var usageCard: some View {
        PaperCard {
            switch app.account {
            case .unknown, .loading:
                HStack(spacing: Space.s) {
                    ProgressView().controlSize(.small)
                    Text("Checking…").font(.subheadline).foregroundStyle(Theme.ink2)
                }
                .frame(minHeight: 60)
            case .unreachable:
                UnreachableView(compact: true) { await app.refreshAccount() }
            case .loaded(let account):
                HStack(alignment: .top, spacing: Space.xl) {
                    if account.isPro {
                        UsageNumber(value: account.dailyLeft, label: "Left today")
                    } else {
                        UsageNumber(value: account.makesLeft, label: "Makes left")
                        UsageNumber(value: account.changesLeft, label: "Changes left")
                    }
                    Spacer(minLength: 0)
                }
                if let reset = account.resetsAt.flatMap({ ISO8601DateFormatter.withFractional.date(from: $0) ?? ISO8601DateFormatter().date(from: $0) }) {
                    MonoLabel(text: "Resets \(reset.formatted(date: .abbreviated, time: .shortened))")
                        .padding(.top, Space.m)
                }
            }
        }
        .accessibilityIdentifier("settings.usage")
    }

    static var versionString: String {
        let v = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "?"
        let b = Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "?"
        return "\(v) (\(b))"
    }
}

private struct UsageNumber: View {
    let value: Int?
    let label: String
    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(value.map(String.init) ?? "∞")
                .display(40, weight: 800, width: 78, relativeTo: .largeTitle)
                .foregroundStyle(Theme.ink)
                .monospacedDigit()
            MonoLabel(text: label)
        }
        .accessibilityElement(children: .combine)
    }
}

#if DEBUG
private struct DebugSettingsSection: View {
    @Environment(AppModel.self) private var app
    @Binding var confirmClear: Bool
    @State private var showCoverLab = false
    @State private var showProbe = false

    var body: some View {
        @Bindable var settings = app.settings
        VStack(alignment: .leading, spacing: 0) {
            CardCaption(text: "Debug")
            PaperCard {
                VStack(alignment: .leading, spacing: Space.xs) {
                    MonoLabel(text: "API base")
                    TextField(APIClient.infoPlistBase.absoluteString, text: $settings.apiBaseOverride)
                        .font(.system(.subheadline, design: .monospaced))
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .keyboardType(.URL)
                        .submitLabel(.done)
                        .onSubmit { app.applyDebugOverrides() }
                        .padding(.vertical, Space.s)
                }
                Hairline()
                VStack(alignment: .leading, spacing: Space.s) {
                    MonoLabel(text: "Tier override")
                    PaperSegmented(options: DebugTier.allCases, selection: Binding(
                        get: { DebugTier(rawValue: settings.debugTier) ?? .none },
                        set: { settings.debugTier = $0.rawValue; app.applyDebugOverrides() }
                    )) { $0.label }
                }
                .padding(.vertical, Space.m)
                Hairline()
                SettingsRow(title: "Reset onboarding", systemImage: "arrow.counterclockwise") {
                    settings.hasOnboarded = false
                    app.toasts.show("Onboarding shows next launch.")
                }
                Hairline()
                SettingsRow(title: "Cover lab", systemImage: "square.grid.3x3") { showCoverLab = true }
                    .accessibilityIdentifier("settings.coverLab")
                Hairline()
                SettingsRow(title: "Runtime probe", systemImage: "checkmark.shield") { showProbe = true }
                Hairline()
                SettingsRow(title: "Clear all data", systemImage: "trash", role: .destructive) { confirmClear = true }
            }
        }
        .sheet(isPresented: $showCoverLab) { CoverLabView() }
        .sheet(isPresented: $showProbe) { RuntimeProbeView(mode: "write") }
        .confirmationDialog("Delete every curio, take and saved score?", isPresented: $confirmClear, titleVisibility: .visible) {
            Button("Clear all data", role: .destructive) { Task { await app.clearAllData() } }
        }
    }
}

private enum DebugTier: String, CaseIterable, Identifiable {
    case none = "", free, pro
    var id: String { rawValue }
    var label: String { self == .none ? "None" : rawValue.capitalized }
}
#endif
