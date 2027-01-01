import MinusEmailCore
import MinusEmailDesign
import MinusEmailIOS
import QuickLook
import SwiftUI

/// One icon in the floating action bar.
struct BarButton: View {
    @Environment(\.minusEmailPalette) private var palette
    let systemImage: String
    let label: String
    /// A word under the icon, where the icon alone leaves room for doubt.
    var title: String?
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            VStack(spacing: MinusEmailSpacing.hairline) {
                Image(systemName: systemImage)
                    .symbolSize(MinusEmailIconSize.medium)
                if let title {
                    Text(title)
                        .font(MinusEmailTypography.caption.font(weight: .regular))
                        .lineLimit(1)
                        .minimumScaleFactor(0.8)
                }
            }
            .foregroundColor(palette.textPrimary.color)
            .frame(maxWidth: .infinity)
            .frame(height: (title == nil ? MinusEmailBar.actionHeight : MinusEmailBar.tallHeight).value)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(label)
    }
}

extension View {
    /// A symbol in a bar: one size and never heavier than regular, on
    /// every device. The accent is kept for a screen's one main action;
    /// closing, going back and menus take the colour of text.
    func barSymbol(_ palette: MinusEmailPalette, isMain: Bool = false) -> some View {
        symbolSize(MinusEmailIconSize.medium)
            .foregroundColor(isMain ? palette.accent.color : palette.textPrimary.color)
    }

    /// A capsule that floats over the mail, like the system's own bars.
    func floatingBar(_ palette: MinusEmailPalette) -> some View {
        background(.regularMaterial, in: Capsule())
            .overlay(Capsule().strokeBorder(palette.separator.color, lineWidth: MinusEmailLine.hairline))
            .shadow(MinusEmailShadow.floating)
    }

    /// The system's own glass for the bar between the main screens, where
    /// the system has it. Elsewhere the bar is the frosted capsule.
    ///
    /// The glass is only in the iOS 26 SDK, which the tests are not built
    /// with: hence the compiler check around the availability check.
    @ViewBuilder
    func glassBar(_ palette: MinusEmailPalette) -> some View {
        #if compiler(>=6.2)
        if #available(iOS 26.0, macOS 26.0, *) {
            glassEffect(.regular, in: Capsule())
        } else {
            floatingBar(palette)
        }
        #else
        floatingBar(palette)
        #endif
    }

    /// A light fade behind the clock and the top bar, in place of the
    /// system's deeper one: mail passing under the clock stays out of its
    /// way, and by the foot of the bar nothing is faded at all.
    func lightTopEdge(_ palette: MinusEmailPalette) -> some View {
        modifier(LightTopEdge(palette: palette))
    }
}

private struct LightTopEdge: ViewModifier {
    let palette: MinusEmailPalette

    func body(content: Content) -> some View {
        withoutSystemEdge(content)
            .overlay(alignment: .top) {
                GeometryReader { proxy in
                    // The height of the clock's strip and the bar together.
                    let inset = proxy.safeAreaInsets.top
                    LinearGradient(
                        stops: [
                            .init(color: palette.background.color.opacity(MinusEmailOpacity.veil), location: 0),
                            .init(color: palette.background.color.opacity(MinusEmailOpacity.thinVeil), location: 0.45),
                            .init(color: palette.background.color.opacity(0), location: 1),
                        ],
                        startPoint: .top,
                        endPoint: .bottom
                    )
                    .frame(height: inset)
                    .offset(y: -inset)
                }
                .allowsHitTesting(false)
                .accessibilityHidden(true)
            }
    }

    @ViewBuilder
    private func withoutSystemEdge(_ content: Content) -> some View {
        #if compiler(>=6.2)
        if #available(iOS 26.0, macOS 26.0, *) {
            content.scrollEdgeEffectHidden(true, for: .top)
        } else {
            content
        }
        #else
        content
        #endif
    }
}

/// An item of the system's bar with no glass behind it: for words that
/// read better bare, where the system would put every item in a round of
/// glass.
struct PlainToolbarItem<Content: View>: ToolbarContent {
    let placement: ToolbarItemPlacement
    @ViewBuilder var content: () -> Content

    var body: some ToolbarContent {
        #if compiler(>=6.2)
        if #available(iOS 26.0, macOS 26.0, *) {
            ToolbarItem(placement: placement, content: content)
                .sharedBackgroundVisibility(.hidden)
        } else {
            ToolbarItem(placement: placement, content: content)
        }
        #else
        ToolbarItem(placement: placement, content: content)
        #endif
    }
}
