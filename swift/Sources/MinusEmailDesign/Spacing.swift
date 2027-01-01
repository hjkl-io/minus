import CoreGraphics

/// A 4-point spacing scale. Every gap in the app comes from here; no ad-hoc
/// margins. Whitespace is intentionally generous in reading and compose views.
public enum MinusEmailSpacing {
    public static let none: CGFloat = 0
    public static let hairline: CGFloat = 2
    public static let xxs: CGFloat = 4
    public static let xs: CGFloat = 6
    public static let sm: CGFloat = 8
    public static let md: CGFloat = 12
    public static let lg: CGFloat = 16
    public static let xl: CGFloat = 20
    public static let xxl: CGFloat = 24
    public static let xxxl: CGFloat = 32
    public static let colossal: CGFloat = 64

    /// Ordered scale, smallest first. Used by layout tests and previews.
    public static let scale: [CGFloat] = [
        none, hairline, xxs, xs, sm, md, lg, xl, xxl, xxxl, colossal,
    ]
}

public enum MinusEmailRadius {
    public static let none: CGFloat = 0
    public static let small: CGFloat = 4
    public static let medium: CGFloat = 6
    public static let large: CGFloat = 10
    /// Cards and sheets.
    public static let xlarge: CGFloat = 14
    /// A box that floats over mail and holds a row of round buttons.
    public static let xxlarge: CGFloat = 24
    public static let pill: CGFloat = 999
}

public enum MinusEmailFocus {
    /// A precise, visible focus ring: 2pt ring with 2pt breathing room.
    public static let ringWidth: CGFloat = 2
    public static let ringOffset: CGFloat = 2
}

public enum MinusEmailLayout {
    /// Reading column: generous measure for thread reading and compose.
    public static let readingMaxWidth: CGFloat = 680
    public static let listRowMinHeight: CGFloat = 44
    public static let toolbarHeight: CGFloat = 44
    public static let sidebarMinWidth: CGFloat = 220
    public static let sidebarIdealWidth: CGFloat = 260
    public static let composeMinHeight: CGFloat = 220
    public static let signatureMinHeight: CGFloat = 160
}
