import MinusEmailDesign
import MinusEmailIOS
import SwiftUI

/// Asks when a thread should come back, then snoozes it. Set `threadID` to
/// start; the modifier clears it when the choice is made or cancelled.
///
/// The choices are a sheet on every device: up from the bottom on a touch
/// screen, and on the Mac a sheet with Cancel at its foot.
struct SnoozeChooser: ViewModifier {
    @EnvironmentObject private var model: MobileAppModel
    @Environment(\.minusEmailPalette) private var palette
    @Binding var threadID: String?
    var onSnoozed: () -> Void = {}

    /// The sheet clears `threadID` as it closes, so the target is kept here.
    @State private var target: String?

    private var isAsking: Binding<Bool> {
        Binding(
            get: { threadID != nil },
            set: { if !$0 { threadID = nil } }
        )
    }

    func body(content: Content) -> some View {
        content
            .onChange(of: threadID) { _, next in
                if let next {
                    target = next
                }
            }
            .sheet(isPresented: isAsking) {
                sheet.environment(\.minusEmailPalette, palette)
            }
    }

    @ViewBuilder
    private var sheet: some View {
        #if os(iOS)
        SnoozeSheet(onPick: snooze).bottomSheet(.half)
        #else
        SnoozeSheet(onPick: snooze)
        #endif
    }

    private func snooze(until date: Date) {
        guard let id = target ?? threadID else { return }
        Haptics.firm()
        onSnoozed()
        Task { await model.snooze(threadID: id, until: date) }
    }
}

/// When a snoozed thread should come back: the usual times, each with the
/// moment it means, and under them a day and a time of the reader's own.
struct SnoozeSheet: View {
    /// How far ahead a thread may be put off.
    private static let furthestDays = 365

    @Environment(\.dismiss) private var dismiss
    @Environment(\.minusEmailPalette) private var palette
    let onPick: (Date) -> Void

    @State private var isPickingTime = false

    var body: some View {
        NavigationStack {
            choices
                .sheetBar("Snooze until") { dismiss() }
        }
        .tint(palette.accent.color)
        .macSheetSize(width: MinusEmailSheetWidth.narrow, height: MinusEmailSheetHeight.short)
        .sheet(isPresented: $isPickingTime) {
            SendLaterPicker(
                title: "Snooze until",
                fieldLabel: "Bring back at",
                confirmLabel: "Snooze",
                maximumDays: Self.furthestDays,
                showsCalendar: true
            ) { date in
                pick(date)
            }
        }
    }

    @ViewBuilder
    private var choices: some View {
        #if os(macOS)
        VStack(spacing: 0) {
            ForEach(SnoozePreset.allCases, id: \.self) { preset in
                presetRow(preset)
                Divider()
            }
            pickRow
        }
        .padding(.horizontal, MinusEmailSpacing.lg)
        .frame(maxHeight: .infinity, alignment: .top)
        #else
        List {
            Section {
                ForEach(SnoozePreset.allCases, id: \.self) { preset in
                    presetRow(preset)
                }
                pickRow
            }
            .formRows()
        }
        #endif
    }

    private func presetRow(_ preset: SnoozePreset) -> some View {
        let moment = preset.date(from: Date())
        return SnoozeRow(title: preset.label, detail: MobileFormatting.readerDate(moment)) {
            pick(moment)
        }
    }

    private var pickRow: some View {
        SnoozeRow(title: "Pick a date and time…", detail: nil) {
            isPickingTime = true
        }
    }

    private func pick(_ moment: Date) {
        onPick(moment)
        dismiss()
    }
}

/// One choice of the snooze sheet: what it is called and, when it is a
/// fixed moment, when that is.
private struct SnoozeRow: View {
    @Environment(\.minusEmailPalette) private var palette
    let title: String
    let detail: String?
    let action: () -> Void

    var body: some View {
        #if os(macOS)
        // A button in a list is drawn as a push button on the Mac.
        button
            .buttonStyle(.plain)
            .padding(.vertical, MinusEmailSpacing.sm)
        #else
        button
        #endif
    }

    private var button: some View {
        Button(action: action) {
            HStack(spacing: MinusEmailSpacing.md) {
                Text(title)
                    .foregroundColor(palette.textPrimary.color)
                Spacer(minLength: MinusEmailSpacing.sm)
                if let detail {
                    Text(detail)
                        .minusEmailType(MinusEmailTypography.footnote)
                        .foregroundColor(palette.textSecondary.color)
                        .lineLimit(1)
                }
            }
            .contentShape(Rectangle())
        }
    }
}

extension View {
    func snoozeChooser(threadID: Binding<String?>, onSnoozed: @escaping () -> Void = {}) -> some View {
        modifier(SnoozeChooser(threadID: threadID, onSnoozed: onSnoozed))
    }
}
