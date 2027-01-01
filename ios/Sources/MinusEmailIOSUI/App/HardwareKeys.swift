#if canImport(UIKit)
import GameController
import MinusEmailCore
import UIKit

/// The single keys on an iPad or an iPhone with a keyboard attached.
///
/// The keyboard is watched itself, as on the Mac. A key told to a button
/// that is not drawn reached nothing on an iPad: none of the keys worked
/// there. This way a key press is heard whatever has the focus, and the
/// model decides, as it does on the Mac, whether it is typing.
@MainActor
enum HardwareKeys {
    private static weak var model: MobileAppModel?
    private static var watching = false

    static func install(model: MobileAppModel) {
        self.model = model
        listen()
        guard !watching else { return }
        watching = true
        // A keyboard attached later is listened to from then on.
        NotificationCenter.default.addObserver(
            forName: .GCKeyboardDidConnect,
            object: nil,
            queue: .main
        ) { _ in
            MainActor.assumeIsolated { listen() }
        }
    }

    private static func listen() {
        GCKeyboard.coalesced?.keyboardInput?.keyChangedHandler = { input, _, code, pressed in
            guard pressed, let key = name(of: code) else { return }
            // Keys with Command, Control or Option are the system's.
            let held: [GCKeyCode] = [.leftGUI, .rightGUI, .leftControl, .rightControl, .leftAlt, .rightAlt]
            if held.contains(where: { input.button(forKeyCode: $0)?.isPressed == true }) {
                return
            }
            let capital = input.button(forKeyCode: .leftShift)?.isPressed == true
                || input.button(forKeyCode: .rightShift)?.isPressed == true
            // A capital letter is not one of the keys.
            if capital, key.count == 1, key != "/" {
                return
            }
            // Space reads on a page, and with Shift back one.
            let asked = capital && code == .spacebar ? "pageup" : key
            let arrow = code == .downArrow ? 1 : code == .upArrow ? -1 : nil
            Task { @MainActor in
                press(asked, arrow: arrow)
            }
        }
    }

    private static func press(_ key: String, arrow: Int?) {
        guard UIApplication.shared.applicationState == .active, let model else { return }
        // A sheet or an alert has the keys while it is up.
        let window = UIApplication.shared.connectedScenes
            .compactMap { $0 as? UIWindowScene }
            .flatMap(\.windows)
            .first(where: \.isKeyWindow)
        if window?.rootViewController?.presentedViewController != nil {
            return
        }
        // From the search field, Return and the arrows go to what was
        // found: the field lets go, and the keys are the list's again. The
        // system hears the arrows too and moves its own focus with them,
        // which can put the field back in charge while the keys are on a
        // row: an arrow is never typing, so it still moves the row.
        if model.isSearching, model.path.isEmpty, KeyboardFocus.isEditingText {
            if key == "return" {
                leaveField()
                model.keysToResults()
                return
            }
            if let arrow, model.arrowFromSearchField(arrow) {
                leaveField()
                return
            }
        }
        model.handleKey(MinusEmailCore.KeyPress(key))
    }

    private static func leaveField() {
        _ = UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
    }

    /// The key's name as the model knows it. The arrows move as j and k do.
    nonisolated private static func name(of code: GCKeyCode) -> String? {
        switch code {
        case .keyJ, .downArrow: return "j"
        case .keyK, .upArrow: return "k"
        case .keyE: return "e"
        case .keyH: return "h"
        case .keyS: return "s"
        case .keyU: return "u"
        case .keyL: return "l"
        case .keyX: return "x"
        case .keyR: return "r"
        case .keyC: return "c"
        case .slash: return "/"
        case .spacebar, .pageDown: return "pagedown"
        case .pageUp: return "pageup"
        case .returnOrEnter, .keypadEnter: return "return"
        case .escape: return "escape"
        default: return nil
        }
    }
}
#endif
