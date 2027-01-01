import MinusEmailDesign
import MinusEmailIOS
import SwiftUI

extension InboxScreen {
    /// An iPad's bar over the list, drawn here and not by the system. The
    /// system's bar puts its buttons nearer the screen's edge than the rows
    /// keep their text, and takes no other margin; this one starts and ends
    /// where the rows do.
    var padBar: some View {
        VStack(spacing: MinusEmailSpacing.sm) {
            ZStack {
                HStack(spacing: MinusEmailSpacing.sm) {
                    if selection == nil {
                        PadBarButton(systemImage: "line.3.horizontal", label: "Mailboxes") {
                            model.isMailboxMenuPresented = true
                        }
                        Spacer(minLength: 0)
                        if accounts.accounts.count > 1 {
                            AccountSwitcher()
                                .padBarRound(palette)
                        }
                    } else {
                        // Both on the right, as on the phone.
                        Spacer(minLength: 0)
                        Button("Select all") {
                            selection = Set(model.visibleThreads.map(\.id))
                        }
                        .buttonStyle(.plain)
                        .minusEmailType(MinusEmailTypography.callout)
                        .foregroundColor(palette.accent.color)
                        PadBarButton(systemImage: "xmark", label: "Stop selecting") {
                            selection = nil
                        }
                    }
                }
                if let picked = selection {
                    Text(picked.isEmpty ? "Select" : "\(picked.count) selected")
                        .minusEmailType(MinusEmailTypography.headline)
                        .foregroundColor(palette.textPrimary.color)
                } else {
                    unreadSwitch
                }
            }
            if macSearchShown {
                searchField
            }
        }
        .padding(.horizontal, Platform.listMargin)
        .padding(.vertical, MinusEmailSpacing.sm)
    }
}

/// A round button of an iPad's bar, floating over the mail as the system's
/// own do.
struct PadBarButton: View {
    @Environment(\.minusEmailPalette) private var palette
    let systemImage: String
    let label: String
    /// The screen's one main action.
    var isMain = false
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: systemImage)
                .barSymbol(palette, isMain: isMain)
                .padBarRound(palette)
        }
        .buttonStyle(.plain)
        .accessibilityLabel(label)
    }
}

extension View {
    /// The round of glass a button of an iPad's bar sits in.
    func padBarRound(_ palette: MinusEmailPalette) -> some View {
        frame(width: MacBar.buttonSize, height: MacBar.buttonSize)
            .contentShape(Circle())
            .glassBar(palette)
    }

    /// The system's bar over the list: none behind the phone's controls,
    /// which float over the mail, and none at all on an iPad, which draws
    /// its own.
    @ViewBuilder
    func listBar() -> some View {
        #if os(iOS)
        toolbarBackground(.hidden, for: .navigationBar)
            .toolbar(Platform.isPad ? .hidden : .automatic, for: .navigationBar)
        #else
        self
        #endif
    }
}
