import SwiftUI
import UIKit

@main
struct CurioApp: App {
    @State private var app = AppModel()
    @Environment(\.scenePhase) private var scenePhase

    var body: some Scene {
        WindowGroup {
            Group {
                #if DEBUG
                if let mode = LaunchOptions.current.runtimeProbe {
                    RuntimeProbeView(mode: mode)
                } else if LaunchOptions.current.coverLab {
                    CoverLabView()
                } else {
                    RootView()
                }
                #else
                RootView()
                #endif
            }
            .environment(app)
            .tint(Theme.ink)
            .task { await app.start() }
            .onAppear { WindowAppearance.apply(app.settings.appearance) }
            .onChange(of: app.settings.appearance) { _, a in WindowAppearance.apply(a) }
        }
        .onChange(of: scenePhase) { _, phase in
            if phase == .active { app.didBecomeActive() }
        }
    }
}

/// Applies Auto/Light/Dark to every window, so sheets and full-screen covers follow too.
enum WindowAppearance {
    static func apply(_ appearance: Appearance) {
        let style: UIUserInterfaceStyle = switch appearance {
        case .auto: .unspecified
        case .light: .light
        case .dark: .dark
        }
        for scene in UIApplication.shared.connectedScenes {
            for window in (scene as? UIWindowScene)?.windows ?? [] {
                window.overrideUserInterfaceStyle = style
            }
        }
    }
}

/// Shelf + every presentation hung off it.
struct RootView: View {
    @Environment(AppModel.self) private var app
    @Namespace private var zoom
    @State private var renameText = ""

    private struct PlayingID: Identifiable { let id: UUID }

    var body: some View {
        @Bindable var router = app.router
        @Bindable var settings = app.settings
        ShelfView(zoom: zoom)
            .toastHost(app.toasts, isActive: router.activeScope == .root && router.sheet == nil)
            .sheet(item: router.sheetBinding(for: .root)) { sheet in
                SheetHost(sheet: sheet)
            }
            .fullScreenCover(item: Binding(
                get: { router.playing.map(PlayingID.init) },
                set: { router.playing = $0?.id }
            )) { playing in
                if ProcessInfo.processInfo.arguments.contains("-noZoom") {
                    PlayerView(curioID: playing.id, store: app.store)
                } else {
                    PlayerView(curioID: playing.id, store: app.store)
                        .navigationTransition(.zoom(sourceID: playing.id, in: zoom))
                }
            }
            // PHASE2: real onboarding (3 poster pages). The flag and this hook stay.
            .fullScreenCover(isPresented: Binding(get: { !settings.hasOnboarded }, set: { settings.hasOnboarded = !$0 })) {
                OnboardingView()
            }
            .alert("Rename", isPresented: Binding(get: { router.renaming != nil }, set: { if !$0 { router.renaming = nil } })) {
                TextField("Title", text: $renameText)
                Button("Save") {
                    if let id = router.renaming { app.rename(id, to: renameText) }
                    router.renaming = nil
                }
                Button("Cancel", role: .cancel) { router.renaming = nil }
            }
            .onChange(of: router.renaming) { _, id in
                renameText = id.flatMap { app.store.curio($0)?.title } ?? ""
            }
            .confirmationDialog(
                deleteTitle,
                isPresented: Binding(get: { router.confirmingDelete != nil }, set: { if !$0 { router.confirmingDelete = nil } }),
                titleVisibility: .visible
            ) {
                Button("Delete", role: .destructive) {
                    if let id = router.confirmingDelete { app.delete(id) }
                    router.confirmingDelete = nil
                }
            } message: {
                Text("Its takes and saved progress go too.")
            }
            .sheet(item: Binding(
                get: { router.exportURL.map(ExportItem.init) },
                set: { router.exportURL = $0?.url }
            )) { item in
                ShareSheet(items: [item.url]).presentationDetents([.medium, .large]).ignoresSafeArea()
            }
    }

    private var deleteTitle: String {
        let title = app.router.confirmingDelete.flatMap { app.store.curio($0)?.title } ?? "this"
        return "Delete \(title)?"
    }
}

private struct ExportItem: Identifiable {
    let url: URL
    var id: String { url.path }
}
