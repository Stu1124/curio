import SwiftUI
import StoreKit
import os

/// Pro, as a poster: a slowly drifting stack of real covers, one headline, three plain lines,
/// a plan pick, and one vermilion button. After a purchase it carries on with whatever the
/// person was doing (`AppModel.purchaseCompleted`).
struct PaywallView: View {
    @Environment(AppModel.self) private var app
    @Environment(\.openURL) private var openURL
    @Environment(\.dynamicTypeSize) private var typeSize
    let reason: PaywallReason

    @State private var plan = PurchaseManager.yearlyID
    @State private var trialEligible = false
    @State private var purchasing = false
    @State private var restoring = false
    @State private var errorText: String?
    private static let log = Logger(subsystem: "com.aristu.curio", category: "paywall")

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                // Smaller at large text sizes so the plans stay above the pinned button.
                CoverFan(curios: fanCurios, cardWidth: typeSize >= .xLarge ? 96 : 132)
                    .frame(height: typeSize >= .xLarge ? 150 : 206)
                    .frame(maxWidth: .infinity)
                    .accessibilityHidden(true)

                if let line = reasonLine {
                    MonoLabel(text: line, color: Theme.signal, size: 11)
                        .padding(.top, Space.l)
                        .accessibilityIdentifier("paywall.reason")
                }
                Text("Make whatever you want.")
                    .display(36, weight: 800, width: 78, relativeTo: .largeTitle)
                    .foregroundStyle(Theme.ink)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.top, reasonLine == nil ? Space.xl : Space.s)
                    .accessibilityAddTraits(.isHeader)
                    .accessibilityIdentifier("paywall.headline")

                VStack(alignment: .leading, spacing: Space.s) {
                    // Keep the number in sync with PRO_DAILY_ACTIONS in services/api/wrangler.toml.
                    PerkLine(text: "Up to 40 makes and changes a day")
                    PerkLine(text: "Share links anyone can open")
                    PerkLine(text: "Fix anything that breaks, any time")
                }
                .padding(.top, Space.m)

                VStack(spacing: Space.s) {
                    PlanRow(title: "Yearly",
                            price: app.purchases.yearly.map { "\($0.displayPrice) a year" } ?? "Yearly",
                            detail: weeklyLine,
                            tag: trialEligible ? "\(trialLength) free" : nil,
                            selected: plan == PurchaseManager.yearlyID) { select(PurchaseManager.yearlyID) }
                        .accessibilityIdentifier("paywall.plan.yearly")
                    PlanRow(title: "Monthly",
                            price: app.purchases.monthly.map { "\($0.displayPrice) a month" } ?? "Monthly",
                            detail: "",
                            tag: nil,
                            selected: plan == PurchaseManager.monthlyID) { select(PurchaseManager.monthlyID) }
                        .accessibilityIdentifier("paywall.plan.monthly")
                }
                .padding(.top, Space.l)

                if app.purchases.products.isEmpty {
                    HStack(spacing: Space.s) {
                        if app.purchases.isLoadingProducts { ProgressView().controlSize(.small) }
                        Text(app.purchases.isLoadingProducts ? "Loading plans…" : "Plans aren't available right now.")
                            .font(.footnote)
                            .foregroundStyle(Theme.ink2)
                    }
                    .padding(.top, Space.s)
                }
            }
            .padding(.horizontal, Space.gutter)
            .padding(.bottom, Space.l)
        }
        .scrollIndicators(.hidden)
        .scrollBounceBehavior(.basedOnSize)
        .safeAreaInset(edge: .top, spacing: 0) { topBar }
        .safeAreaInset(edge: .bottom, spacing: 0) { bottom }
        .background(PaperBackground())
        .interactiveDismissDisabled(purchasing)
        .onDisappear {
            // Swiped away: same as the close button (back to what they were doing). The StoreKit
            // confirmation sheet also triggers onDisappear, so never while buying or restoring.
            if app.blocked != nil && !purchasing && !restoring { app.paywallClosed() }
        }
        .task {
            if app.purchases.products.isEmpty { await app.purchases.loadProducts() }
            await checkTrial()
        }
    }

    // MARK: Bars

    private var topBar: some View {
        HStack {
            MonoLabel(text: "Curio Pro", color: Theme.ink, size: 11)
            Spacer()
            RoundIconButton(systemImage: "xmark", label: "Close", size: 36) { app.paywallClosed() }
                .accessibilityIdentifier("paywall.close")
        }
        .padding(.horizontal, Space.gutter)
        .padding(.top, Space.l)
        .padding(.bottom, Space.s)
    }

    private var bottom: some View {
        VStack(spacing: Space.s) {
            if let errorText {
                Text(errorText).font(.footnote).foregroundStyle(Theme.signal)
                    .accessibilityIdentifier("paywall.error")
            }
            PillButton(title: ctaTitle, large: true, isLoading: purchasing) { Task { await buy() } }
                .disabled(selectedProduct == nil || purchasing)
                .accessibilityIdentifier("paywall.cta")
            Text(finePrint)
                .font(.caption)
                .foregroundStyle(Theme.ink2)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
            HStack(spacing: Space.l) {
                footerLink(restoring ? "Restoring…" : "Restore", id: "paywall.restore") { Task { await restore() } }
                Text("·").foregroundStyle(Theme.ink3)
                footerLink("Terms", id: "paywall.terms") { openURL(SettingsView.termsURL) }
                Text("·").foregroundStyle(Theme.ink3)
                footerLink("Privacy", id: "paywall.privacy") { openURL(SettingsView.privacyURL) }
            }
            .padding(.top, 2)
        }
        .padding(.horizontal, Space.gutter)
        .padding(.top, Space.m)
        .padding(.bottom, Space.xs)
        .background {
            LinearGradient(colors: [Theme.paper.opacity(0), Theme.paper], startPoint: .top, endPoint: .init(x: 0.5, y: 0.18))
                .ignoresSafeArea()
                .allowsHitTesting(false)
        }
    }

    private func footerLink(_ title: String, id: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title).mono(10.5, weight: .medium).foregroundStyle(Theme.ink2)
                .frame(minHeight: 32)
        }
        .buttonStyle(.plain)
        .disabled(restoring || purchasing)
        .accessibilityIdentifier(id)
    }

    // MARK: Copy

    private var reasonLine: String? {
        switch reason {
        case .makeLimit: "Your free make is used"
        case .changeLimit: "Your free changes are used"
        case .shareLink: "Share links come with Pro"
        case .settings: nil
        }
    }

    private var selectedProduct: Product? {
        plan == PurchaseManager.yearlyID ? app.purchases.yearly : app.purchases.monthly
    }

    private var showsTrial: Bool { plan == PurchaseManager.yearlyID && trialEligible }

    private var ctaTitle: String { showsTrial ? (trialLength == "7 days" ? "Start free week" : "Start free trial") : "Subscribe" }

    /// The yearly intro offer's length as App Store Connect defines it ("7 days", "1 month").
    private var trialLength: String {
        guard let period = app.purchases.yearly?.subscription?.introductoryOffer?.period else { return "7 days" }
        let n = period.value
        switch period.unit {
        case .day: return n == 1 ? "1 day" : "\(n) days"
        case .week: return "\(n * 7) days"
        case .month: return n == 1 ? "1 month" : "\(n) months"
        case .year: return n == 1 ? "1 year" : "\(n) years"
        @unknown default: return "\(n) days"
        }
    }

    private var weeklyLine: String {
        guard let y = app.purchases.yearly else { return "" }
        let weekly = (y.price / 52).formatted(y.priceFormatStyle)
        return "\(weekly) a week"
    }

    private var finePrint: String {
        guard let p = selectedProduct else { return "Cancel anytime in Settings." }
        let renews = "Renews automatically until canceled in Settings."
        if showsTrial { return "Free for \(trialLength), then \(p.displayPrice) a year. \(renews)" }
        return plan == PurchaseManager.yearlyID ? "\(p.displayPrice) a year. \(renews)" : "\(p.displayPrice) a month. \(renews)"
    }

    /// Real covers: the person's own first, then starters.
    private var fanCurios: [Curio] {
        Array((app.store.yours + app.store.starters).prefix(5))
    }

    // MARK: Actions

    private func select(_ id: String) {
        guard plan != id else { return }
        Haptics.tap()
        withAnimation(Motion.snappy) { plan = id }
    }

    private func checkTrial() async {
        guard let sub = app.purchases.yearly?.subscription, sub.introductoryOffer != nil else {
            trialEligible = false
            return
        }
        trialEligible = await sub.isEligibleForIntroOffer
    }

    private func buy() async {
        guard let product = selectedProduct else { return }
        errorText = nil
        purchasing = true
        defer { purchasing = false }
        do {
            if try await app.purchases.purchase(product) { await app.purchaseCompleted() }
        } catch {
            Self.log.error("purchase failed: \(error.localizedDescription, privacy: .public)")
            errorText = "The purchase didn't go through. Try again."
        }
    }

    private func restore() async {
        restoring = true
        defer { restoring = false }
        do {
            try await app.purchases.restore()
            if app.purchases.isPro {
                await app.purchaseCompleted()
            } else {
                errorText = "No purchases to restore on this Apple Account."
            }
        } catch {
            errorText = "Couldn't restore purchases."
        }
    }
}

// MARK: - Pieces

private struct PerkLine: View {
    let text: String
    var body: some View {
        HStack(spacing: Space.m) {
            RoundedRectangle(cornerRadius: 1.5, style: .continuous)
                .fill(Theme.signal)
                .frame(width: 7, height: 7)
            Text(text)
                .font(.body)
                .foregroundStyle(Theme.ink)
        }
        .accessibilityElement(children: .combine)
    }
}

private struct PlanRow: View {
    let title: String
    let price: String
    let detail: String
    let tag: String?
    let selected: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(alignment: .center, spacing: Space.m) {
                ZStack {
                    Circle().strokeBorder(selected ? Theme.ink : Theme.ink3, lineWidth: 1.5)
                    if selected { Circle().fill(Theme.ink).padding(5) }
                }
                .frame(width: 22, height: 22)
                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: Space.s) {
                        Text(title)
                            .display(20, weight: 780, width: 84, relativeTo: .headline)
                            .foregroundStyle(Theme.ink)
                            .fixedSize()
                        if let tag {
                            Text(tag)
                                .mono(9.5, weight: .semibold)
                                .foregroundStyle(Theme.onSignal)
                                .padding(.horizontal, 7)
                                .padding(.vertical, 3)
                                .background(Theme.signal, in: Capsule())
                                .fixedSize()
                        }
                    }
                    Text(detail.isEmpty ? price : "\(price) · \(detail)")
                        .font(.footnote)
                        .foregroundStyle(Theme.ink2)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 0)
            }
            .padding(.horizontal, Space.l)
            .padding(.vertical, Space.m + 2)
            .background(selected ? Theme.card : Theme.card.opacity(0.4),
                        in: RoundedRectangle(cornerRadius: Radius.card, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: Radius.card, style: .continuous)
                .strokeBorder(selected ? Theme.ink : Theme.hairline, lineWidth: selected ? 1.5 : 1))
            .contentShape(RoundedRectangle(cornerRadius: Radius.card, style: .continuous))
        }
        .buttonStyle(PressStyle(scale: 0.98))
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}

/// A fanned stack of real covers that drifts slowly; every few seconds the front card moves to
/// the back of the stack.
struct CoverFan: View {
    let curios: [Curio]
    var cardWidth: CGFloat = 132
    @State private var order: [Int] = []
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var specs: [(CoverSpec, String)] {
        let list = curios.map { ($0.cover, $0.title) }
        if !list.isEmpty { return list }
        return [(CoverSpec(palette: ["#f1e6d0", "#1d3557", "#ff4d1c"], pattern: "arcs", seed: 7), "Curio")]
    }

    var body: some View {
        let items = specs
        TimelineView(.animation(minimumInterval: 1 / 30, paused: reduceMotion)) { ctx in
            let t = ctx.date.timeIntervalSinceReferenceDate
            ZStack {
                ForEach(Array(currentOrder(items.count).enumerated()), id: \.element) { depth, index in
                    let (spec, title) = items[index]
                    // Front card centred; the rest alternate right/left behind it, further out.
                    let side: Double = depth == 0 ? 0 : (depth % 2 == 1 ? 1 : -1)
                    let step = Double((depth + 1) / 2)
                    let drift = reduceMotion ? 0 : sin(t * 0.35 + Double(index) * 1.7)
                    let k = cardWidth / 132
                    CoverView(spec: spec, title: title)
                        .frame(width: cardWidth)
                        .scaleEffect(1 - CGFloat(step) * 0.07)
                        .rotationEffect(.degrees(side * step * 8 + drift * 1.4 - (depth == 0 ? 2 : 0)))
                        .offset(x: (side * step * 56 + drift * 3) * k, y: (step * 9 + drift * 2) * k)
                        .zIndex(Double(items.count - depth))
                }
            }
        }
        .task(id: items.count) {
            order = Array(0..<items.count)
            guard !reduceMotion, items.count > 1 else { return }
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(3.4))
                withAnimation(.spring(response: 0.9, dampingFraction: 0.85)) {
                    order.append(order.removeFirst())
                }
            }
        }
    }

    private func currentOrder(_ count: Int) -> [Int] {
        order.count == count ? order : Array(0..<count)
    }
}
