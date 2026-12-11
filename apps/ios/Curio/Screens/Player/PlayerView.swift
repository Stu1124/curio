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
///
/// The chrome (capsule, error chip) lives in UIKit above the WKWebView (`PlayerSurface`):
/// SwiftUI views layered over the web view in a ZStack never received taps — WebKit took them.
struct PlayerView: View {
    @Environment(AppModel.self) private var app
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    let curioID: UUID
    let store: CurioStore
    @State private var box = RuntimeBox()
    @State private var chromeDimmed = false
    @State private var chromeTimer: Task<Void, Never>?
    @State private var dragDistance: CGFloat = 0
    @State private var edgePan = EdgePanHandler()
    @State private var errorChip: RuntimeError?

    private var curio: Curio? { app.store.curio(curioID) }
    private var runtime: CurioRuntime { box.runtime(store: store) }

    var body: some View {
        let background = curio.flatMap { $0.cover.palette.first }.flatMap { UIColor.parseHex($0) }.map { UIColor(hex: $0) } ?? .black
        PlayerSurface(
            runtime: runtime,
            isLoaded: runtime.isLoaded, // read here so body observes it
            background: background,
            capsuleTop: capsuleTop,
            capsule: AnyView(capsule),
            chip: chip
        )
        .ignoresSafeArea()
        .scaleEffect(1 - min(dragDistance, 160) / 160 * 0.06, anchor: .bottom)
        .offset(y: min(dragDistance, 160) * 0.35)
        .statusBarHidden(true)
        .persistentSystemOverlays(.hidden)
        .defersSystemGestures(on: .all)
        .interactiveDismissDisabled(true)
        .toastHost(app.toasts, isActive: app.router.activeScope == .player)
        .sheet(item: app.router.sheetBinding(for: .player), onDismiss: { app.router.sheetDidDismiss() }) { sheet in
            SheetHost(sheet: sheet)
        }
        .onChange(of: visibleLanded?.id) { _, id in
            guard let id else { return }
            // The slip stays a few seconds, long enough to reach Undo.
            Task {
                try? await Task.sleep(for: .seconds(6))
                if app.landedTake?.id == id { app.landedTake = nil }
            }
        }
        .onAppear(perform: start)
        .onDisappear {
            chromeTimer?.cancel()
            edgePan.uninstall()
        }
        .onChange(of: curio?.currentTake) { _, take in
            // A new or restored take: reload (the runtime keeps the paused state if a sheet is up).
            errorChip = nil
            if let take {
                runtime.load(curioID, take: take)
                scheduleThumbnail(for: take)
            }
        }
        .onChange(of: app.router.sheet) { _, sheet in
            if sheet == nil && scenePhase == .active {
                runtime.resume()
                if let take = curio?.currentTake { scheduleThumbnail(for: take) }
            } else {
                runtime.pause()
            }
        }
        .onChange(of: scenePhase) { _, phase in
            phase == .active && app.router.sheet == nil ? runtime.resume() : runtime.pause()
        }
        .onChange(of: runtime.lastError) { _, err in
            if let err { errorChip = err }
        }
        .onChange(of: app.store.curio(curioID) == nil) { _, gone in
            if gone { app.router.closePlayer() }
        }
    }

    // MARK: Chrome

    /// A take that just landed here, once the Change sheet is out of the way.
    private var visibleLanded: AppModel.LandedTake? {
        guard app.router.sheet == nil, let landed = app.landedTake, landed.curioID == curioID else { return nil }
        return landed
    }

    /// The bottom slip: a landed take (with Undo) wins over the error chip.
    private var chip: AnyView? {
        if let landed = visibleLanded {
            return AnyView(LandedSlip(landed: landed, onUndo: landed.previous.map { prev in
                {
                    app.landedTake = nil
                    app.restoreTake(prev, of: curioID)
                    app.toasts.show("Back to the last one", label: "TAKE \(prev)")
                }
            }, onDismiss: { app.landedTake = nil }))
        }
        if let err = errorChip {
            return AnyView(ErrorChip(onFix: {
                // One tap: the sheet opens already working on the fix (Stop is right there).
                app.router.presentChange(for: curioID, prefill: err.fixInstruction, autoSend: true)
            }, onDismiss: {
                errorChip = nil
            }))
        }
        return nil
    }

    /// The status bar is hidden, so the band beside the Dynamic Island is free: games keep their
    /// HUD below the safe-area top, and the capsule sits in that band instead of on the HUD.
    private var capsuleTop: CGFloat {
        let top = UIApplication.shared.keyWindowSafeArea.top
        return top >= 44 ? max(6, (top - 36) / 2 - 2) : 8
    }

    private var capsule: some View {
        HStack(spacing: 0) {
            capsuleButton("xmark", label: "Close", id: "player.close") { close() }
            Rectangle().fill(Color.white.opacity(0.18)).frame(width: 1, height: 18)
            capsuleButton("pencil", label: "Change", id: "player.change") {
                app.router.presentChange(for: curioID)
            }
        }
        // Ink with a light hairline and a soft shadow: reads on pale games (the ink) and on dark
        // ones (the hairline + shadow), and still shows at the dimmed 45%.
        .background(Color(hex: 0x17150F, opacity: 0.8), in: Capsule())
        .overlay(Capsule().strokeBorder(Color(hex: 0xFBF8F2, opacity: 0.22), lineWidth: 1).allowsHitTesting(false))
        .shadow(color: .black.opacity(0.28), radius: 6, y: 2)
        .padding(8) // room for the shadow inside the hosting view
        .opacity(chromeDimmed ? 0.45 : 1)
        .animation(.easeInOut(duration: reduceMotion ? 0 : 0.5), value: chromeDimmed)
    }

    private func capsuleButton(_ symbol: String, label: String, id: String, action: @escaping () -> Void) -> some View {
        Button {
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
            guard let window = runtime.webView.window else { return }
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
        runtime.pause()
        Haptics.tap()
        app.router.closePlayer()
    }

    /// Captures the take's thumbnail once the game has drawn. A flat frame (the web view hadn't
    /// painted yet, e.g. right after the zoom transition) is not kept; it tries again a little later.
    private func scheduleThumbnail(for take: Int) {
        Task {
            for delay in [2.2, 2.0, 3.0] {
                try? await Task.sleep(for: .seconds(delay))
                guard let curio = app.store.curio(curioID), curio.currentTake == take,
                      curio.current?.hasThumb == false else { return }
                guard runtime.isLoaded, !runtime.isPaused, let image = await runtime.snapshot() else { continue }
                if CurioRuntime.isBlank(image) { continue }
                app.store.saveThumbnail(image, for: curioID, take: take)
                return
            }
        }
    }
}

/// Creates the player's runtime (a whole WKWebView) once, on first use.
@MainActor
final class RuntimeBox {
    private var runtime: CurioRuntime?

    func runtime(store: CurioStore) -> CurioRuntime {
        if let runtime { return runtime }
        let made = CurioRuntime(resolve: { host, path in
            guard path == "/" || path == "/index.html", let id = UUID(uuidString: host),
                  let data = try? store.currentHTML(for: id) else { return nil }
            return CurioSchemeHandler.Resource(data: data)
        }, safeArea: UIApplication.shared.keyWindowSafeArea)
        runtime = made
        return made
    }
}

// MARK: - UIKit surface

/// The web view with the chrome in front of it, as UIKit siblings sized to their content.
/// (A full-screen pass-through overlay would also work, but content-sized views can't
/// accidentally swallow game touches.)
struct PlayerSurface: UIViewRepresentable {
    let runtime: CurioRuntime
    let isLoaded: Bool
    let background: UIColor
    let capsuleTop: CGFloat
    let capsule: AnyView
    let chip: AnyView?

    final class Coordinator {
        let capsuleHost = UIHostingController(rootView: AnyView(EmptyView()))
        let chipHost = UIHostingController(rootView: AnyView(EmptyView()))
    }

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeUIView(context: Context) -> PlayerContainerView {
        let c = context.coordinator
        for host in [c.capsuleHost, c.chipHost] {
            host.view.backgroundColor = .clear
            host.safeAreaRegions = []
            host.sizingOptions = [.intrinsicContentSize]
        }
        return PlayerContainerView(webView: runtime.webView, capsule: c.capsuleHost.view, chip: c.chipHost.view)
    }

    func updateUIView(_ view: PlayerContainerView, context: Context) {
        let c = context.coordinator
        c.capsuleHost.rootView = capsule
        c.chipHost.rootView = chip ?? AnyView(EmptyView())
        view.backgroundColor = background
        view.capsuleTop = capsuleTop
        view.showsChip = chip != nil
        view.webLoaded = isLoaded
        view.setNeedsLayout()
    }
}

final class PlayerContainerView: UIView {
    let webView: UIView
    let capsule: UIView
    let chip: UIView
    var capsuleTop: CGFloat = 8
    var showsChip = false {
        didSet {
            guard showsChip != oldValue else { return }
            UIView.animate(withDuration: 0.25) { self.chip.alpha = self.showsChip ? 1 : 0 }
        }
    }
    var webLoaded = false {
        didSet {
            guard webLoaded != oldValue else { return }
            UIView.animate(withDuration: 0.25) { self.webView.alpha = self.webLoaded ? 1 : 0 }
        }
    }

    init(webView: UIView, capsule: UIView, chip: UIView) {
        self.webView = webView
        self.capsule = capsule
        self.chip = chip
        super.init(frame: .zero)
        webView.alpha = 0
        chip.alpha = 0
        addSubview(webView)
        addSubview(capsule)
        addSubview(chip)
        webView.accessibilityIdentifier = "player.web"
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override func layoutSubviews() {
        super.layoutSubviews()
        webView.frame = bounds
        let capSize = capsule.sizeThatFits(CGSize(width: bounds.width, height: 100))
        // The capsule view carries 8pt of padding for its shadow.
        capsule.frame = CGRect(x: Space.l - 8, y: capsuleTop - 8, width: capSize.width, height: capSize.height)
        let chipSize = chip.sizeThatFits(CGSize(width: bounds.width - 40, height: 100))
        chip.frame = CGRect(x: (bounds.width - chipSize.width) / 2,
                            y: bounds.height - safeAreaInsets.bottom - Space.l - chipSize.height,
                            width: chipSize.width, height: chipSize.height)
        chip.isHidden = !showsChip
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
        .fixedSize()
    }
}

/// "TAKE 4 · Made the ball faster · Undo" — the take that just landed, over the game.
private struct LandedSlip: View {
    let landed: AppModel.LandedTake
    let onUndo: (() -> Void)?
    let onDismiss: () -> Void

    var body: some View {
        HStack(spacing: 0) {
            HStack(spacing: Space.s) {
                Text("Take \(landed.take)")
                    .mono(10.5, weight: .semibold)
                    .foregroundStyle(Color(hex: 0xFBF8F2, opacity: 0.6))
                Text(landed.summary)
                    .font(.system(size: 14, weight: .medium))
                    .foregroundStyle(Color(hex: 0xFBF8F2))
                    .lineLimit(1)
            }
            .padding(.leading, Space.l)
            .padding(.trailing, Space.s)
            .frame(height: 42)
            .contentShape(Rectangle())
            .onTapGesture(perform: onDismiss)
            if let onUndo {
                Rectangle().fill(Color.white.opacity(0.16)).frame(width: 1, height: 18)
                Button(action: onUndo) {
                    Text("Undo")
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundStyle(Theme.signal)
                        .padding(.horizontal, Space.l)
                        .frame(height: 42)
                        .contentShape(Rectangle())
                }
                .buttonStyle(PressStyle())
                .accessibilityIdentifier("player.undo")
            }
        }
        .background(Color(hex: 0x17150F, opacity: 0.9), in: Capsule())
        .overlay(Capsule().strokeBorder(Color(hex: 0xFBF8F2, opacity: 0.18), lineWidth: 1).allowsHitTesting(false))
        .shadow(color: .black.opacity(0.25), radius: 10, y: 4)
        .frame(maxWidth: 340)
        .fixedSize(horizontal: false, vertical: true)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("player.landed")
    }
}

/// A window-level pan that only begins near the top edge, never cancels the game's touches,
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
