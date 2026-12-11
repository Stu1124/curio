import SwiftUI
import UIKit

/// Full-screen player. Edge to edge, no system chrome, game owns the screen.
///
/// - ✕ / ✎ capsule top-left fades to 30% after 2.5s (still tappable).
/// - Swipe down from the top edge (≥ 60pt) closes. The zoom transition's own interactive
///   dismiss is disabled so games keep vertical swipes.
/// - Pauses (`hostkit.onPause`) while a sheet is up or the app is in the background.
/// - Reloads when the curio's current take changes (Change sheet restores/creates takes).
/// - Captures a thumbnail for the current take after ~2s of play if it has none.
struct PlayerView: View {
    @Environment(AppModel.self) private var app
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    let curioID: UUID
    @State private var runtime: CurioRuntime
    @State private var chromeDimmed = false
    @State private var chromeTimer: Task<Void, Never>?
    @State private var dragDistance: CGFloat = 0
    @State private var edgePan = EdgePanHandler()
    @State private var errorChip: RuntimeError?

    init(curioID: UUID, store: CurioStore) {
        self.curioID = curioID
        let insets = UIApplication.shared.keyWindowSafeArea
        _runtime = State(initialValue: CurioRuntime(resolve: { host, path in
            guard path == "/" || path == "/index.html", let id = UUID(uuidString: host),
                  let data = try? store.currentHTML(for: id) else { return nil }
            return CurioSchemeHandler.Resource(data: data)
        }, safeArea: insets))
    }

    private var curio: Curio? { app.store.curio(curioID) }

    var body: some View {
        let background = curio.flatMap { $0.cover.palette.first }.flatMap { Color(hexString: $0) } ?? .black
        ZStack(alignment: .topLeading) {
            background.ignoresSafeArea()
            CurioWebView(runtime: runtime)
                .ignoresSafeArea()
                .opacity(runtime.isLoaded ? 1 : 0)
                .animation(.easeOut(duration: 0.25), value: runtime.isLoaded)
                .accessibilityIdentifier("player.web")

            // The status bar is hidden, so the band beside the Dynamic Island is free: games keep
            // their HUD below the safe-area top, and the capsule sits above it instead of on it.
            controls
                .padding(.leading, Space.l)
                .padding(.top, capsuleTop)
                .ignoresSafeArea()

            if let errorChip {
                VStack {
                    Spacer()
                    ErrorChip(onFix: {
                        app.router.presentChange(for: curioID, prefill: errorChip.fixInstruction)
                    }, onDismiss: {
                        withAnimation(Motion.spring) { self.errorChip = nil }
                    })
                    .padding(.bottom, Space.l)
                }
                .frame(maxWidth: .infinity)
                .transition(.move(edge: .bottom).combined(with: .opacity))
            }
        }
        .scaleEffect(1 - min(dragDistance, 160) / 160 * 0.06, anchor: .bottom)
        .offset(y: min(dragDistance, 160) * 0.35)
        .statusBarHidden(true)
        .persistentSystemOverlays(ProcessInfo.processInfo.arguments.contains("-noDefer") ? .automatic : .hidden)
        .defersSystemGestures(on: ProcessInfo.processInfo.arguments.contains("-noDefer") ? [] : .all)
        .interactiveDismissDisabled(true)
        .toastHost(app.toasts, isActive: app.router.activeScope == .player)
        .sheet(item: app.router.sheetBinding(for: .player)) { sheet in
            SheetHost(sheet: sheet)
        }
        .onAppear(perform: start)
        .onDisappear {
            chromeTimer?.cancel()
            edgePan.uninstall()
        }
        .onChange(of: curio?.currentTake) { _, take in
            if let take { runtime.load(curioID, take: take) }
            errorChip = nil
        }
        .onChange(of: app.router.sheet) { _, sheet in
            sheet == nil && scenePhase == .active ? runtime.resume() : runtime.pause()
        }
        .onChange(of: scenePhase) { _, phase in
            phase == .active && app.router.sheet == nil ? runtime.resume() : runtime.pause()
        }
        .onChange(of: runtime.lastError) { _, err in
            guard let err else { return }
            withAnimation(Motion.spring) { errorChip = err }
        }
        .onChange(of: app.store.curio(curioID) == nil) { _, gone in
            if gone { app.router.closePlayer() }
        }
    }

    // MARK: Chrome

    /// Centres the 36pt capsule in the top safe-area band (island row); falls back to 8pt.
    private var capsuleTop: CGFloat {
        let top = UIApplication.shared.keyWindowSafeArea.top
        return top + 4 // EXPERIMENT
        // return top >= 44 ? max(6, (top - 36) / 2 - 2) : 8
    }

    private var controls: some View {
        HStack(spacing: 0) {
            capsuleButton("xmark", label: "Close", id: "player.close") { close() }
            Rectangle().fill(Theme.paper.opacity(0.18)).frame(width: 1, height: 18)
            capsuleButton("pencil", label: "Change", id: "player.change") {
                app.router.presentChange(for: curioID)
            }
        }
        .background(Color(hex: 0x17150F, opacity: 0.62), in: Capsule())
        .overlay(Capsule().strokeBorder(.white.opacity(0.08), lineWidth: 1))
        .opacity(chromeDimmed ? 0.3 : 1)
        .animation(.easeInOut(duration: reduceMotion ? 0 : 0.5), value: chromeDimmed)
    }

    private func capsuleButton(_ symbol: String, label: String, id: String, action: @escaping () -> Void) -> some View {
        Button {
            NSLog("CURIO-CAPSULE tap \(id)")
            wakeChrome()
            action()
        } label: {
            Image(systemName: symbol)
                .font(.system(size: 14, weight: .bold))
                .foregroundStyle(Color(hex: 0xFBF8F2))
                .frame(width: 44, height: 36)
                .contentShape(Rectangle())
        }
        .buttonStyle(PressStyle(scale: 0.88))
        .accessibilityLabel(label)
        .accessibilityIdentifier(id)
    }

    private func wakeChrome() {
        chromeDimmed = false
        chromeTimer?.cancel()
        chromeTimer = Task {
            try? await Task.sleep(for: .seconds(2.5))
            guard !Task.isCancelled else { return }
            chromeDimmed = true
        }
    }

    // MARK: Lifecycle

    private func start() {
        guard let curio else { return }
        runtime.load(curioID, take: curio.currentTake)
        runtime.updateSafeArea(UIApplication.shared.keyWindowSafeArea)
        wakeChrome()
        // Attached to the window, not the web view: once a game calls preventDefault() on touches,
        // WebKit's deferring recognizers block native gestures attached inside the web view.
        Task {
            try? await Task.sleep(for: .milliseconds(100))
            guard let window = runtime.webView.window, !ProcessInfo.processInfo.arguments.contains("-noEdgePan") else { return }
            edgePan.install(on: window,
                            canBegin: { app.router.sheet == nil && app.router.playing == curioID },
                            onChange: { dragDistance = max(0, $0) },
                            onEnd: { distance in
                                if distance >= 60 { close() } else { withAnimation(Motion.spring) { dragDistance = 0 } }
                            })
        }
        scheduleThumbnail(for: curio.currentTake)
    }

    private func close() {
        NSLog("CURIO-CAPSULE close() playing=\(String(describing: app.router.playing))")
        runtime.pause()
        Haptics.tap()
        app.router.closePlayer()
    }

    private func scheduleThumbnail(for take: Int) {
        Task {
            try? await Task.sleep(for: .seconds(2.2))
            guard let curio = app.store.curio(curioID), curio.currentTake == take,
                  curio.current?.hasThumb == false, runtime.isLoaded, !runtime.isPaused,
                  let image = await runtime.snapshot() else { return }
            app.store.saveThumbnail(image, for: curioID, take: take)
        }
    }
}

/// "Something broke · Fix it"
private struct ErrorChip: View {
    let onFix: () -> Void
    let onDismiss: () -> Void

    var body: some View {
        HStack(spacing: 0) {
            Button(action: onFix) {
                HStack(spacing: Space.s) {
                    Circle().fill(Theme.signal).frame(width: 7, height: 7)
                    Text("Something broke")
                        .foregroundStyle(Color(hex: 0xFBF8F2, opacity: 0.7))
                    Text("·").foregroundStyle(Color(hex: 0xFBF8F2, opacity: 0.4))
                    Text("Fix it").fontWeight(.semibold)
                        .foregroundStyle(Color(hex: 0xFBF8F2))
                }
                .font(.system(size: 14, weight: .medium))
                .padding(.leading, Space.l)
                .padding(.trailing, Space.s)
                .frame(height: 40)
            }
            .accessibilityIdentifier("player.fixIt")
            Button(action: onDismiss) {
                Image(systemName: "xmark")
                    .font(.system(size: 11, weight: .bold))
                    .foregroundStyle(Color(hex: 0xFBF8F2, opacity: 0.55))
                    .frame(width: 36, height: 40)
            }
            .accessibilityLabel("Dismiss")
        }
        .background(Color(hex: 0x17150F, opacity: 0.86), in: Capsule())
        .buttonStyle(PressStyle())
    }
}

/// A pan on the web view that only begins near the top edge, never cancels the game's touches,
/// and reports how far down it has been dragged.
@MainActor
final class EdgePanHandler: NSObject, UIGestureRecognizerDelegate {
    private var canBegin: (() -> Bool)?
    private var onChange: ((CGFloat) -> Void)?
    private var onEnd: ((CGFloat) -> Void)?
    private weak var recognizer: UIPanGestureRecognizer?
    /// How far below the safe-area top inset a drag may start.
    var edgeRegion: CGFloat = 28

    func install(on view: UIView, canBegin: @escaping () -> Bool,
                 onChange: @escaping (CGFloat) -> Void, onEnd: @escaping (CGFloat) -> Void) {
        self.canBegin = canBegin
        self.onChange = onChange
        self.onEnd = onEnd
        guard recognizer == nil else { return }
        let pan = UIPanGestureRecognizer(target: self, action: #selector(handle(_:)))
        pan.cancelsTouchesInView = false
        pan.delaysTouchesBegan = false
        pan.delaysTouchesEnded = false
        pan.delegate = self
        view.addGestureRecognizer(pan)
        recognizer = pan
    }

    func uninstall() {
        if let recognizer { recognizer.view?.removeGestureRecognizer(recognizer) }
        recognizer = nil
    }

    @objc private func handle(_ pan: UIPanGestureRecognizer) {
        let dy = pan.translation(in: pan.view).y
        switch pan.state {
        case .changed: onChange?(dy)
        case .ended: onEnd?(dy + max(0, pan.velocity(in: pan.view).y) * 0.08)
        case .cancelled, .failed: onEnd?(0)
        default: break
        }
    }

    func gestureRecognizerShouldBegin(_ g: UIGestureRecognizer) -> Bool {
        guard let pan = g as? UIPanGestureRecognizer, let view = pan.view, canBegin?() ?? true else { return false }
        // Where the touch started = where it is now minus how far it has moved.
        let t = pan.translation(in: view)
        let startY = pan.location(in: view).y - t.y
        return startY <= view.safeAreaInsets.top + edgeRegion && t.y > 0 && t.y >= abs(t.x)
    }

    func gestureRecognizer(_ g: UIGestureRecognizer, shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer) -> Bool {
        true
    }
}

extension UIApplication {
    var keyWindowSafeArea: UIEdgeInsets {
        connectedScenes.compactMap { ($0 as? UIWindowScene)?.keyWindow }.first?.safeAreaInsets ?? .zero
    }
}
