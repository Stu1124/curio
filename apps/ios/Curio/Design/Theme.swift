import SwiftUI
import UIKit

// MARK: - Colors

/// Brand tokens. Only covers bring colour; the chrome is paper, ink and one vermilion signal.
enum Theme {
    /// Ground: warm paper / deep ink.
    static let paper = Color(light: 0xF3EFE6, dark: 0x121110)
    /// Cards, slips and sheets sit on a slightly lighter paper.
    static let card = Color(light: 0xFBF8F2, dark: 0x1C1A18)
    /// A raised card inside a card (rows, fields).
    static let well = Color(light: 0xEDE8DD, dark: 0x262320)
    /// Primary text.
    static let ink = Color(light: 0x17150F, dark: 0xF1ECE2)
    /// Secondary text: ink at 55%.
    static let ink2 = Color(light: 0x17150F, dark: 0xF1ECE2, opacity: 0.55)
    /// Tertiary text / disabled: ink at 32%.
    static let ink3 = Color(light: 0x17150F, dark: 0xF1ECE2, opacity: 0.32)
    /// Hairlines: ink at 10%.
    static let hairline = Color(light: 0x17150F, dark: 0xF1ECE2, opacity: 0.10)
    /// The one signal colour: primary actions and live states.
    static let signal = Color(hex: 0xFF4D1C)
    /// Text on signal.
    static let onSignal = Color(hex: 0xFFF8F0)

    static let uiPaper = UIColor(light: 0xF3EFE6, dark: 0x121110)
}

// MARK: - Layout

enum Space {
    static let xxs: CGFloat = 2
    static let xs: CGFloat = 4
    static let s: CGFloat = 8
    static let m: CGFloat = 12
    static let l: CGFloat = 16
    static let xl: CGFloat = 24
    static let xxl: CGFloat = 32
    /// Screen side gutter.
    static let gutter: CGFloat = 20
}

enum Radius {
    static let cover: CGFloat = 18
    static let card: CGFloat = 16
    static let row: CGFloat = 12
}

enum Motion {
    /// The house spring: physical, settles quickly.
    static let spring = Animation.spring(response: 0.4, dampingFraction: 0.8)
    static let snappy = Animation.spring(response: 0.28, dampingFraction: 0.82)
    static let gentle = Animation.spring(response: 0.6, dampingFraction: 0.9)
}

// MARK: - Color helpers

extension Color {
    init(hex: UInt32, opacity: Double = 1) {
        self.init(.sRGB,
                  red: Double((hex >> 16) & 0xFF) / 255,
                  green: Double((hex >> 8) & 0xFF) / 255,
                  blue: Double(hex & 0xFF) / 255,
                  opacity: opacity)
    }

    init(light: UInt32, dark: UInt32, opacity: CGFloat = 1) {
        self.init(uiColor: UIColor(light: light, dark: dark, opacity: opacity))
    }

    /// Parses "#rgb" / "#rrggbb". Returns nil for anything else.
    init?(hexString: String) {
        guard let v = UIColor.parseHex(hexString) else { return nil }
        self.init(hex: v)
    }
}

extension UIColor {
    nonisolated convenience init(hex: UInt32, opacity: CGFloat = 1) {
        self.init(red: CGFloat((hex >> 16) & 0xFF) / 255,
                  green: CGFloat((hex >> 8) & 0xFF) / 255,
                  blue: CGFloat(hex & 0xFF) / 255,
                  alpha: opacity)
    }

    /// The provider runs wherever UIKit/SwiftUI resolve colours — including SwiftUI's async
    /// render thread for animating views — so it must not be main-actor isolated.
    nonisolated convenience init(light: UInt32, dark: UInt32, opacity: CGFloat = 1) {
        self.init { @Sendable traits in
            UIColor(hex: traits.userInterfaceStyle == .dark ? dark : light, opacity: opacity)
        }
    }

    static func parseHex(_ string: String) -> UInt32? {
        var s = string.trimmingCharacters(in: .whitespaces).lowercased()
        if s.hasPrefix("#") { s.removeFirst() }
        if s.count == 3 { s = s.map { "\($0)\($0)" }.joined() }
        guard s.count == 6, let v = UInt32(s, radix: 16) else { return nil }
        return v
    }
}
