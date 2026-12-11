import SwiftUI
import StoreKit

// PHASE2: Everything in this file is a deliberately minimal stand-in so the foundation can be
// exercised end to end. Phase 2 replaces these views (Workbench, Build, Change sheet, Paywall,
// Onboarding) — keep the entry points (`Router` + `SheetHost`) and the `JobRunner.state` contract.

/// Routes `Router.Sheet` to its view. Used by both presentation layers (Shelf root and Player).
struct SheetHost: View {
    @Environment(AppModel.self) private var app
    let sheet: Router.Sheet

    var body: some View {
        Group {
            switch sheet {
            case .workbench(let prefill):
                WorkbenchView(prefill: prefill)
            case .change(let id, let prefill):
                ChangeSheet(curioID: id, prefill: prefill)
                    .presentationDetents([.medium, .large])
            case .paywall(let reason):
                PaywallView(reason: reason)
            case .settings:
                SettingsView()
            }
        }
        .preferredColorScheme(app.settings.appearance.colorScheme)
        .toastHost(app.toasts)
    }
}

// MARK: - Workbench + Build (PHASE2)

/// PHASE2: Workbench (create) + Build. Minimal: prompt editor, Make it, raw job progress.
struct WorkbenchView: View {
    @Environment(AppModel.self) private var app
    @Environment(\.dismiss) private var dismiss
    @State private var text: String
    @FocusState private var focused: Bool

    init(prefill: String?) { _text = State(initialValue: prefill ?? "") }

    var body: some View {
        let job = app.jobs.state?.kind == .make ? app.jobs.state : nil
        NavigationStack {
            VStack(alignment: .leading, spacing: Space.l) {
                if let job {
                    BuildProgress(state: job)
                } else {
                    TextField("A one-thumb game where…", text: $text, axis: .vertical)
                        .display(26, weight: 600, width: 90, relativeTo: .title2)
                        .foregroundStyle(Theme.ink)
                        .lineLimit(4...8)
                        .focused($focused)
                        .accessibilityIdentifier("workbench.editor")
                }
                Spacer()
                if let job, job.stage == .failed {
                    PillButton(title: "Try again", large: true) {
                        app.jobs.dismiss()
                        app.jobs.startMake(prompt: job.input)
                    }
                } else if job == nil {
                    PillButton(title: "Make it", large: true) { app.jobs.startMake(prompt: text) }
                        .disabled(text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                        .accessibilityIdentifier("workbench.make")
                }
            }
            .padding(Space.gutter)
            .background(PaperBackground())
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button(job.map { $0.isTerminal ? "Close" : "Cancel" } ?? "Close") {
                        if let job, !job.isTerminal { app.jobs.cancel() } else { app.jobs.dismiss() }
                        dismiss()
                    }
                    .tint(Theme.ink)
                }
            }
            .onAppear { focused = job == nil }
            .onChange(of: job?.stage) { _, stage in
                if stage == .done, let id = job?.curioID {
                    app.jobs.dismiss()
                    app.router.play(id)
                }
            }
        }
    }
}

/// PHASE2: the real Build screen "prints" the cover. This shows the same data plainly.
struct BuildProgress: View {
    let state: JobRunner.State

    var body: some View {
        VStack(alignment: .leading, spacing: Space.m) {
            HStack(alignment: .top, spacing: Space.l) {
                CoverView(spec: state.meta?.cover ?? .placeholder, title: state.meta?.title ?? "", reveal: max(0.02, state.progress))
                    .frame(width: 120)
                VStack(alignment: .leading, spacing: Space.xs) {
                    Text(state.meta?.title ?? "Planning it out")
                        .display(24, weight: 800, width: 82)
                        .foregroundStyle(Theme.ink)
                    if let tagline = state.meta?.tagline { Text(tagline).font(.subheadline).foregroundStyle(Theme.ink2) }
                    TimelineView(.periodic(from: .now, by: 1)) { ctx in
                        MonoLabel(text: elapsed(at: ctx.date), color: state.stage == .failed ? Theme.signal : Theme.ink2)
                    }
                }
            }
            ProgressView(value: state.progress).tint(Theme.signal)
            ForEach(Array(state.steps.enumerated()), id: \.offset) { i, step in
                MonoLabel(text: step, color: i == state.steps.count - 1 ? Theme.ink : Theme.ink3, size: 11)
            }
            if let failure = state.failure {
                Text(failure.message).font(.subheadline).foregroundStyle(Theme.signal)
            }
        }
    }

    private func elapsed(at date: Date) -> String {
        let s = Int((state.finishedAt ?? date).timeIntervalSince(state.startedAt))
        return String(format: "%@ · %d:%02d", label, s / 60, s % 60)
    }

    private var label: String {
        switch state.stage {
        case .connecting: "Starting"
        case .thinking: "Planning it out"
        case .writing: "Writing"
        case .finishing: "Finishing"
        case .done: "Done"
        case .failed: "Stopped"
        }
    }
}

// MARK: - Change sheet (PHASE2)

/// PHASE2: Change sheet. Minimal: instruction field, live progress, takes list with restore.
struct ChangeSheet: View {
    @Environment(AppModel.self) private var app
    let curioID: UUID
    @State private var text: String

    init(curioID: UUID, prefill: String?) {
        self.curioID = curioID
        _text = State(initialValue: prefill ?? "")
    }

    var body: some View {
        let curio = app.store.curio(curioID)
        let job = app.jobs.state.flatMap { $0.kind == .change && $0.curioID == curioID ? $0 : nil }
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: Space.l) {
                    if let job, !job.isTerminal {
                        BuildProgress(state: job)
                    } else {
                        HStack {
                            TextField("What should change?", text: $text, axis: .vertical)
                                .lineLimit(1...4)
                                .accessibilityIdentifier("change.field")
                            Button {
                                app.jobs.dismiss()
                                app.jobs.startChange(curioID: curioID, instruction: text)
                                text = ""
                            } label: {
                                Image(systemName: "arrow.turn.down.left")
                                    .font(.system(size: 15, weight: .bold))
                                    .foregroundStyle(Theme.onSignal)
                                    .frame(width: 38, height: 38)
                                    .background(Theme.signal, in: Circle())
                            }
                            .disabled(text.trimmingCharacters(in: .whitespaces).isEmpty)
                        }
                        .padding(Space.m)
                        .background(Theme.card, in: RoundedRectangle(cornerRadius: Radius.row, style: .continuous))
                        if let failure = job?.failure {
                            Text(failure.message).font(.subheadline).foregroundStyle(Theme.signal)
                        }
                    }
                    if let curio {
                        MonoLabel(text: "Takes")
                        ForEach(curio.takes.reversed()) { take in
                            TakeRow(curio: curio, take: take) {
                                try? app.store.setCurrentTake(take.n, for: curioID)
                                Haptics.restore()
                            }
                        }
                    }
                }
                .padding(Space.gutter)
            }
            .background(PaperBackground())
            .navigationTitle(curio?.title ?? "Change")
            .navigationBarTitleDisplayMode(.inline)
        }
    }
}

struct TakeRow: View {
    @Environment(AppModel.self) private var app
    let curio: Curio
    let take: Take
    let restore: () -> Void

    var body: some View {
        Button(action: restore) {
            HStack(spacing: Space.m) {
                Group {
                    if take.hasThumb, let image = app.store.thumbnail(for: curio.id, take: take.n) {
                        Image(uiImage: image).resizable().scaledToFill()
                    } else {
                        Theme.well
                    }
                }
                .frame(width: 40, height: 56)
                .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
                VStack(alignment: .leading, spacing: 2) {
                    Text(take.summary).font(.subheadline).foregroundStyle(Theme.ink).lineLimit(2)
                    MonoLabel(text: "Take \(take.n) · \(take.createdAt.formatted(.relative(presentation: .named)))")
                }
                Spacer()
                if take.n == curio.currentTake {
                    Circle().fill(Theme.signal).frame(width: 8, height: 8).accessibilityLabel("Current")
                }
            }
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("take.\(take.n)")
    }
}

// MARK: - Paywall (PHASE2)

/// PHASE2: Paywall. Minimal: products from StoreKit with purchase buttons.
struct PaywallView: View {
    @Environment(AppModel.self) private var app
    @Environment(\.dismiss) private var dismiss
    let reason: PaywallReason

    var body: some View {
        VStack(alignment: .leading, spacing: Space.l) {
            Text("Make as many as you want.")
                .display(34, weight: 800, width: 80)
                .foregroundStyle(Theme.ink)
            ForEach(app.purchases.products, id: \.id) { product in
                PillButton(title: "\(product.displayName) · \(product.displayPrice)", style: product.id == PurchaseManager.yearlyID ? .primary : .secondary, large: true) {
                    Task {
                        if (try? await app.purchases.purchase(product)) == true { dismiss() }
                    }
                }
            }
            Spacer()
        }
        .padding(Space.gutter)
        .padding(.top, Space.xxl)
        .background(PaperBackground())
        .task { if app.purchases.products.isEmpty { await app.purchases.loadProducts() } }
    }
}

// MARK: - Onboarding (PHASE2)

/// PHASE2: three poster pages. Minimal stand-in: one page and a Start button.
struct OnboardingView: View {
    @Environment(AppModel.self) private var app

    var body: some View {
        VStack(alignment: .leading, spacing: Space.xl) {
            Spacer()
            CoverView(spec: CoverSpec(palette: ["#f1e6d0", "#1d3557", "#ff4d1c"], pattern: "arcs", seed: 7), title: "Describe a game. Get a game.")
                .frame(width: 260)
            Spacer()
            PillButton(title: "Start", large: true) { app.settings.hasOnboarded = true }
                .accessibilityIdentifier("onboarding.start")
        }
        .padding(Space.gutter)
        .frame(maxWidth: .infinity)
        .background(PaperBackground())
    }
}
