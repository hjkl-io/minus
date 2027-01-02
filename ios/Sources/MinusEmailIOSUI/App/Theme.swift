import MinusEmailDesign
import MinusEmailIOS
import SwiftUI

/// Design tokens applied to SwiftUI. Everything visual comes from
/// `MinusEmailDesign`; nothing here invents a color, spacing value, or type size.

extension MinusEmailWeight {
    var fontWeight: Font.Weight {
        switch self {
        case .regular: return .regular
        case .medium: return .medium
        case .semibold: return .semibold
        }
    }
}

extension MinusEmailTypeStyle {
    var font: Font {
        Font.system(size: size(onMac: Platform.isMac), weight: weight.fontWeight)
    }

    /// The extra leading that turns the token's line height into real rhythm.
    var lineSpacing: CGFloat {
        lineSpacing(onMac: Platform.isMac)
    }
}

extension View {
    func minusEmailType(_ style: MinusEmailTypeStyle) -> some View {
        font(style.font)
            .lineSpacing(style.lineSpacing)
    }
}

extension Appearance {
    /// What the app asks the system to draw it as. Nil leaves it to the
    /// device's own setting.
    var colorScheme: ColorScheme? {
        switch self {
        case .system: return nil
        case .light: return .light
        case .dark: return .dark
        }
    }
}

private struct MinusEmailPaletteKey: EnvironmentKey {
    static let defaultValue = MinusEmailPalette.light
}

extension EnvironmentValues {
    var minusEmailPalette: MinusEmailPalette {
        get { self[MinusEmailPaletteKey.self] }
        set { self[MinusEmailPaletteKey.self] = newValue }
    }
}

extension View {
    /// The reading surface: near-monochrome paper, no ornament.
    func minusEmailScreenBackground(_ palette: MinusEmailPalette) -> some View {
        background(palette.background.color.ignoresSafeArea())
    }

    func minusEmailListBackground(_ palette: MinusEmailPalette) -> some View {
        scrollContentBackground(.hidden)
            .background(palette.background.color)
    }
}

extension MinusEmailSize {
    /// The size for the device the app runs on.
    var value: CGFloat {
        value(onMac: Platform.isMac)
    }
}

extension MinusEmailTypeStyle {
    /// The style at another weight, where a name or a number has to stand
    /// out from the words beside it.
    func font(weight: Font.Weight) -> Font {
        Font.system(size: size(onMac: Platform.isMac), weight: weight)
    }
}

extension View {
    /// A symbol at one of the sizes symbols come in.
    func symbolSize(_ size: MinusEmailSize, weight: Font.Weight = .regular) -> some View {
        font(.system(size: size.value, weight: weight))
    }

    func shadow(_ style: MinusEmailShadowStyle) -> some View {
        shadow(color: Color.black.opacity(style.opacity), radius: style.radius, y: style.y)
    }
}
