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
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                header
                    .padding(.bottom, Space.xl)

                SectionHeader(title: "Yours", count: yours.count)
                LazyVGrid(columns: columns, spacing: Space.xl + 2) {
                    if yours.isEmpty {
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
    var body: some View {
        HStack(alignment: .lastTextBaseline, spacing: Space.s) {
            Text(title)
                .display(24, weight: 750, width: 85, relativeTo: .title2)
                .foregroundStyle(Theme.ink)
            Spacer()
            MonoLabel(text: count == 0 ? "Nothing yet" : count == 1 ? "1 piece" : "\(count) pieces")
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
                    Text("Describe a game or tiny app…")
                        .font(.body)
                        .dynamicTypeSize(...DynamicTypeSize.xxLarge)
                        .foregroundStyle(Theme.ink2)
                        .lineLimit(1)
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
        .padding(.horizontal, Space.gutter - 4)
        .padding(.bottom, Space.s)
        .background(alignment: .bottom) {
            LinearGradient(colors: [Theme.paper.opacity(0), Theme.paper.opacity(0.92), Theme.paper],
                           startPoint: .top, endPoint: .bottom)
                .frame(height: 150)
                .ignoresSafeArea()
                .allowsHitTesting(false)
        }
        .accessibilityLabel("Make something")
        .accessibilityHint("Describe a game or tiny app")
        .accessibilityIdentifier("makeBar")
        .task(id: reduceMotion) {
            caretOn = true
            while !reduceMotion && !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(560))
                caretOn.toggle()
            }
        }
    }
}
