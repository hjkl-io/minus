#if os(macOS)
import AppKit
import Carbon.HIToolbox

/// Keys pressed together that the Mac tells the app of wherever the
/// keyboard is: a key, what is held with it, and how the two are written.
struct MacHotKeyCombo: Equatable {
    var keyCode: UInt32
    /// What is held, as the system's hot keys count it.
    var held: UInt32
    var label: String

    /// Control, Option and M: the system uses it for nothing, and it types
    /// nothing, as Option and a letter alone would.
    static let standard = MacHotKeyCombo(
        keyCode: UInt32(kVK_ANSI_M),
        held: UInt32(controlKey | optionKey),
        label: "⌃⌥M"
    )
}

extension MacHotKeyCombo {
    /// The keys of a key press. Nil without Command, Control or Option: a
    /// key alone, or with Shift, is typing.
    init?(_ event: NSEvent) {
        let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
        guard !flags.isDisjoint(with: [.command, .control, .option]) else { return nil }
        var held = 0
        var label = ""
        if flags.contains(.control) {
            held |= controlKey
            label += "⌃"
        }
        if flags.contains(.option) {
            held |= optionKey
            label += "⌥"
        }
        if flags.contains(.shift) {
            held |= shiftKey
            label += "⇧"
        }
        if flags.contains(.command) {
            held |= cmdKey
            label += "⌘"
        }
        let key = Int(event.keyCode) == kVK_Space
            ? "Space"
            : event.charactersIgnoringModifiers?.uppercased() ?? ""
        guard !key.isEmpty else { return nil }
        self.init(keyCode: UInt32(event.keyCode), held: UInt32(held), label: label + key)
    }
}

/// Whether the Mac opens Minus from anywhere, and with which keys.
struct MacHotKeySetting: Equatable {
    var isOn: Bool
    var combo: MacHotKeyCombo

    private static let onKey = "minus.mac.hotkey.on"
    private static let codeKey = "minus.mac.hotkey.code"
    private static let heldKey = "minus.mac.hotkey.held"
    private static let labelKey = "minus.mac.hotkey.label"

    static var current: MacHotKeySetting {
        get {
            let defaults = UserDefaults.standard
            let isOn = defaults.object(forKey: onKey) as? Bool ?? true
            guard let label = defaults.string(forKey: labelKey) else {
                return MacHotKeySetting(isOn: isOn, combo: .standard)
            }
            let combo = MacHotKeyCombo(
                keyCode: UInt32(defaults.integer(forKey: codeKey)),
                held: UInt32(defaults.integer(forKey: heldKey)),
                label: label
            )
            return MacHotKeySetting(isOn: isOn, combo: combo)
        }
        set {
            let defaults = UserDefaults.standard
            defaults.set(newValue.isOn, forKey: onKey)
            defaults.set(Int(newValue.combo.keyCode), forKey: codeKey)
            defaults.set(Int(newValue.combo.held), forKey: heldKey)
            defaults.set(newValue.combo.label, forKey: labelKey)
        }
    }
}

/// Listens for the keys that open Minus from anywhere. The system's hot
/// keys need no permission from the person, as watching every key would.
@MainActor
final class MacHotKey {
    static let shared = MacHotKey()

    var onPress: (() -> Void)?
    private var registered: EventHotKeyRef?
    private var listens = false

    /// Listens for these keys and no others; for none when given nil.
    func apply(_ combo: MacHotKeyCombo?) {
        if let registered {
            _ = UnregisterEventHotKey(registered)
            self.registered = nil
        }
        guard let combo else { return }
        listen()
        // "MNUS": the name the system knows this hot key by.
        let name = EventHotKeyID(signature: 0x4D4E_5553, id: 1)
        var made: EventHotKeyRef?
        let status = RegisterEventHotKey(
            combo.keyCode, combo.held, name, GetApplicationEventTarget(), 0, &made
        )
        if status == noErr {
            registered = made
        }
    }

    private func listen() {
        guard !listens else { return }
        listens = true
        var kind = EventTypeSpec(
            eventClass: OSType(kEventClassKeyboard),
            eventKind: UInt32(kEventHotKeyPressed)
        )
        _ = InstallEventHandler(GetApplicationEventTarget(), { _, _, _ in
            Task { @MainActor in
                MacHotKey.shared.onPress?()
            }
            return noErr
        }, 1, &kind, nil, nil)
    }
}
#endif
