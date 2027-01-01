#if os(macOS)
import AppKit
import SwiftUI

/// The setting for the keys that open Minus from anywhere: on or off, and
/// which keys. A click on the keys waits for the next ones pressed.
struct MacHotKeyRow: View {
    @State private var setting = MacHotKeySetting.current
    @State private var isRecording = false
    @State private var monitor: Any?

    var body: some View {
        Toggle("Open Minus from anywhere", isOn: Binding(
            get: { setting.isOn },
            set: { isOn in
                setting.isOn = isOn
                save()
            }
        ))
        if setting.isOn {
            LabeledContent("Keys") {
                Button(isRecording ? "Press the keys…" : setting.combo.label) {
                    if isRecording {
                        stop()
                    } else {
                        record()
                    }
                }
                .accessibilityHint("Then press the keys to use, or Escape to keep these")
            }
            .onDisappear { stop() }
        }
    }

    private func record() {
        isRecording = true
        monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
            let taken = MainActor.assumeIsolated { take(event) }
            return taken ? nil : event
        }
    }

    /// False for a key that is only typing, which goes where it was going.
    private func take(_ event: NSEvent) -> Bool {
        if Int(event.keyCode) == 53 {
            stop()
            return true
        }
        guard let combo = MacHotKeyCombo(event) else { return false }
        setting.combo = combo
        save()
        stop()
        return true
    }

    private func stop() {
        isRecording = false
        if let monitor {
            NSEvent.removeMonitor(monitor)
        }
        monitor = nil
    }

    private func save() {
        MacHotKeySetting.current = setting
        MacHotKey.shared.apply(setting.isOn ? setting.combo : nil)
    }
}
#endif
