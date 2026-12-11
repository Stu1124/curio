import SwiftUI

/// Build: the new cover prints in as the model writes, the title lands with `meta`, and a mono
/// log of real step markers runs underneath. On done the cover settles and the sheet hands over
/// to the Player (zooming from the new cover on the shelf).
struct BuildView: View {
    @Environment(AppModel.self) private var app
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let state: JobRunner.State
    /// "Edit the idea" after a failure: back to the editor with the prompt.
    let editPrompt: (String) -> Void

    @State private var settled = false

    private var failed: Bool { state.stage == .failed && !state.resumable }

    var body: some View {
        GeometryReader { geo in
            let coverWidth = min(geo.size.width * 0.66, geo.size.height * 0.42, 320)
            VStack(spacing: 0) {
                header
                    .padding(.horizontal, Space.gutter)
                    .padding(.top, Space.l)

                Spacer(minLength: Space.l)

                PrintingCover(state: state, settled: settled)
                    .frame(width: coverWidth)
                    .saturation(failed ? 0 : 1)
                    .opacity(failed ? 0.55 : 1)
                    .accessibilityIdentifier("build.cover")

                VStack(alignment: .leading, spacing: Space.s) {
                    titleBlock
                    if failed {
                        failureBlock
                    } else {
                        StepLog(state: state, lines: 4)
                            .padding(.top, Space.m)
                    }
                }
                // Text hangs from the cover's left edge, like a caption under a print.
                .frame(width: min(max(coverWidth, 260), geo.size.width - Space.gutter * 2), alignment: .leading)
                .padding(.top, Space.l)

                Spacer(minLength: Space.l)

                footer
                    .padding(.horizontal, Space.gutter)
                    .padding(.bottom, Space.s)
            }
            .frame(maxWidth: .infinity)
        }
        .onAppear {
            app.isBuildScreenVisible = true
            if state.stage == .done { finish() }
            if state.stage == .failed { app.handlePlanFailure(state) }
        }
        .onDisappear { app.isBuildScreenVisible = false }
        .onChange(of: state.stage) { _, stage in
            if stage == .done { finish() }
            if stage == .failed { app.handlePlanFailure(state) }
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("build")
    }

    // MARK: Parts

    private var header: some View {
        HStack {
            if state.stage == .done {
                Color.clear.frame(height: 36)
            } else {
                Button(failed ? "Close" : "Cancel") {
                    if failed {
                        app.jobs.dismiss()
                        app.router.dismissSheet()
                    } else {
                        app.jobs.cancel() // back to the editor, prompt kept
                    }
                }
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(Theme.ink)
                .padding(.horizontal, Space.l)
                .frame(height: 36)
                .background(Theme.well, in: Capsule())
                .buttonStyle(PressStyle())
                .accessibilityIdentifier("build.cancel")
            }
            Spacer()
            ElapsedLabel(state: state)
        }
    }

    @ViewBuilder
    private var titleBlock: some View {
        if let meta = state.meta, !failed {
            Text(meta.title)
                .display(34, weight: 800, width: 80, relativeTo: .largeTitle)
                .foregroundStyle(Theme.ink)
                .lineLimit(2)
                .fixedSize(horizontal: false, vertical: true)
                .transition(.opacity.combined(with: .offset(y: 8)))
                .id(meta.title)
                .accessibilityIdentifier("build.title")
            if !meta.tagline.isEmpty {
                Text(meta.tagline)
                    .font(.body)
                    .foregroundStyle(Theme.ink2)
                    .fixedSize(horizontal: false, vertical: true)
            }
        } else if failed {
            Text("That one didn't come together.")
                .display(28, weight: 800, width: 82, relativeTo: .title1)
                .foregroundStyle(Theme.ink)
                .fixedSize(horizontal: false, vertical: true)
        } else {
            Text("Planning it out")
                .display(34, weight: 800, width: 80, relativeTo: .largeTitle)
                .foregroundStyle(Theme.ink3)
                .accessibilityIdentifier("build.title")
            Text(state.input)
                .font(.body)
                .foregroundStyle(Theme.ink2)
                .lineLimit(2)
        }
    }

    private var failureBlock: some View {
        VStack(alignment: .leading, spacing: Space.l) {
            Text(failureMessage)
                .font(.body)
                .foregroundStyle(Theme.ink2)
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityIdentifier("build.failure")
            Text("“\(state.input)”")
                .font(.subheadline)
                .foregroundStyle(Theme.ink3)
                .lineLimit(3)
        }
    }

    private var failureMessage: String {
        guard let f = state.failure else { return "Something went wrong. Try again." }
        switch f.code {
        case .refused: return f.message.isEmpty ? "Curio can't make that one. Try a different idea." : f.message
        case .unreachable: return "Can't reach Curio right now. Check your connection and try again."
        case .too_large: return "It came out too big to keep. Try a simpler version."
        case .quota where app.isPro: return "That's today's limit. It resets tomorrow."
        default: return f.message.isEmpty ? "Something went wrong. Try again." : f.message
        }
    }

    @ViewBuilder
    private var footer: some View {
        if failed {
            VStack(spacing: Space.s) {
                PillButton(title: "Try again", large: true) {
                    let prompt = state.input
                    app.jobs.dismiss()
                    app.make(prompt)
                }
                .accessibilityIdentifier("build.retry")
                PillButton(title: "Edit the idea", style: .secondary, large: true) { editPrompt(state.input) }
                    .accessibilityIdentifier("build.edit")
            }
        } else if state.stage != .done {
            Button {
                app.router.dismissSheet()
            } label: {
                Text("Keep building in the background")
                    .font(.subheadline.weight(.medium))
                    .foregroundStyle(Theme.ink2)
                    .underline(color: Theme.ink3)
                    .frame(minHeight: 44)
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("build.background")
        } else {
            Color.clear.frame(height: 44)
        }
    }

    // MARK: Done → Player

    private func finish() {
        guard !settled, let id = state.curioID else { return }
        withAnimation(reduceMotion ? .none : .spring(response: 0.5, dampingFraction: 0.55)) { settled = true }
        Task {
            try? await Task.sleep(for: .milliseconds(1100))
            guard app.jobs.state?.curioID == id else { return }
            app.router.dismissSheetThenPlay(id)
        }
    }
}

// MARK: - Printing cover

/// The cover as it prints: blank paper first, the pattern drawing in with progress, crop marks and
/// a moving print head while it works. On done the marks go and the title is set.
struct PrintingCover: View {
    let state: JobRunner.State
    var settled = false
    var compact = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var spec: CoverSpec { state.meta?.cover ?? CoverSpec(palette: ["#fbf8f2", "#17150f", "#ff4d1c"], pattern: "dots", seed: 1) }
    private var working: Bool { !state.isTerminal || state.resumable }

    var body: some View {
        CoverView(spec: spec, title: state.meta?.title ?? "", reveal: state.stage == .done ? 1 : max(0, state.progress))
            .overlay {
                if working && !reduceMotion {
                    PrintHead()
                        .clipShape(RoundedRectangle(cornerRadius: compact ? 10 : Radius.cover, style: .continuous))
                        .allowsHitTesting(false)
                }
            }
            .padding(compact ? 0 : 14)
            .background {
                if !compact {
                    CropMarks()
                        .stroke(Theme.ink.opacity(0.45), lineWidth: 1)
                        .opacity(state.stage == .done ? 0 : 1)
                }
            }
            .scaleEffect(settled ? 1.0 : (state.stage == .done ? 1.035 : 1.0))
            .animation(.easeInOut(duration: 0.6), value: state.progress)
            .animation(Motion.gentle, value: state.stage)
    }
}

/// A thin signal line that sweeps down the sheet, like a print head.
private struct PrintHead: View {
    var body: some View {
        TimelineView(.animation) { ctx in
            GeometryReader { geo in
                let t = ctx.date.timeIntervalSinceReferenceDate
                let phase = (t.truncatingRemainder(dividingBy: 2.6)) / 2.6
                // A soft vermilion band with a bright edge: reads on light and dark covers alike.
                LinearGradient(colors: [Theme.signal.opacity(0), Theme.signal.opacity(0.22)], startPoint: .top, endPoint: .bottom)
                    .frame(height: 26)
                    .overlay(alignment: .bottom) { Rectangle().fill(Theme.signal.opacity(0.8)).frame(height: 1.5) }
                    .offset(y: geo.size.height * phase - 26)
            }
        }
    }
}

/// Printer's crop marks at the four corners, just outside the sheet.
nonisolated struct CropMarks: Shape {
    var length: CGFloat = 12
    var inset: CGFloat = 14

    func path(in rect: CGRect) -> Path {
        var p = Path()
        let r = rect.insetBy(dx: inset, dy: inset)
        let gap: CGFloat = 4
        for (x, y, sx, sy) in [(r.minX, r.minY, -1.0, -1.0), (r.maxX, r.minY, 1.0, -1.0),
                                (r.minX, r.maxY, -1.0, 1.0), (r.maxX, r.maxY, 1.0, 1.0)] {
            // horizontal mark, outside the corner
            p.move(to: CGPoint(x: x + sx * gap, y: y))
            p.addLine(to: CGPoint(x: x + sx * (gap + length), y: y))
            // vertical mark
            p.move(to: CGPoint(x: x, y: y + sy * gap))
            p.addLine(to: CGPoint(x: x, y: y + sy * (gap + length)))
        }
        return p
    }
}

// MARK: - Step log

/// Real step markers in mono, newest at the bottom, older ones fading out.
struct StepLog: View {
    let state: JobRunner.State
    var lines = 4

    private struct Entry: Hashable { var id: Int; var text: String }

    /// Ids are positions in the whole log, so a repeated step text still animates as a new line.
    private var entries: [Entry] {
        let steps = state.steps.enumerated().map { Entry(id: $0.offset, text: $0.element) }
        let tail = Entry(id: steps.count, text: "")
        if state.resumable { return Array(steps.suffix(lines - 1)) + [Entry(id: tail.id, text: "Picking it back up…")] }
        if steps.isEmpty {
            let text = switch state.stage {
            case .connecting: "Starting"
            case .thinking: "Planning it out"
            default: "Writing it"
            }
            return [Entry(id: -1, text: text)]
        }
        if state.stage == .done {
            return Array(steps.suffix(lines - 1)) + [Entry(id: tail.id, text: state.kind == .make ? "Done" : "Landed")]
        }
        return Array(steps.suffix(lines))
    }

    var body: some View {
        let items = entries
        VStack(alignment: .leading, spacing: 7) {
            ForEach(Array(items.enumerated()), id: \.element.id) { i, entry in
                let text = entry.text
                let fromBottom = items.count - 1 - i
                let newest = fromBottom == 0
                HStack(spacing: Space.s) {
                    LiveDot(active: newest && !state.isTerminal || newest && state.resumable,
                            done: newest && state.stage == .done)
                    Text(text)
                        .mono(11, weight: newest ? .semibold : .medium)
                        .foregroundStyle(Theme.ink)
                        .lineLimit(1)
                }
                .opacity([1, 0.5, 0.28, 0.14][min(fromBottom, 3)])
                .transition(.asymmetric(insertion: .opacity.combined(with: .offset(y: 10)), removal: .opacity))
            }
        }
        .animation(Motion.spring, value: items)
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(items.last?.text ?? "")
        .accessibilityIdentifier("build.steps")
    }
}

/// Small square marker: pulsing signal while live, ink check-square when done, faint otherwise.
private struct LiveDot: View {
    var active: Bool
    var done = false
    @State private var on = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        RoundedRectangle(cornerRadius: 1.5, style: .continuous)
            .fill(active ? Theme.signal : done ? Theme.signal : Theme.ink3)
            .frame(width: 6, height: 6)
            .opacity(active && on ? 0.35 : 1)
            .animation(active && !reduceMotion ? .easeInOut(duration: 0.7).repeatForever(autoreverses: true) : .default, value: on)
            .onAppear { on = active }
            .onChange(of: active) { _, a in on = a }
    }
}

/// "WRITING · 0:42" — the phase and a ticking timer.
struct ElapsedLabel: View {
    let state: JobRunner.State

    var body: some View {
        TimelineView(.periodic(from: .now, by: 1)) { ctx in
            let s = max(0, Int((state.finishedAt ?? ctx.date).timeIntervalSince(state.startedAt)))
            MonoLabel(text: "\(phase) · \(s / 60):\(String(format: "%02d", s % 60))",
                      color: state.stage == .failed && !state.resumable ? Theme.signal : Theme.ink2, size: 11)
                .monospacedDigit()
        }
        .accessibilityIdentifier("build.elapsed")
    }

    private var phase: String {
        if state.resumable { return "Reconnecting" }
        switch state.stage {
        case .connecting: return "Starting"
        case .thinking: return "Planning"
        case .writing: return "Writing"
        case .finishing: return "Finishing"
        case .done: return "Done"
        case .failed: return "Stopped"
        }
    }
}
