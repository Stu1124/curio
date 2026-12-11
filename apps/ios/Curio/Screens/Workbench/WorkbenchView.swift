import SwiftUI

/// Create: a big editor in display type, an idea deck, and "Make it". While a make is in
/// flight (or just failed) the same sheet shows the Build screen instead, so reopening the sheet
/// from the shelf's printing tile lands back on the build.
struct WorkbenchView: View {
    @Environment(AppModel.self) private var app
    @State private var text: String

    init(prefill: String?) { _text = State(initialValue: prefill ?? "") }

    var body: some View {
        let job = app.jobs.state?.kind == .make ? app.jobs.state : nil
        ZStack {
            if let job {
                BuildView(state: job) { prompt in
                    // "Edit the idea" after a failure: back to the editor with their words.
                    text = prompt
                    app.jobs.dismiss()
                }
                .transition(.asymmetric(insertion: .opacity.combined(with: .scale(scale: 0.98)), removal: .opacity))
            } else {
                WorkbenchEditor(text: $text)
                    .transition(.opacity)
            }
        }
        .animation(Motion.spring, value: job == nil)
        .background(PaperBackground())
        .onDisappear {
            // A finished build has moved on to the Player (or the shelf); forget it.
            if app.jobs.state?.kind == .make, app.jobs.state?.stage == .done { app.jobs.dismiss() }
        }
    }
}

// MARK: - Editor

private struct WorkbenchEditor: View {
    @Environment(AppModel.self) private var app
    @Environment(\.dismiss) private var dismiss
    @Environment(\.dynamicTypeSize) private var typeSize
    @Binding var text: String
    @FocusState private var focused: Bool
    @State private var placeholderIndex = 0
    @State private var visibleIdea: String?
    @State private var group: Idea.Group = .arcade
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var trimmed: String { text.trimmingCharacters(in: .whitespacesAndNewlines) }
    /// A change is running; one job at a time.
    private var busyElsewhere: Bool { app.jobs.isRunning && app.jobs.state?.kind == .change }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            header
                .padding(.horizontal, Space.gutter)
                .padding(.top, Space.l)

            editor
                .padding(.horizontal, Space.gutter - 5) // TextEditor's own inset
                .padding(.top, Space.s)
                .frame(maxHeight: .infinity, alignment: .top)
                .contentShape(Rectangle())
                .onTapGesture { focused = true }

            if !(focused && typeSize >= .xxLarge) {
                ideaDeck
                    .padding(.bottom, Space.m)
                    .transition(.opacity)
            }
        }
        .animation(Motion.snappy, value: focused)
        .safeAreaInset(edge: .bottom, spacing: 0) { makeButton }
        .task(id: reduceMotion) { await cyclePlaceholders() }
        .onChange(of: visibleIdea) { _, id in
            if let id, let idea = Ideas.all.first(where: { $0.id == id }), idea.group != group {
                withAnimation(Motion.snappy) { group = idea.group }
            }
        }
    }

    // MARK: Header

    private var header: some View {
        HStack(alignment: .center) {
            RoundIconButton(systemImage: "xmark", label: "Close", size: 38) {
                focused = false
                dismiss()
            }
            .accessibilityIdentifier("workbench.close")
            Spacer()
            allowance
        }
    }

    @ViewBuilder
    private var allowance: some View {
        if let left = app.freeMakesLeft {
            HStack(spacing: 6) {
                Circle().fill(left > 0 ? Theme.ink3 : Theme.signal).frame(width: 6, height: 6)
                MonoLabel(text: left == 0 ? "No free makes left" : left == 1 ? "1 free make left" : "\(left) free makes left",
                          color: left > 0 ? Theme.ink2 : Theme.signal, size: 10.5)
            }
            .padding(.horizontal, Space.m)
            .frame(height: 30)
            .overlay(Capsule().strokeBorder(Theme.hairline, lineWidth: 1))
            .accessibilityElement(children: .combine)
            .accessibilityIdentifier("workbench.allowance")
        }
    }

    // MARK: Editor

    private var editor: some View {
        ZStack(alignment: .topLeading) {
            if text.isEmpty {
                Text(Ideas.placeholders[placeholderIndex])
                    .display(31, weight: 650, width: 86, relativeTo: .title1)
                    .foregroundStyle(Theme.ink3)
                    .padding(.horizontal, 5)
                    .padding(.top, 8)
                    .id(placeholderIndex)
                    .transition(.asymmetric(insertion: .opacity.combined(with: .offset(y: 10)),
                                            removal: .opacity.combined(with: .offset(y: -10))))
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
            }
            TextEditor(text: $text)
                .display(31, weight: 650, width: 86, relativeTo: .title1)
                .foregroundStyle(Theme.ink)
                .tint(Theme.signal)
                .scrollContentBackground(.hidden)
                .focused($focused)
                .accessibilityLabel("Describe a game or tiny app")
                .accessibilityIdentifier("workbench.editor")
        }
    }

    private func cyclePlaceholders() async {
        guard !reduceMotion else { return }
        while !Task.isCancelled {
            try? await Task.sleep(for: .seconds(3.2))
            guard text.isEmpty else { continue }
            withAnimation(.easeInOut(duration: 0.45)) {
                placeholderIndex = (placeholderIndex + 1) % Ideas.placeholders.count
            }
        }
    }

    // MARK: Idea deck

    private var ideaDeck: some View {
        VStack(alignment: .leading, spacing: Space.m) {
            HStack(spacing: Space.xs) {
                ScrollView(.horizontal) {
                    HStack(spacing: Space.l) {
                        ForEach(Idea.Group.allCases) { g in
                            Button {
                                Haptics.tap()
                                withAnimation(Motion.spring) {
                                    group = g
                                    visibleIdea = Ideas.ideas(in: g).first?.id
                                }
                            } label: {
                                Text(g.rawValue)
                                    .mono(11, weight: g == group ? .semibold : .medium)
                                    .foregroundStyle(g == group ? Theme.ink : Theme.ink3)
                                    .padding(.vertical, Space.s)
                                    .overlay(alignment: .bottom) {
                                        if g == group {
                                            Rectangle().fill(Theme.signal).frame(height: 2).offset(y: 1)
                                        }
                                    }
                            }
                            .buttonStyle(.plain)
                            .accessibilityAddTraits(g == group ? .isSelected : [])
                        }
                    }
                }
                .scrollIndicators(.hidden)
                Spacer(minLength: Space.s)
                Button(action: shuffle) {
                    HStack(spacing: 6) {
                        Image(systemName: "shuffle").font(.system(size: 13, weight: .semibold))
                        Text("Shuffle").font(.subheadline.weight(.semibold))
                    }
                    .foregroundStyle(Theme.ink)
                    .padding(.horizontal, Space.m + 2)
                    .frame(minHeight: 34)
                    .background(Theme.well, in: Capsule())
                }
                .buttonStyle(PressStyle())
                .accessibilityHint("Drops a random idea into the editor")
                .accessibilityIdentifier("workbench.shuffle")
            }
            // Four tabs and Shuffle must share one line; the cards below carry the big text.
            .dynamicTypeSize(...DynamicTypeSize.large)
            .padding(.horizontal, Space.gutter)

            // Two ideas per column, paged by column.
            ScrollView(.horizontal) {
                LazyHGrid(rows: deckRows, spacing: Space.m) {
                    ForEach(Ideas.all) { idea in
                        IdeaCard(idea: idea) { use(idea) }
                            .id(idea.id)
                    }
                }
                .scrollTargetLayout()
                .padding(.horizontal, Space.gutter)
            }
            .fixedSize(horizontal: false, vertical: true)
            .scrollIndicators(.hidden)
            .scrollTargetBehavior(.viewAligned)
            .scrollPosition(id: $visibleIdea, anchor: .leading)
            .accessibilityIdentifier("workbench.ideas")
        }
    }

    /// Two rows of cards normally; one at the largest text sizes so the editor keeps room.
    private var deckRows: [GridItem] {
        Array(repeating: GridItem(.fixed(cardHeight), spacing: Space.s + 2), count: typeSize >= .xxLarge ? 1 : 2)
    }

    @ScaledMetric(relativeTo: .footnote) private var cardHeight: CGFloat = 92

    private func use(_ idea: Idea) {
        Haptics.tap()
        withAnimation(Motion.snappy) { text = idea.prompt }
    }

    private func shuffle() {
        var pick = Ideas.all.randomElement()!
        while pick.prompt == text && Ideas.all.count > 1 { pick = Ideas.all.randomElement()! }
        Haptics.play("soft")
        withAnimation(Motion.spring) {
            text = pick.prompt
            group = pick.group
            visibleIdea = pick.id
        }
    }

    // MARK: Make it

    private var makeButton: some View {
        VStack(spacing: Space.s) {
            if busyElsewhere {
                MonoLabel(text: "A change is still running", color: Theme.ink2)
            }
            PillButton(title: "Make it", large: true) {
                focused = false
                app.make(trimmed)
            }
            .disabled(trimmed.isEmpty || busyElsewhere)
            .accessibilityIdentifier("workbench.make")
        }
        .padding(.horizontal, Space.gutter)
        .padding(.top, Space.s)
        .padding(.bottom, Space.s)
        .background(Theme.paper.opacity(focused ? 0.96 : 0).ignoresSafeArea())
    }
}

/// One ready idea: a small cover, its name, the sentence that goes into the editor.
private struct IdeaCard: View {
    let idea: Idea
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(alignment: .top, spacing: Space.m) {
                CoverView(spec: idea.cover, title: "", showsTitle: false, showsShadow: false)
                    .frame(width: 50)
                VStack(alignment: .leading, spacing: 2) {
                    Text(idea.name)
                        .display(17, weight: 750, width: 84, relativeTo: .headline)
                        .foregroundStyle(Theme.ink)
                        .lineLimit(1)
                    Text(idea.prompt)
                        .font(.footnote)
                        .foregroundStyle(Theme.ink2)
                        .lineLimit(2)
                        .multilineTextAlignment(.leading)
                }
                Spacer(minLength: 0)
            }
            .padding(.horizontal, Space.m)
            .padding(.vertical, Space.s + 2)
            .frame(width: 300, alignment: .topLeading)
            .frame(maxHeight: .infinity, alignment: .topLeading)
            .background(Theme.card, in: RoundedRectangle(cornerRadius: Radius.card, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: Radius.card, style: .continuous).strokeBorder(Theme.hairline, lineWidth: 1))
            .contentShape(RoundedRectangle(cornerRadius: Radius.card, style: .continuous))
        }
        .buttonStyle(PressStyle(scale: 0.97))
        .accessibilityLabel("\(idea.group.rawValue): \(idea.name). \(idea.prompt)")
        .accessibilityHint("Puts this idea in the editor")
        .accessibilityIdentifier("idea.\(idea.name)")
    }
}
