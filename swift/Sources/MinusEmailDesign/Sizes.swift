import CoreGraphics

/// A size on a touch device and on the Mac, where a pointer needs less.
public struct MinusEmailSize: Equatable, Sendable {
    public let touch: CGFloat
    public let mac: CGFloat

    public init(touch: CGFloat, mac: CGFloat) {
        self.touch = touch
        self.mac = mac
    }

    public func value(onMac: Bool) -> CGFloat {
        onMac ? mac : touch
    }
}

/// How large a symbol is drawn. A symbol in a bar is `medium`, and never
/// heavier than regular.
public enum MinusEmailIconSize {
    /// A mark beside words: a disclosure arrow, a tick, a count's sign.
    public static let tiny = MinusEmailSize(touch: 11, mac: 10)
    /// Beside a label, in a chip.
    public static let small = MinusEmailSize(touch: 14, mac: 12)
    /// Bar buttons, a row's actions.
    public static let medium = MinusEmailSize(touch: 18, mac: 16)
    /// The bar between the main screens, empty screens.
    public static let large = MinusEmailSize(touch: 22, mac: 19)
}

/// The round picture of a person.
public enum MinusEmailAvatarSize {
    /// In a recipient's chip.
    public static let small: CGFloat = 22
    /// An account in the sidebar.
    public static let medium: CGFloat = 30
    /// A row of the inbox, a suggested address.
    public static let large: CGFloat = 36
}

/// The height of a control. On the Mac a control is drawn smaller by the
/// app's own scale.
public enum MinusEmailControlSize {
    /// A button inside a row.
    public static let small: CGFloat = 28
    /// A button in a bar.
    public static let medium: CGFloat = 36
    /// Anything a finger must hit: the smallest Apple allows.
    public static let large: CGFloat = 44
}

/// How wide a sheet is where the screen has room for a choice.
/// The height of a sheet on the Mac. Elsewhere the system sizes a sheet.
public enum MinusEmailSheetHeight {
    /// One question and its answer.
    public static let short: CGFloat = 200
    public static let regular: CGFloat = 520
    public static let tall: CGFloat = 640
}

public enum MinusEmailSheetWidth {
    /// A question: snooze, label, confirm.
    public static let narrow: CGFloat = 420
    /// A form: an event, an account.
    public static let regular: CGFloat = 520
    /// Writing a message.
    public static let wide: CGFloat = 640
}

public enum MinusEmailLine {
    /// Between rows.
    public static let hairline: CGFloat = 0.5
    /// Around a field or a chip.
    public static let thin: CGFloat = 1
    /// The focus ring, the marker of today.
    public static let focus: CGFloat = 2
}

/// How strongly something is drawn when it is not at full strength.
public enum MinusEmailOpacity {
    /// A control that is busy or cannot be used. A main button is never
    /// drawn so because something is still to be filled in: it stays full
    /// and says what is missing when pressed.
    public static let disabled: Double = 0.45
    /// A control while it is held.
    public static let pressed: Double = 0.8
    /// A colour as a quiet background.
    public static let tint: Double = 0.12
    /// A page seen through a bar that floats over it.
    public static let veil: Double = 0.94
    /// The same, further down, where the bar gives way to the page.
    public static let thinVeil: Double = 0.72
    /// An event's block, in its calendar's colour.
    public static let fill: Double = 0.2
}

/// The room around a bar and what is under it, which share one side.
public enum MinusEmailBar {
    /// From a sheet's sides to its bar and its fields.
    public static let sheetSide: CGFloat = MinusEmailSpacing.xl
    /// Between a sheet's handle and its bar.
    public static let sheetTop: CGFloat = MinusEmailSpacing.lg
    /// Under a bar.
    public static let bottom: CGFloat = MinusEmailSpacing.sm
    /// A round button in the bar over a list.
    public static let buttonSize = MinusEmailSize(touch: 40, mac: 30)
    /// The row of actions under a thread or a selection.
    public static let actionHeight = MinusEmailSize(touch: 48, mac: 38)
    /// The same row when each symbol has a word under it, and the row
    /// that switches between mail and the calendar.
    public static let tallHeight = MinusEmailSize(touch: 52, mac: 42)
    /// A symbol in the row that switches between mail and the calendar: a
    /// little larger than a symbol in a top bar, since it stands alone.
    public static let tabSymbol = MinusEmailSize(touch: 21, mac: 17)
}

/// Small marks that are drawn, not typed.
public enum MinusEmailMark {
    /// A row of dots under a day that has events.
    public static let smallDot: CGFloat = 4
    /// Unread, or a calendar's colour.
    public static let dot: CGFloat = 8
    /// How far under the top of a row the unread dot sits, to be level
    /// with the middle of the sender's name.
    public static let dotDrop = MinusEmailSize(touch: 7, mac: 6)
    /// A dot on the corner of a picture.
    public static let badge: CGFloat = 10
    /// The circle round a day's number in the calendar.
    public static let day: CGFloat = 30
    /// A coloured edge down the side of a row.
    public static let edge: CGFloat = 3
}

/// How wide something may grow where the screen would let it grow further.
public enum MinusEmailMaxWidth {
    /// A chip that names a file.
    public static let chip: CGFloat = 240
    /// A menu that opens from a bar.
    public static let menu: CGFloat = 280
    /// The bar that switches between mail and the calendar, off the phone.
    public static let tabBar = MinusEmailSize(touch: 264, mac: 212)
}

/// A switch between two or three views of one screen, in a bar.
public enum MinusEmailSwitchWidth {
    /// Wide enough that a title with a count keeps clear of the rounded ends.
    public static let narrowest: CGFloat = 232
    public static let widest = MinusEmailSize(touch: 252, mac: 220)
}

/// The least height of a row that is pressed.
public enum MinusEmailRowHeight {
    /// A mailbox or a label in the menu.
    public static let menu = MinusEmailSize(touch: 44, mac: 36)
}

/// A shadow, for what floats over the page. Nothing that sits on the page
/// has one.
public struct MinusEmailShadowStyle: Equatable, Sendable {
    public let opacity: Double
    public let radius: CGFloat
    public let y: CGFloat

    public init(opacity: Double, radius: CGFloat, y: CGFloat) {
        self.opacity = opacity
        self.radius = radius
        self.y = y
    }
}

public enum MinusEmailShadow {
    public static let none = MinusEmailShadowStyle(opacity: 0, radius: 0, y: 0)
    /// The chosen part of a switch, lifted a little from its track.
    public static let raised = MinusEmailShadowStyle(opacity: 0.08, radius: 2, y: 1)
    /// A bar or a box that floats over mail.
    public static let floating = MinusEmailShadowStyle(opacity: 0.08, radius: 10, y: 3)
    /// A menu that opens over everything else.
    public static let menu = MinusEmailShadowStyle(opacity: 0.2, radius: 12, y: 6)
    /// Words drawn on a photograph.
    public static let onPhoto = MinusEmailShadowStyle(opacity: 0.35, radius: 6, y: 1)
}
