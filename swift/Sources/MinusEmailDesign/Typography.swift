import CoreGraphics

/// One type family carries the hierarchy: SF Pro on Apple platforms. Size,
/// weight, and line-height — never decoration — create rhythm.
public enum MinusEmailWeight: String, Sendable {
    case regular
    case medium
    case semibold
}

public struct MinusEmailTypeStyle: Equatable, Sendable {
    public let size: CGFloat
    /// The size on the Mac, where the phone's sizes are a little large.
    public let macSize: CGFloat
    public let lineHeight: CGFloat
    public let weight: MinusEmailWeight
    /// Optical tracking in points. Negative values tighten display sizes.
    public let tracking: CGFloat

    public init(
        size: CGFloat,
        macSize: CGFloat,
        lineHeight: CGFloat,
        weight: MinusEmailWeight,
        tracking: CGFloat = 0
    ) {
        self.size = size
        self.macSize = macSize
        self.lineHeight = lineHeight
        self.weight = weight
        self.tracking = tracking
    }

    public var lineHeightMultiple: CGFloat {
        lineHeight / size
    }

    /// The size and the room between lines on one kind of device. The
    /// Mac keeps the proportion of line to letter.
    public func size(onMac: Bool) -> CGFloat {
        onMac ? macSize : size
    }

    public func lineSpacing(onMac: Bool) -> CGFloat {
        max(0, lineHeight - size) * size(onMac: onMac) / size
    }
}

public enum MinusEmailTypography {
    public static let familyName = "SF Pro"
    /// Keyboard hints are the only monospaced surface. One family, one mono.
    public static let monospacedFamilyName = "SF Mono"

    public static let display = MinusEmailTypeStyle(
        size: 32, macSize: 28, lineHeight: 38, weight: .semibold, tracking: -0.4
    )
    public static let title = MinusEmailTypeStyle(
        size: 24, macSize: 21, lineHeight: 30, weight: .semibold, tracking: -0.2
    )
    public static let headline = MinusEmailTypeStyle(
        size: 20, macSize: 17, lineHeight: 26, weight: .semibold
    )
    public static let body = MinusEmailTypeStyle(
        size: 16, macSize: 14, lineHeight: 24, weight: .regular
    )
    public static let callout = MinusEmailTypeStyle(
        size: 15, macSize: 13, lineHeight: 21, weight: .regular
    )
    public static let footnote = MinusEmailTypeStyle(
        size: 13, macSize: 12, lineHeight: 18, weight: .regular
    )
    public static let caption = MinusEmailTypeStyle(
        size: 11, macSize: 10, lineHeight: 15, weight: .medium, tracking: 0.2
    )
    public static let keyboardHint = MinusEmailTypeStyle(
        size: 12, macSize: 11, lineHeight: 16, weight: .medium, tracking: 0.3
    )

    /// Ordered ramp, smallest first. Used by tests and previews.
    public static let ramp: [MinusEmailTypeStyle] = [
        caption, keyboardHint, footnote, callout, body, headline, title, display,
    ]
}
