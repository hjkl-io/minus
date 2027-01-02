import Foundation

/// Whether the app is drawn light or dark: as the device is set, or one
/// of the two whatever the device says. It is kept for the device, not
/// for an account: every account on it is drawn the same.
public enum Appearance: String, CaseIterable, Sendable {
    case system
    case light
    case dark

    /// Where the choice is kept in the app's settings on the device.
    public static let key = "minus.appearance"

    /// The choice kept as `stored`. Nothing kept, or a word a later
    /// version wrote that this one does not know, follows the device.
    public init(stored: String?) {
        self = stored.flatMap(Appearance.init(rawValue:)) ?? .system
    }

    /// What the settings call it.
    public var title: String {
        switch self {
        case .system: return "System"
        case .light: return "Light"
        case .dark: return "Dark"
        }
    }
}
