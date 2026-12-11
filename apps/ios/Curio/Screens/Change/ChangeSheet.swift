import SwiftUI

/// Change: say what should change, watch it work inline, and the Takes below to go back to any
/// earlier version. Over the Player the sheet closes when the take lands, and the Player shows a
/// "TAKE n · summary · Undo" slip; over the Shelf it stays open with the new take on top.
struct ChangeSheet: View {
    @Environment(AppModel.self) private var app
    @Environment(\.dismiss) private var dismiss
    let curioID: UUID
    let autoSend: Bool
    @State private var text: String
    @FocusState private var focused: Bool
    @State private var didAutoSend = false

    init(curioID: UUID, prefill: String?, autoSend: Bool = false) {
        self.curioID = curioID
        self.autoSend = autoSend
        _text = State(initialValue: prefill ?? "")
    }

    private var curio: Curio? { app.store.curio(curioID) }
    private var job: JobRunner.State? {
        app.jobs.state.flatMap { $0.kind == .change && $0.curioID == curioID ? $0 : nil }
    }
    /// A make (or another curio's change) is running; one job at a time.
    private var busyElsewhere: Bool { app.jobs.isRunning && job == nil }

    static let chips: [(label: String, instruction: String, sends: Bool)] = [
        ("Make it harder", "Make it harder", true),
        ("Make it easier", "Make it easier", true),
        ("Add sound", "Add sound effects for the main actions", true),
        ("New look", "Give it a new look with a fresh color palette", true),
        ("Something's broken…", "Something's broken: ", false),
    ]

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                header
                    .padding(.top, Space.xl)
                    .padding(.bottom, Space.l)

                if let job, !job.isTerminal || job.resumable {
                    WorkingCard(state: job) { app.jobs.cancel() }
                        .transition(.opacity.combined(with: .scale(scale: 0.98, anchor: .top)))
                } else {
                    composer
                        .transition(.opacity)
                    if let job, job.stage == .failed {
                        failureLine(job)
                            .padding(.top, Space.m)
                    }
                }

                if let curio, !curio.takes.isEmpty {
                    CardCaption(text: curio.takes.count == 1 ? "Takes · 1" : "Takes · \(curio.takes.count)")
                    TakesList(curio: curio)
                }
            }
            .padding(.horizontal, Space.gutter)
            .padding(.bottom, Space.xxl)
            .animation(Motion.spring, value: job?.stage)
        }
        .scrollIndicators(.hidden)
        .scrollDismissesKeyboard(.interactively)
        .background(PaperBackground())
        .presentationDragIndicator(.visible)
        .onAppear {
            app.changeSheetCurio = curioID
            if autoSend, !didAutoSend, !text.isEmpty, job == nil {
                didAutoSend = true
                send(text)
            }
        }
        .onDisappear {
            if app.changeSheetCurio == curioID { app.changeSheetCurio = nil }
            if let job, job.isTerminal, !job.resumable { app.jobs.dismiss() }
        }
        .onChange(of: job?.stage) { _, stage in
            guard let stage else { return }
            if stage == .done {
                if app.router.playing == curioID {
                    // Back to the game; the Player shows the landed slip with Undo.
                    app.jobs.dismiss()
                    dismiss()
                } else {
                    text = ""
                }
            } else if stage == .failed, let job {
                app.handlePlanFailure(job)
            }
        }
    }

    // MARK: Header

    private var header: some View {
        HStack(alignment: .top, spacing: Space.m) {
            if let curio {
                CoverView(spec: curio.cover, title: "", showsTitle: false, showsShadow: false)
                    .frame(width: 38)
                VStack(alignment: .leading, spacing: 2) {
                    Text(curio.title)
                        .display(26, weight: 800, width: 80, relativeTo: .title1)
                        .foregroundStyle(Theme.ink)
                        .lineLimit(1)
                    MonoLabel(text: "\(curio.kind.label) · Take \(curio.currentTake) of \(curio.takes.count)")
                }
            }
            Spacer(minLength: 0)
        }
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isHeader)
    }

    // MARK: Composer

    private var composer: some View {
        VStack(alignment: .leading, spacing: Space.m) {
            HStack(alignment: .bottom, spacing: Space.s) {
                TextField("What should change?", text: $text, axis: .vertical)
                    .font(.system(size: 19, weight: .regular))
                    .foregroundStyle(Theme.ink)
                    .tint(Theme.signal)
                    .lineLimit(1...5)
                    .focused($focused)
                    .submitLabel(.send)
                    .onSubmit { send(text) }
                    .padding(.vertical, 9)
                    .accessibilityIdentifier("change.field")
                Button { send(text) } label: {
                    Image(systemName: "arrow.up")
                        .font(.system(size: 16, weight: .bold))
                        .foregroundStyle(Theme.onSignal)
                        .frame(width: 40, height: 40)
                        .background(Theme.signal, in: Circle())
                }
                .buttonStyle(PressStyle(scale: 0.9))
                .disabled(trimmed.isEmpty || busyElsewhere)
                .opacity(trimmed.isEmpty || busyElsewhere ? 0.35 : 1)
                .accessibilityLabel("Send")
                .accessibilityIdentifier("change.send")
            }
            .padding(.leading, Space.l)
            .padding(.trailing, Space.s)
            .padding(.vertical, Space.s)
            .background(Theme.card, in: RoundedRectangle(cornerRadius: 22, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 22, style: .continuous).strokeBorder(Theme.hairline, lineWidth: 1))

            if busyElsewhere {
                MonoLabel(text: "Another build is running · one at a time", color: Theme.ink2)
            }

            ScrollView(.horizontal) {
                HStack(spacing: Space.s) {
                    ForEach(Self.chips, id: \.label) { chip in
                        Button {
                            if chip.sends {
                                send(chip.instruction)
                            } else {
                                text = chip.instruction
                                focused = true
                            }
                        } label: {
                            Text(chip.label)
                                .font(.subheadline.weight(.medium))
                                .foregroundStyle(Theme.ink)
                                .padding(.horizontal, Space.m + 2)
                                .frame(minHeight: 36)
                                .overlay(Capsule().strokeBorder(Theme.ink.opacity(0.22), lineWidth: 1))
                                .contentShape(Capsule())
                        }
                        .buttonStyle(PressStyle())
                        .disabled(busyElsewhere)
                        .accessibilityIdentifier("change.chip.\(chip.label)")
                    }
                }
                .padding(.horizontal, Space.gutter)
            }
            .scrollIndicators(.hidden)
            .padding(.horizontal, -Space.gutter)
        }
    }

    private var trimmed: String { text.trimmingCharacters(in: .whitespacesAndNewlines) }

    private func send(_ instruction: String) {
        let instruction = instruction.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !instruction.isEmpty else { return }
        focused = false
        if app.change(curioID, instruction: instruction) { text = instruction }
    }

    private func failureLine(_ job: JobRunner.State) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: Space.s) {
            RoundedRectangle(cornerRadius: 1.5).fill(Theme.signal).frame(width: 6, height: 6)
            Text(job.failure?.message ?? "That change didn't go through.")
                .font(.subheadline)
                .foregroundStyle(Theme.ink2)
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityIdentifier("change.failure")
            Spacer(minLength: 0)
            Button("Try again") { send(job.input) }
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(Theme.ink)
                .accessibilityIdentifier("change.retry")
        }
    }
}

// MARK: - Working

/// The change in progress: the instruction, a thin progress line, the latest steps, Stop.
private struct WorkingCard: View {
    let state: JobRunner.State
    let stop: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: Space.m) {
            HStack(alignment: .firstTextBaseline) {
                ElapsedLabel(state: state)
                Spacer()
                Button("Stop", action: stop)
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(Theme.ink)
                    .padding(.horizontal, Space.m + 2)
                    .frame(height: 32)
                    .background(Theme.well, in: Capsule())
                    .buttonStyle(PressStyle())
                    .accessibilityIdentifier("change.stop")
            }
            Text("“\(state.input)”")
                .display(21, weight: 700, width: 86, relativeTo: .title3)
                .foregroundStyle(Theme.ink)
                .lineLimit(3)
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityIdentifier("change.working")
            ProgressLine(value: state.progress)
            StepLog(state: state, lines: 3)
        }
        .padding(Space.l)
        .background(Theme.card, in: RoundedRectangle(cornerRadius: Radius.card, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: Radius.card, style: .continuous).strokeBorder(Theme.hairline, lineWidth: 1))
    }
}

/// A 2pt signal line on a hairline track.
struct ProgressLine: View {
    let value: Double
    var body: some View {
        GeometryReader { geo in
            ZStack(alignment: .leading) {
                Capsule().fill(Theme.hairline)
                Capsule().fill(Theme.signal).frame(width: max(4, geo.size.width * value))
            }
        }
        .frame(height: 3)
        .animation(.easeInOut(duration: 0.5), value: value)
        .accessibilityElement()
        .accessibilityLabel("Progress")
        .accessibilityValue("\(Int(value * 100)) percent")
    }
}

// MARK: - Takes

private struct TakesList: View {
    @Environment(AppModel.self) private var app
    let curio: Curio

    var body: some View {
        let takes = Array(curio.takes.reversed())
        VStack(spacing: 0) {
            ForEach(Array(takes.enumerated()), id: \.element.id) { i, take in
                TakeRow(curio: curio, take: take) {
                    guard take.n != curio.currentTake else { return }
                    app.restoreTake(take.n, of: curio.id)
                    app.toasts.show("Back to this one", label: "TAKE \(take.n)")
                }
                if i < takes.count - 1 { Hairline().padding(.leading, 56 + Space.m) }
            }
        }
        .padding(.horizontal, Space.l)
        .padding(.vertical, Space.xs)
        .background(Theme.card, in: RoundedRectangle(cornerRadius: Radius.card, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: Radius.card, style: .continuous).strokeBorder(Theme.hairline, lineWidth: 1))
        .animation(Motion.spring, value: curio.takes.map(\.id))
        .animation(Motion.spring, value: curio.currentTake)
    }
}

struct TakeRow: View {
    @Environment(AppModel.self) private var app
    let curio: Curio
    let take: Take
    let restore: () -> Void

    private var isCurrent: Bool { take.n == curio.currentTake }

    var body: some View {
        Button(action: restore) {
            HStack(alignment: .center, spacing: Space.m) {
                thumb
                VStack(alignment: .leading, spacing: 3) {
                    HStack(spacing: Space.s) {
                        MonoLabel(text: "Take \(take.n)", color: Theme.ink, size: 10.5)
                        if isCurrent {
                            Text("Playing")
                                .mono(9.5, weight: .semibold)
                                .foregroundStyle(Theme.onSignal)
                                .padding(.horizontal, 6)
                                .padding(.vertical, 2)
                                .background(Theme.signal, in: Capsule())
                        }
                    }
                    Text(title)
                        .font(.subheadline.weight(isCurrent ? .semibold : .regular))
                        .foregroundStyle(Theme.ink)
                        .lineLimit(2)
                        .multilineTextAlignment(.leading)
                    MonoLabel(text: take.createdAt.formatted(.relative(presentation: .named)), color: Theme.ink3, size: 9.5)
                }
                Spacer(minLength: 0)
                if !isCurrent {
                    Image(systemName: "arrow.uturn.backward")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(Theme.ink3)
                        .accessibilityHidden(true)
                }
            }
            .padding(.vertical, Space.m)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Take \(take.n), \(title)\(isCurrent ? ", playing" : "")")
        .accessibilityHint(isCurrent ? "" : "Switches back to this take")
        .accessibilityIdentifier("take.\(take.n)")
    }

    private var title: String {
        if take.n == 1 && (take.summary.isEmpty || take.summary == "First take") { return "First take" }
        return take.summary.isEmpty ? (take.instruction ?? "Take \(take.n)") : take.summary
    }

    @ViewBuilder
    private var thumb: some View {
        Group {
            if take.hasThumb, let image = app.store.thumbnail(for: curio.id, take: take.n) {
                Image(uiImage: image).resizable().scaledToFill()
            } else {
                // No capture yet: the cover, quietly.
                CoverView(spec: curio.cover, title: "", showsTitle: false, showsShadow: false)
                    .opacity(0.85)
            }
        }
        .frame(width: 42, height: 56)
        .clipShape(RoundedRectangle(cornerRadius: 7, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 7, style: .continuous).strokeBorder(isCurrent ? Theme.signal : Theme.hairline,
                                                                                    lineWidth: isCurrent ? 1.5 : 1))
    }
}
