import Foundation
import SwiftUI

/// A platform-neutral sRGB color. Tests use `relativeLuminance` and
/// `contrastRatio` so accessibility is enforced in CI, not by eyeballing.
public struct MinusEmailRGB: Equatable, Sendable {
    public let red: Double
    public let green: Double
    public let blue: Double
    public let alpha: Double

    public init(red: Double, green: Double, blue: Double, alpha: Double = 1) {
        self.red = red
        self.green = green
        self.blue = blue
        self.alpha = alpha
    }

    public init(hex: UInt32, alpha: Double = 1) {
        self.red = Double((hex >> 16) & 0xFF) / 255
        self.green = Double((hex >> 8) & 0xFF) / 255
        self.blue = Double(hex & 0xFF) / 255
        self.alpha = alpha
    }

    public var color: Color {
        Color(red: red, green: green, blue: blue, opacity: alpha)
    }

    public var hexString: String {
        let r = Int((red * 255).rounded())
        let g = Int((green * 255).rounded())
        let b = Int((blue * 255).rounded())
        return String(format: "#%02X%02X%02X", r, g, b)
    }

    /// WCAG 2.x relative luminance.
    public var relativeLuminance: Double {
        func linearize(_ channel: Double) -> Double {
            channel <= 0.04045 ? channel / 12.92 : pow((channel + 0.055) / 1.055, 2.4)
        }
        return 0.2126 * linearize(red) + 0.7152 * linearize(green) + 0.0722 * linearize(blue)
    }

    /// WCAG 2.x contrast ratio, 1.0...21.0.
    public func contrastRatio(against other: MinusEmailRGB) -> Double {
        let first = relativeLuminance
        let second = other.relativeLuminance
        let lighter = max(first, second)
        let darker = min(first, second)
        return (lighter + 0.05) / (darker + 0.05)
    }
}

/// Near-monochrome palette with one deliberate accent. No gradients, no
/// ornamental shadows. Dark and light are both first-class.
public struct MinusEmailPalette: Equatable, Sendable {
    public let background: MinusEmailRGB
    public let surface: MinusEmailRGB
    public let surfaceElevated: MinusEmailRGB
    public let textPrimary: MinusEmailRGB
    public let textSecondary: MinusEmailRGB
    public let textTertiary: MinusEmailRGB
    public let separator: MinusEmailRGB
    public let accent: MinusEmailRGB
    public let accentPressed: MinusEmailRGB
    public let focusRing: MinusEmailRGB
    public let selection: MinusEmailRGB
    public let danger: MinusEmailRGB
    /// Words and symbols drawn on the accent.
    public let onAccent: MinusEmailRGB
    /// Something went through: sent, accepted.
    public let success: MinusEmailRGB
    /// Something needs the reader before it can go on.
    public let warning: MinusEmailRGB
    /// What dims the screen behind a sheet or a picture.
    public let scrim: MinusEmailRGB

    public static let light = MinusEmailPalette(
        background: MinusEmailRGB(hex: 0xFFFFFF),
        surface: MinusEmailRGB(hex: 0xF7F7F5),
        surfaceElevated: MinusEmailRGB(hex: 0xFFFFFF),
        textPrimary: MinusEmailRGB(hex: 0x16181D),
        textSecondary: MinusEmailRGB(hex: 0x5B606B),
        textTertiary: MinusEmailRGB(hex: 0x686E79),
        separator: MinusEmailRGB(hex: 0xE6E7E9),
        accent: MinusEmailRGB(hex: 0x2F5BEA),
        accentPressed: MinusEmailRGB(hex: 0x2447C4),
        focusRing: MinusEmailRGB(hex: 0x2F5BEA),
        selection: MinusEmailRGB(hex: 0xE8EEFF),
        danger: MinusEmailRGB(hex: 0xC4382B),
        onAccent: MinusEmailRGB(hex: 0xFFFFFF),
        success: MinusEmailRGB(hex: 0x1E7F4F),
        warning: MinusEmailRGB(hex: 0x9A5B00),
        scrim: MinusEmailRGB(hex: 0x000000, alpha: 0.32)
    )

    public static let dark = MinusEmailPalette(
        background: MinusEmailRGB(hex: 0x111214),
        surface: MinusEmailRGB(hex: 0x191B1E),
        surfaceElevated: MinusEmailRGB(hex: 0x202327),
        textPrimary: MinusEmailRGB(hex: 0xF2F3F5),
        textSecondary: MinusEmailRGB(hex: 0xA6ABB4),
        textTertiary: MinusEmailRGB(hex: 0x8A909B),
        separator: MinusEmailRGB(hex: 0x2A2D31),
        accent: MinusEmailRGB(hex: 0x6D8BFF),
        accentPressed: MinusEmailRGB(hex: 0x8AA2FF),
        focusRing: MinusEmailRGB(hex: 0x9DB3FF),
        selection: MinusEmailRGB(hex: 0x1F2A4D),
        danger: MinusEmailRGB(hex: 0xFF6B5E),
        onAccent: MinusEmailRGB(hex: 0x111214),
        success: MinusEmailRGB(hex: 0x4CC38A),
        warning: MinusEmailRGB(hex: 0xF0B34A),
        scrim: MinusEmailRGB(hex: 0x000000, alpha: 0.5)
    )
}

public enum MinusEmailColorScheme: Sendable {
    case light
    case dark
}

public enum MinusEmailTheme {
    public static func palette(for scheme: MinusEmailColorScheme) -> MinusEmailPalette {
        switch scheme {
        case .light: return .light
        case .dark: return .dark
        }
    }
}
