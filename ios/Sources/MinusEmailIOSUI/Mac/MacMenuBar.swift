#if os(macOS)
import AppKit
import Combine
import SwiftUI

/// Where the Mac app shows itself: in the Dock, in the menu bar, or both.
enum MacPresence: String, CaseIterable {
    case both
    case dock
    case menuBar

    var title: String {
        switch self {
        case .both: return "Dock and menu bar"
        case .dock: return "Dock only"
        case .menuBar: return "Menu bar only"
        }
    }

    private static let key = "minus.mac.presence"

    static var current: MacPresence {
        get {
            UserDefaults.standard.string(forKey: key).flatMap(MacPresence.init(rawValue:)) ?? .both
        }
        set {
            UserDefaults.standard.set(newValue.rawValue, forKey: key)
        }
    }
}

/// The envelope in the Mac's menu bar. A click shows the window, or puts it
/// away when it is already in front; the other mouse button has a short
/// menu. With the Dock icon turned off, this is the way in and out.
@MainActor
final class MacMenuBar: NSObject {
    static let shared = MacMenuBar()
    /// The name the app's window is opened by.
    static let windowID = "main"

    /// Opens a window when the last one has been closed.
    var openWindow: (() -> Void)?

    private var item: NSStatusItem?
    private weak var model: MobileAppModel?
    private var watch: AnyCancellable?

    func install(model: MobileAppModel) {
        self.model = model
        // The unread count beside the envelope follows the model, checked
        // at most once a second.
        watch = model.objectWillChange
            .throttle(for: .seconds(1), scheduler: RunLoop.main, latest: true)
            .sink { [weak self] _ in
                MainActor.assumeIsolated { self?.showCount() }
            }
        apply(MacPresence.current)
        MacHotKey.shared.onPress = { [weak self] in self?.toggle() }
        let keys = MacHotKeySetting.current
        MacHotKey.shared.apply(keys.isOn ? keys.combo : nil)
    }

    func apply(_ presence: MacPresence) {
        MacPresence.current = presence
        if presence == .dock {
            if let item {
                NSStatusBar.system.removeStatusItem(item)
            }
            item = nil
        } else if item == nil {
            let made = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
            if let button = made.button {
                let image = NSImage(systemSymbolName: "envelope", accessibilityDescription: "Minus")
                image?.isTemplate = true
                button.image = image
                button.imagePosition = .imageLeading
                button.target = self
                button.action = #selector(clicked(_:))
                button.sendAction(on: [.leftMouseUp, .rightMouseUp])
            }
            item = made
            showCount()
        }

        let policy: NSApplication.ActivationPolicy = presence == .menuBar ? .accessory : .regular
        if NSApp.activationPolicy() != policy {
            let wasShowing = window?.isVisible == true
            NSApp.setActivationPolicy(policy)
            // Changing it sends the app to the back.
            if wasShowing {
                DispatchQueue.main.async {
                    MainActor.assumeIsolated { self.show() }
                }
            }
        }
    }

    /// The app's window: not a sheet, a panel or the menu bar's own.
    private var window: NSWindow? {
        NSApp.windows.first { $0.canBecomeMain && !$0.isSheet && !($0 is NSPanel) }
    }

    private func showCount() {
        guard let button = item?.button else { return }
        let title = model?.unreadBadge.map { " \($0)" } ?? ""
        if button.title != title {
            button.title = title
        }
    }

    @objc private func clicked(_ sender: Any?) {
        let event = NSApp.currentEvent
        if event?.type == .rightMouseUp || event?.modifierFlags.contains(.control) == true {
            showMenu()
        } else {
            toggle()
        }
    }

    private func toggle() {
        if NSApp.isActive, let window, window.isVisible, !window.isMiniaturized {
            NSApp.hide(nil)
        } else {
            show()
        }
    }

    @objc private func show() {
        let hidden = NSApp.isHidden
        NSApp.unhide(nil)
        if let window, window.isVisible || window.isMiniaturized || hidden || openWindow == nil {
            if window.isMiniaturized {
                window.deminiaturize(nil)
            }
            window.makeKeyAndOrderFront(nil)
        } else {
            // The window was closed.
            openWindow?()
        }
        NSApp.activate(ignoringOtherApps: true)
    }

    @objc private func compose() {
        show()
        model?.beginCompose()
    }

    @objc private func quit() {
        NSApp.terminate(nil)
    }

    private func showMenu() {
        guard let item else { return }
        let menu = NSMenu()
        for (title, action) in [
            ("Open Minus", #selector(show)),
            ("New Message", #selector(compose)),
        ] {
            let entry = NSMenuItem(title: title, action: action, keyEquivalent: "")
            entry.target = self
            menu.addItem(entry)
        }
        menu.addItem(.separator())
        let last = NSMenuItem(title: "Quit Minus", action: #selector(quit), keyEquivalent: "")
        last.target = self
        menu.addItem(last)
        // Only for this click: with a menu set, every click would open it.
        item.menu = menu
        item.button?.performClick(nil)
        item.menu = nil
    }
}
#endif
