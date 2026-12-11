import SwiftUI
import UIKit

// MARK: - Pill button

enum PillStyle { case primary, secondary, quiet }

/// Full-pill button. `primary` is vermilion (Make, Play, Subscribe); `secondary` is an ink outline.
struct PillButton: View {
    let title: String
    var systemImage: String? = nil
    var style: PillStyle = .primary
    var large = false
    var isLoading = false
    let action: () -> Void

    @Environment(\.isEnabled) private var isEnabled

    var body: some View {
        Button(action: action) {
            HStack(spacing: Space.s) {
                if isLoading {
                    ProgressView().tint(foreground)
                } else if let systemImage {
                    Image(systemName: systemImage).font(.system(size: large ? 17 : 15, weight: .semibold))
                }
                Text(title)
                    .font(.system(size: large ? 17 : 15, weight: .semibold))
                    .lineLimit(1)
            }
            .foregroundStyle(foreground)
            .padding(.horizontal, large ? Space.xl : Space.l + 2)
            .frame(minHeight: large ? 56 : 44)
            .frame(maxWidth: large ? .infinity : nil)
            .background(background, in: Capsule())
            .overlay {
                if style == .secondary { Capsule().strokeBorder(Theme.ink.opacity(0.85), lineWidth: 1.5) }
            }
            .contentShape(Capsule())
        }
        .buttonStyle(PressStyle())
        .opacity(isEnabled ? 1 : 0.4)
    }

    private var foreground: Color {
        switch style {
        case .primary: Theme.onSignal
        case .secondary, .quiet: Theme.ink
        }
    }

    private var background: Color {
        switch style {
        case .primary: Theme.signal
        case .secondary: .clear
        case .quiet: Theme.well
        }
    }
}

/// A physical press: shrink a touch, spring back.
struct PressStyle: ButtonStyle {
    var scale: CGFloat = 0.96
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed ? scale : 1)
            .animation(Motion.snappy, value: configuration.isPressed)
    }
}

// MARK: - Mono label

/// "GAME · TAKE 3" style meta.
struct MonoLabel: View {
    let text: String
    var color: Color = Theme.ink2
    var size: CGFloat = 10.5
    var body: some View {
        Text(text).mono(size).foregroundStyle(color).lineLimit(1)
    }
}

// MARK: - Round icon button

/// A quiet circular icon button used in chrome (settings, close).
struct RoundIconButton: View {
    let systemImage: String
    var label: String
    var size: CGFloat = 40
    let action: () -> Void
    var body: some View {
        Button(action: action) {
            Image(systemName: systemImage)
                .font(.system(size: size * 0.4, weight: .semibold))
                .foregroundStyle(Theme.ink)
                .frame(width: size, height: size)
                .background(Theme.card, in: Circle())
                .overlay(Circle().strokeBorder(Theme.hairline, lineWidth: 1))
                .contentShape(Circle())
        }
        .buttonStyle(PressStyle(scale: 0.9))
        .accessibilityLabel(label)
    }
}

// MARK: - Paper

/// Warm paper ground with a barely-there grain.
struct PaperBackground: View {
    var body: some View {
        Theme.paper
            .overlay {
                Image(uiImage: Grain.tile)
                    .resizable(resizingMode: .tile)
                    .opacity(0.35)
                    .blendMode(.overlay)
                    .allowsHitTesting(false)
            }
            .ignoresSafeArea()
    }
}

/// Procedural print grain: a tile of black and white specks with random alpha.
enum Grain {
    static let tile: UIImage = make(size: 192, seed: 0x5EED)

    static func make(size: Int, seed: UInt64) -> UIImage {
        var state = seed
        func next() -> UInt64 { // SplitMix64, same as covers
            state &+= 0x9E37_79B9_7F4A_7C15
            var z = state
            z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
            z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
            return z ^ (z >> 31)
        }
        var pixels = [UInt8](repeating: 0, count: size * size * 4)
        for i in 0..<(size * size) {
            let r = next()
            let a = UInt8((r >> 8) & 0xFF) / 3 // 0…85
            let v: UInt8 = (r & 1) == 0 ? 0 : 255
            // premultiplied RGBA
            let pv = UInt8((Int(v) * Int(a)) / 255)
            pixels[i * 4 + 0] = pv
            pixels[i * 4 + 1] = pv
            pixels[i * 4 + 2] = pv
            pixels[i * 4 + 3] = a
        }
        let cs = CGColorSpaceCreateDeviceRGB()
        let image = pixels.withUnsafeMutableBytes { buf -> CGImage? in
            guard let ctx = CGContext(data: buf.baseAddress, width: size, height: size, bitsPerComponent: 8,
                                      bytesPerRow: size * 4, space: cs,
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
            return ctx.makeImage()
        }
        guard let image else { return UIImage() }
        return UIImage(cgImage: image, scale: 2, orientation: .up)
    }
}

// MARK: - Haptics

/// Haptics for the app chrome and for `hostkit.haptic(kind)`.
enum Haptics {
    static func play(_ kind: String) {
        switch kind {
        case "light": UIImpactFeedbackGenerator(style: .light).impactOccurred()
        case "medium": UIImpactFeedbackGenerator(style: .medium).impactOccurred()
        case "heavy": UIImpactFeedbackGenerator(style: .heavy).impactOccurred()
        case "soft": UIImpactFeedbackGenerator(style: .soft).impactOccurred()
        case "rigid": UIImpactFeedbackGenerator(style: .rigid).impactOccurred()
        case "success": UINotificationFeedbackGenerator().notificationOccurred(.success)
        case "warning": UINotificationFeedbackGenerator().notificationOccurred(.warning)
        case "error": UINotificationFeedbackGenerator().notificationOccurred(.error)
        case "selection": UISelectionFeedbackGenerator().selectionChanged()
        default: break
        }
    }

    static func make() { play("medium") }
    static func start() { play("soft") }
    static func done() { play("success") }
    static func restore() { play("rigid") }
    static func tap() { play("selection") }
}

// MARK: - Toast

struct Toast: Equatable, Identifiable {
    let id = UUID()
    var label: String?   // mono prefix, e.g. "TAKE 4"
    var text: String
    var isError = false
    /// Shows a small spinner (e.g. "Making a link…").
    var isBusy = false
}

@Observable
final class ToastCenter {
    private(set) var current: Toast?
    private var dismissTask: Task<Void, Never>?

    func show(_ text: String, label: String? = nil, isError: Bool = false, isBusy: Bool = false, duration: Duration = .seconds(2.8)) {
        let toast = Toast(label: label, text: text, isError: isError, isBusy: isBusy)
        withAnimation(Motion.spring) { current = toast }
        dismissTask?.cancel()
        dismissTask = Task { [weak self] in
            try? await Task.sleep(for: duration)
            guard !Task.isCancelled else { return }
            withAnimation(Motion.spring) { if self?.current?.id == toast.id { self?.current = nil } }
        }
    }

    func dismiss() {
        withAnimation(Motion.spring) { current = nil }
    }
}

/// An ink slip that drops in from the top.
struct ToastView: View {
    let toast: Toast
    var body: some View {
        HStack(spacing: Space.s) {
            if toast.isBusy {
                ProgressView().controlSize(.small).tint(Theme.paper)
            }
            if let label = toast.label {
                Text(label).mono(10.5, weight: .semibold)
                    .foregroundStyle(toast.isError ? Theme.signal : Theme.paper.opacity(0.6))
            }
            Text(toast.text)
                .font(.system(size: 15, weight: .medium))
                .foregroundStyle(Theme.paper)
                .lineLimit(2)
        }
        .padding(.horizontal, Space.l)
        .padding(.vertical, Space.m)
        .background(Theme.ink, in: Capsule())
        .shadow(color: .black.opacity(0.18), radius: 14, y: 6)
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("toast")
    }
}

struct ToastHost: ViewModifier {
    let center: ToastCenter
    var isActive = true
    func body(content: Content) -> some View {
        content.overlay(alignment: .top) {
            if isActive, let toast = center.current {
                ToastView(toast: toast)
                    .padding(.top, Space.s)
                    .padding(.horizontal, Space.gutter)
                    .transition(.move(edge: .top).combined(with: .opacity))
                    .onTapGesture { center.dismiss() }
                    .id(toast.id)
            }
        }
    }
}

extension View {
    func toastHost(_ center: ToastCenter, isActive: Bool = true) -> some View {
        modifier(ToastHost(center: center, isActive: isActive))
    }
}
