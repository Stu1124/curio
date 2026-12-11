import SwiftUI

/// Home: the collection. Wordmark, "Yours" then "Starters", and the floating Make bar.
struct ShelfView: View {
    @Environment(AppModel.self) private var app
    let zoom: Namespace.ID

    private let columns = [
        GridItem(.flexible(), spacing: Space.l, alignment: .top),
        GridItem(.flexible(), spacing: Space.l, alignment: .top),
    ]

    var body: some View {
        let yours = app.store.yours
        let starters = app.store.starters
        // A make in flight (or one that stopped) sits at the front of "Yours" as a printing cover.
        let printing = app.jobs.state.flatMap { $0.kind == .make && $0.stage != .done ? $0 : nil }
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                header
                    .padding(.bottom, Space.xl)

                SectionHeader(title: "Yours", count: yours.count, printing: printing != nil)
                LazyVGrid(columns: columns, spacing: Space.xl + 2) {
                    if let printing {
                        PrintingCard(state: printing) { app.router.presentWorkbench() }
                            .transition(.scale(scale: 0.85).combined(with: .opacity))
                    }
                    if yours.isEmpty && printing == nil {
                        Button { app.router.presentWorkbench() } label: {
                            VStack(alignment: .leading, spacing: Space.s) {
                                EmptyCover(text: "Your first one goes here")
                                MonoLabel(text: "Tap to make", color: Theme.ink3)
                            }
                        }
                        .buttonStyle(PressStyle(scale: 0.97))
                        .accessibilityIdentifier("shelf.empty")
                        .transition(.opacity.combined(with: .scale(scale: 0.95)))
                    }
                    ForEach(yours) { curio in
                        CoverCard(curio: curio, zoom: zoom)
                            .transition(.asymmetric(insertion: .scale(scale: 0.85).combined(with: .opacity),
                                                    removal: .scale(scale: 0.8).combined(with: .opacity)))
                    }
                }
                .padding(.bottom, Space.xxl + Space.s)

                if !starters.isEmpty {
                    SectionHeader(title: "Starters", count: starters.count)
                    LazyVGrid(columns: columns, spacing: Space.xl + 2) {
                        ForEach(starters) { curio in
                            CoverCard(curio: curio, zoom: zoom)
                                .transition(.scale(scale: 0.85).combined(with: .opacity))
                        }
                    }
                }
            }
            .padding(.horizontal, Space.gutter)
            .padding(.bottom, 132) // room for the Make bar
            .animation(Motion.spring, value: yours.map(\.id))
            .animation(Motion.spring, value: printing == nil)
            .animation(Motion.spring, value: starters.map(\.id))
        }
        .scrollIndicators(.hidden)
        .background(PaperBackground())
        .overlay(alignment: .bottom) {
            MakeBar { app.router.presentWorkbench() }
        }
    }

    private var header: some View {
        HStack(alignment: .firstTextBaseline) {
            Text("Curio")
                .display(46, weight: 800, width: 80, relativeTo: .largeTitle)
                .foregroundStyle(Theme.ink)
                .accessibilityAddTraits(.isHeader)
            Spacer()
            RoundIconButton(systemImage: "person", label: "Settings") {
                app.router.presentSettings()
            }
            .accessibilityIdentifier("shelf.settings")
            .alignmentGuide(.firstTextBaseline) { d in d[VerticalAlignment.center] + 6 }
        }
        .padding(.top, Space.s)
    }
}

private struct SectionHeader: View {
    let title: String
    let count: Int
    var printing = false

    private var countText: String {
        let pieces = count == 0 ? "Nothing yet" : count == 1 ? "1 piece" : "\(count) pieces"
        guard printing else { return pieces }
        return count == 0 ? "1 printing" : "\(pieces) · 1 printing"
    }

    var body: some View {
        HStack(alignment: .lastTextBaseline, spacing: Space.s) {
            Text(title)
                .display(24, weight: 750, width: 85, relativeTo: .title2)
                .foregroundStyle(Theme.ink)
            Spacer()
            MonoLabel(text: countText)
        }
        .padding(.bottom, Space.m)
        .overlay(alignment: .bottom) {
            Rectangle().fill(Theme.hairline).frame(height: 1).offset(y: -4)
        }
        .padding(.bottom, Space.xs)
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isHeader)
    }
}

/// A cover on the shelf. Tap plays; long-press for the context menu.
struct CoverCard: View {
    @Environment(AppModel.self) private var app
    let curio: Curio
    let zoom: Namespace.ID

    var body: some View {
        Button {
            Haptics.start()
            app.router.play(curio.id)
        } label: {
            VStack(alignment: .leading, spacing: Space.s + 1) {
                CoverView(spec: curio.cover, title: curio.title)
                    .matchedTransitionSource(id: curio.id, in: zoom) { source in
                        source.clipShape(RoundedRectangle(cornerRadius: Radius.cover, style: .continuous))
                    }
                MonoLabel(text: curio.metaLine)
                    .padding(.leading, 2)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(PressStyle(scale: 0.965))
        .contextMenu {
            Button { app.router.play(curio.id) } label: { Label("Play", systemImage: "play") }
            Button { app.router.presentChange(for: curio.id) } label: { Label("Change", systemImage: "pencil") }
            Button { app.router.renaming = curio.id } label: { Label("Rename", systemImage: "character.cursor.ibeam") }
            Button { app.duplicate(curio.id) } label: { Label("Duplicate", systemImage: "plus.square.on.square") }
            Divider()
            Button { app.shareLink(curio.id) } label: { Label("Share link", systemImage: "link") }
            Button { app.exportHTML(curio.id) } label: { Label("Export HTML", systemImage: "square.and.arrow.up") }
            Divider()
            Button(role: .destructive) { app.router.confirmingDelete = curio.id } label: { Label("Delete", systemImage: "trash") }
        } preview: {
            CoverView(spec: curio.cover, title: curio.title, showsShadow: false)
                .frame(width: 270)
        }
        .accessibilityLabel("\(curio.title), \(curio.kind.rawValue)\(curio.currentTake > 1 ? ", take \(curio.currentTake)" : "")")
        .accessibilityHint("Plays it. Touch and hold for more.")
        .accessibilityIdentifier("cover.\(curio.title)")
    }
}

/// The make in flight, on the shelf: its cover printing in, "PRINTING · 42%". Tap reopens Build.
private struct PrintingCard: View {
    let state: JobRunner.State
    let open: () -> Void

    private var stopped: Bool { state.stage == .failed && !state.resumable }

    var body: some View {
        Button(action: open) {
            VStack(alignment: .leading, spacing: Space.s + 1) {
                PrintingCover(state: state, compact: true)
                    .saturation(stopped ? 0 : 1)
                    .opacity(stopped ? 0.55 : 1)
                HStack(spacing: 6) {
                    RoundedRectangle(cornerRadius: 1.5)
                        .fill(stopped ? Theme.ink3 : Theme.signal)
                        .frame(width: 6, height: 6)
                    MonoLabel(text: label, color: stopped ? Theme.ink2 : Theme.ink)
                }
                .padding(.leading, 2)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(PressStyle(scale: 0.965))
        .accessibilityLabel(stopped ? "A build stopped. Tap to see it." : "\(state.meta?.title ?? "A new curio") is printing, \(Int(state.progress * 100)) percent")
        .accessibilityIdentifier("shelf.printing")
    }

    private var label: String {
        if stopped { return "Didn't finish · Tap" }
        if state.resumable { return "Reconnecting" }
        if state.stage == .connecting || state.stage == .thinking { return "Planning" }
        return "Printing · \(Int(state.progress * 100))%"
    }
}

/// Floating paper slip that opens the Workbench.
struct MakeBar: View {
    let action: () -> Void
    @State private var caretOn = true
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        Button(action: {
            Haptics.make()
            action()
        }) {
            HStack(spacing: Space.m) {
                HStack(spacing: 3) {
                    Rectangle()
                        .fill(Theme.signal)
                        .frame(width: 2, height: 20)
                        .opacity(caretOn ? 1 : 0)
                    // Long form when it fits, then a shorter one, then wrap — never truncate.
                    ViewThatFits(in: .horizontal) {
                        placeholder("Describe a game or tiny app…")
                        placeholder("Describe a game…")
                        placeholder("Make something").fixedSize(horizontal: false, vertical: true)
                    }
                    .foregroundStyle(Theme.ink2)
                    .dynamicTypeSize(...DynamicTypeSize.accessibility2)
                }
                Spacer(minLength: 0)
                Image(systemName: "plus")
                    .font(.system(size: 19, weight: .bold))
                    .foregroundStyle(Theme.onSignal)
                    .frame(width: 46, height: 46)
                    .background(Theme.signal, in: Circle())
            }
            .padding(.leading, Space.l + 2)
            .padding(.trailing, Space.s)
            .frame(minHeight: 62)
            .background(Theme.card, in: RoundedRectangle(cornerRadius: 22, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 22, style: .continuous).strokeBorder(Theme.hairline, lineWidth: 1))
            .shadow(color: .black.opacity(0.08), radius: 1, y: 1)
            .shadow(color: .black.opacity(0.14), radius: 18, y: 10)
            .contentShape(RoundedRectangle(cornerRadius: 22, style: .continuous))
        }
        .buttonStyle(PressStyle(scale: 0.975))
        // On the button itself, so its frame is the slip and not the fade behind it.
        .accessibilityLabel("Make something")
        .accessibilityHint("Describe a game or tiny app")
        .accessibilityIdentifier("makeBar")
        .accessibilityActivationPoint(UnitPoint.center)
        .padding(.horizontal, Space.gutter - 4)
        .padding(.bottom, Space.s)
        .background(alignment: .bottom) {
            LinearGradient(colors: [Theme.paper.opacity(0), Theme.paper.opacity(0.92), Theme.paper],
                           startPoint: .top, endPoint: .bottom)
                .frame(height: 150)
                .ignoresSafeArea()
                .allowsHitTesting(false)
                .accessibilityHidden(true)
        }
        .task(id: reduceMotion) { await blink() }
    }

    private func placeholder(_ text: String) -> some View {
        Text(text).font(.body).lineLimit(text == "Make something" ? 2 : 1)
    }

    private func blink() async {
        caretOn = true
        while !reduceMotion && !Task.isCancelled {
            try? await Task.sleep(for: .milliseconds(560))
            caretOn.toggle()
        }
    }
}
