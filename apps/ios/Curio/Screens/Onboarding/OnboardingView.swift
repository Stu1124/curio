import SwiftUI

/// First launch: three short pages, each a poster that animates in. Ends on the Shelf, where the
/// starters are already waiting.
struct OnboardingView: View {
    @Environment(AppModel.self) private var app
    @State private var page = 0

    struct Page {
        var headline: String
        var detail: String
    }

    static let pages = [
        Page(headline: "Describe a game. Get a game.",
             detail: "Write a sentence. Curio builds it in about a minute."),
        Page(headline: "Change anything by asking.",
             detail: "Harder, slower, new colors. Every take is kept, so you can always go back."),
        Page(headline: "Everything you make stays in your collection.",
             detail: "Ready to play any time, even offline."),
    ]

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                MonoLabel(text: "\(page + 1) / \(Self.pages.count)", color: Theme.ink2, size: 11)
                    .contentTransition(.numericText())
                Spacer()
                if page < Self.pages.count - 1 {
                    Button("Skip") { finish() }
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(Theme.ink2)
                        .frame(minHeight: 44)
                        .accessibilityIdentifier("onboarding.skip")
                }
            }
            .padding(.horizontal, Space.gutter)
            .frame(height: 44)

            TabView(selection: $page) {
                ForEach(0..<Self.pages.count, id: \.self) { i in
                    OnboardingPage(index: i, page: Self.pages[i], isCurrent: page == i)
                        .tag(i)
                }
            }
            .tabViewStyle(.page(indexDisplayMode: .never))

            HStack(alignment: .center) {
                HStack(spacing: 6) {
                    ForEach(0..<Self.pages.count, id: \.self) { i in
                        Capsule()
                            .fill(i == page ? Theme.ink : Theme.ink3)
                            .frame(width: i == page ? 22 : 7, height: 7)
                    }
                }
                .animation(Motion.spring, value: page)
                .accessibilityHidden(true)
                Spacer()
                PillButton(title: page == Self.pages.count - 1 ? "Start" : "Next") {
                    if page < Self.pages.count - 1 {
                        Haptics.tap()
                        withAnimation(Motion.spring) { page += 1 }
                    } else {
                        finish()
                    }
                }
                .accessibilityIdentifier(page == Self.pages.count - 1 ? "onboarding.start" : "onboarding.next")
            }
            .padding(.horizontal, Space.gutter)
            .padding(.bottom, Space.l)
        }
        .background(PaperBackground())
    }

    private func finish() {
        Haptics.start()
        app.settings.hasOnboarded = true
    }
}

private struct OnboardingPage: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let index: Int
    let page: OnboardingView.Page
    let isCurrent: Bool
    @State private var shown = false

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Group {
                switch index {
                case 0: DescribePoster(shown: shown)
                case 1: ChangePoster(shown: shown)
                default: CollectionPoster(shown: shown)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .accessibilityHidden(true)

            VStack(alignment: .leading, spacing: Space.m) {
                Text(page.headline)
                    .display(38, weight: 800, width: 78, relativeTo: .largeTitle)
                    .foregroundStyle(Theme.ink)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityAddTraits(.isHeader)
                Text(page.detail)
                    .font(.body)
                    .foregroundStyle(Theme.ink2)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding(.horizontal, Space.gutter)
            .padding(.bottom, Space.xl)
            .opacity(shown ? 1 : 0)
            .offset(y: shown ? 0 : 14)
        }
        .onAppear { if isCurrent { show() } }
        .onChange(of: isCurrent) { _, current in
            if current { show() }
        }
    }

    private func show() {
        guard !shown else { return }
        if reduceMotion { shown = true; return }
        withAnimation(.spring(response: 0.7, dampingFraction: 0.78).delay(0.08)) { shown = true }
    }
}

// MARK: - Posters

private let boat = CoverSpec(palette: ["#10232b", "#f4ead5", "#f2a541"], pattern: "waves", seed: 4127)

/// A typed sentence on a paper slip, and the cover printing in beneath it.
private struct DescribePoster: View {
    let shown: Bool
    @State private var typed = 0
    @State private var reveal = 0.0
    private let sentence = "a paper boat that dodges rocks"

    var body: some View {
        VStack(spacing: Space.l) {
            HStack(spacing: 3) {
                Text(String(sentence.prefix(typed)))
                    .font(.body)
                    .foregroundStyle(Theme.ink)
                    .lineLimit(1)
                    .fixedSize()
                Rectangle().fill(Theme.signal).frame(width: 2, height: 20)
                Spacer(minLength: 0)
            }
            .padding(.horizontal, Space.l)
            .frame(width: 290, height: 52)
            .dynamicTypeSize(...DynamicTypeSize.xLarge)
            .background(Theme.card, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 18, style: .continuous).strokeBorder(Theme.hairline, lineWidth: 1))
            .shadow(color: .black.opacity(0.08), radius: 12, y: 6)
            .opacity(shown ? 1 : 0)
            .offset(y: shown ? 0 : -10)

            CoverView(spec: boat, title: "Paper Boat", reveal: reveal)
                .frame(width: 196)
                .padding(14)
                .background(CropMarks().stroke(Theme.ink.opacity(0.4), lineWidth: 1).opacity(reveal >= 1 ? 0 : 1))
                .rotationEffect(.degrees(shown ? -3 : 4))
                .scaleEffect(shown ? 1 : 0.9)
                .opacity(shown ? 1 : 0)
        }
        .task(id: shown) {
            guard shown else { return }
            typed = 0
            reveal = 0
            for i in 1...sentence.count {
                try? await Task.sleep(for: .milliseconds(38))
                typed = i
            }
            for step in 1...24 {
                try? await Task.sleep(for: .milliseconds(55))
                withAnimation(.easeOut(duration: 0.1)) { reveal = Double(step) / 24 }
            }
        }
    }
}

/// Take 1 and take 2 side by side, the ask between them.
private struct ChangePoster: View {
    let shown: Bool
    private let take2 = CoverSpec(palette: ["#f4ead5", "#10232b", "#ff4d1c"], pattern: "waves", seed: 4133)

    var body: some View {
        ZStack {
            VStack(alignment: .leading, spacing: Space.s) {
                CoverView(spec: boat, title: "Paper Boat")
                    .frame(width: 150)
                MonoLabel(text: "Take 1", size: 10)
            }
            .rotationEffect(.degrees(-6))
            .offset(x: shown ? -70 : -20, y: shown ? -6 : 0)
            .opacity(shown ? 0.9 : 0)

            VStack(alignment: .leading, spacing: Space.s) {
                CoverView(spec: take2, title: "Paper Boat")
                    .frame(width: 168)
                MonoLabel(text: "Take 2", color: Theme.ink, size: 10)
            }
            .rotationEffect(.degrees(shown ? 4 : 10))
            .offset(x: shown ? 74 : 140, y: shown ? 16 : 30)
            .opacity(shown ? 1 : 0)

            Text("Make the river faster")
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(Theme.paper)
                .padding(.horizontal, Space.l)
                .frame(height: 40)
                .background(Theme.ink, in: Capsule())
                .shadow(color: .black.opacity(0.18), radius: 12, y: 6)
                .offset(y: shown ? 128 : 150)
                .opacity(shown ? 1 : 0)
        }
    }
}

/// Covers dropping onto a shelf.
private struct CollectionPoster: View {
    @Environment(AppModel.self) private var app
    let shown: Bool

    private var covers: [(CoverSpec, String)] {
        let real = (app.store.yours + app.store.starters).prefix(4).map { ($0.cover, $0.title) }
        if real.count == 4 { return Array(real) }
        return [
            (boat, "Paper Boat"),
            (CoverSpec(palette: ["#ffd23f", "#1f1f1f", "#ee4266"], pattern: "blocks", seed: 22), "Stack"),
            (CoverSpec(palette: ["#e8eee9", "#0f5132", "#f4a259"], pattern: "grid", seed: 31), "Pipes"),
            (CoverSpec(palette: ["#2d1e2f", "#f7b32b", "#e4572e"], pattern: "dots", seed: 44), "Groove"),
        ]
    }

    var body: some View {
        let items = covers
        let positions: [(CGFloat, CGFloat, Double)] = [(-62, -80, -5), (62, -64, 4), (-58, 92, 3), (66, 104, -4)]
        ZStack {
            ForEach(0..<items.count, id: \.self) { i in
                CoverView(spec: items[i].0, title: items[i].1)
                    .frame(width: 122)
                    .rotationEffect(.degrees(shown ? positions[i].2 : positions[i].2 * 3))
                    .offset(x: positions[i].0, y: shown ? positions[i].1 : positions[i].1 - 60)
                    .opacity(shown ? 1 : 0)
                    .animation(.spring(response: 0.7, dampingFraction: 0.72).delay(Double(i) * 0.09), value: shown)
            }
        }
    }
}
