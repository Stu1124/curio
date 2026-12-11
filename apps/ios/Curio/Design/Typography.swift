import SwiftUI
import UIKit
import CoreText
import os

/// Bricolage Grotesque (variable: opsz 12–96, wdth 75–100, wght 200–800), bundled via UIAppFonts.
/// SwiftUI's `.weight()` doesn't reach a variable font's axes, so fonts are built from
/// UIFontDescriptor variation attributes and cached.
enum DisplayFont {
    static let familyName = "Bricolage Grotesque"
    private static let log = Logger(subsystem: "com.aristu.curio", category: "fonts")

    /// The registered PostScript name, discovered at runtime (nil if the font failed to load).
    static let postScriptName: String? = {
        let names = UIFont.fontNames(forFamilyName: familyName)
        return names.first(where: { !$0.contains("Italic") }) ?? names.first
    }()

    static var isAvailable: Bool { postScriptName != nil }

    /// Logs the loaded face once at launch so a missing font is obvious in the console.
    static func logStatus() {
        if let name = postScriptName {
            log.info("Bricolage Grotesque loaded: \(name, privacy: .public)")
        } else {
            log.error("Bricolage Grotesque NOT loaded — falling back to SF Pro")
        }
    }

    private nonisolated struct Key: Hashable { let size: CGFloat, weight: CGFloat, width: CGFloat }
    private static var cache: [Key: UIFont] = [:]

    // OpenType axis tags as integers.
    private static let wght = 0x7767_6874 // 'wght'
    private static let wdth = 0x7764_7468 // 'wdth'
    private static let opsz = 0x6F70_737A // 'opsz'

    /// - Parameters:
    ///   - weight: 200…800 (800 = ExtraBold, the cover weight)
    ///   - width: 75…100 (75 = condensed)
    static func uiFont(size: CGFloat, weight: CGFloat = 800, width: CGFloat = 86) -> UIFont {
        let key = Key(size: size.rounded(toPlaces: 1), weight: weight, width: width)
        if let f = cache[key] { return f }
        let font: UIFont
        if let name = postScriptName, let base = UIFont(name: name, size: size) {
            let axes: [Int: CGFloat] = [
                wght: weight.clamped(200, 800),
                wdth: width.clamped(75, 100),
                opsz: size.clamped(12, 96),
            ]
            let desc = base.fontDescriptor.addingAttributes([
                UIFontDescriptor.AttributeName(rawValue: kCTFontVariationAttribute as String): axes,
            ])
            font = UIFont(descriptor: desc, size: size)
        } else {
            let w: UIFont.Weight = weight >= 750 ? .heavy : weight >= 650 ? .bold : weight >= 550 ? .semibold : .medium
            font = .systemFont(ofSize: size, weight: w, width: width < 90 ? .condensed : .standard)
        }
        cache[key] = font
        return font
    }

    static func font(size: CGFloat, weight: CGFloat = 800, width: CGFloat = 86) -> Font {
        Font(uiFont(size: size, weight: weight, width: width))
    }
}

// MARK: - Type scale

/// Display type for titles, covers and big numbers. Scales with Dynamic Type relative to a text style.
struct DisplayType: ViewModifier {
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    let size: CGFloat
    var weight: CGFloat = 800
    var width: CGFloat = 86
    var relativeTo: UIFont.TextStyle = .title1
    var tracking: CGFloat = -0.02 // em

    func body(content: Content) -> some View {
        let traits = UITraitCollection(preferredContentSizeCategory: UIContentSizeCategory(dynamicTypeSize))
        let scaled = UIFontMetrics(forTextStyle: relativeTo).scaledValue(for: size, compatibleWith: traits)
        content
            .font(DisplayFont.font(size: scaled, weight: weight, width: width))
            .tracking(scaled * tracking)
    }
}

/// Small uppercase mono labels: meta, step logs, version numbers.
struct MonoType: ViewModifier {
    var size: CGFloat = 11
    var weight: Font.Weight = .medium
    /// Scales with Dynamic Type like caption text.
    @ScaledMetric(relativeTo: .caption) private var scale: CGFloat = 1

    func body(content: Content) -> some View {
        let s = size * min(scale, 1.8)
        content
            .font(.system(size: s, weight: weight, design: .monospaced))
            .textCase(.uppercase)
            .tracking(s * 0.08)
    }
}

extension View {
    /// Bricolage Grotesque display type.
    func display(_ size: CGFloat, weight: CGFloat = 800, width: CGFloat = 86, relativeTo: UIFont.TextStyle = .title1) -> some View {
        modifier(DisplayType(size: size, weight: weight, width: width, relativeTo: relativeTo))
    }

    /// SF Mono, uppercase, tracked.
    func mono(_ size: CGFloat = 11, weight: Font.Weight = .medium) -> some View {
        modifier(MonoType(size: size, weight: weight))
    }
}

// MARK: - Helpers

extension Comparable {
    nonisolated func clamped(_ lo: Self, _ hi: Self) -> Self { min(max(self, lo), hi) }
}

extension CGFloat {
    nonisolated func rounded(toPlaces p: Int) -> CGFloat {
        let m = pow(10, CGFloat(p))
        return (self * m).rounded() / m
    }
}
