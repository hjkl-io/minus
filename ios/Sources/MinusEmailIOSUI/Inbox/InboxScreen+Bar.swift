import Combine
import MinusEmailCore
import MinusEmailDesign
import MinusEmailIOS
import SwiftUI

extension InboxScreen {
    func openMacSearch() {
        macSearchOpen = true
        // The field is drawn first, then given the keys.
        DispatchQueue.main.async { macSearchFocused = true }
    }

    func closeMacSearch() {
        model.query = ""
        macSearchFocused = false
        macSearchOpen = false
    }

    /// The mailbox on one side, and on the other only its unread mail, with
    /// how much of it there is.
    @ViewBuilder
    var unreadSwitch: some View {
        if model.isDraftsPresented {
            Text("Drafts")
                .minusEmailType(MinusEmailTypography.headline)
                .foregroundColor(palette.textPrimary.color)
        } else if model.mailboxView == .snoozed, !model.isSearching {
            laterSwitch
        } else if Platform.isMac || Platform.isPad {
            GlassSwitch(
                selection: $model.unreadOnly,
                choices: [(false, model.listTitle), (true, unreadSegment)]
            )
            .frame(maxWidth: MinusEmailSwitchWidth.widest.value)
            .disabled(model.isSearching)
            .accessibilityLabel("Show all mail or only unread")
        } else {
            systemUnreadSwitch
        }
    }

    /// Under Later: the mail that comes back, and the messages that go out.
    @ViewBuilder
    private var laterSwitch: some View {
        if Platform.isMac || Platform.isPad {
            GlassSwitch(
                selection: $model.showsScheduled,
                choices: [(false, "Snoozed"), (true, scheduledSegment)]
            )
            .frame(maxWidth: MinusEmailSwitchWidth.widest.value)
            .accessibilityLabel("Show snoozed mail or scheduled messages")
        } else {
            Picker("Show", selection: $model.showsScheduled) {
                Text("Snoozed").tag(false)
                Text(scheduledSegment).tag(true)
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .frame(minWidth: MinusEmailSwitchWidth.narrowest, maxWidth: MinusEmailSwitchWidth.widest.value)
            .accessibilityLabel("Show snoozed mail or scheduled messages")
        }
    }

    private var scheduledSegment: String {
        let waiting = model.queueItems.count
        return waiting > 0 ? "Scheduled · \(waiting)" : "Scheduled"
    }

    private var systemUnreadSwitch: some View {
        Picker("Show", selection: $model.unreadOnly) {
            Text(model.listTitle).tag(false)
            Text(unreadSegment).tag(true)
        }
        .pickerStyle(.segmented)
        .labelsHidden()
        // Wide enough that "Unread · 11" keeps clear of the rounded ends.
        .frame(minWidth: MinusEmailSwitchWidth.narrowest, maxWidth: MinusEmailSwitchWidth.widest.value)
        .disabled(model.isSearching)
        .accessibilityLabel("Show all mail or only unread")
    }

    private var unreadSegment: String {
        guard let unread = model.listUnreadLabel else {
            return "Unread"
        }
        return "Unread · \(unread)"
    }

    /// The Mac's bar over the list: the same controls as the phone's, drawn
    /// here so that the buttons, the search field and the rows share one
    /// margin on each side.
    var macSearchShown: Bool {
        macSearchOpen || !model.query.isEmpty
    }

    /// What sits over the list: the Mac's own bar, an iPad's, or on a phone
    /// the search field while a search is on, under the system's bar and
    /// to the margin the rows keep.
    @ViewBuilder
    var topInset: some View {
        if Platform.isMac {
            macBar
        } else if Platform.isPad {
            padBar
        } else if macSearchShown {
            searchField
                .padding(.horizontal, Platform.listMargin)
                .padding(.vertical, MinusEmailSpacing.sm)
                .background(palette.background.color)
        }
    }

    /// The search field, the same on every device: it comes out over the
    /// list, what is found takes the list's place, and Escape puts it away.
    /// A touch screen has no Escape, so the field brings a Cancel with it.
    var searchField: some View {
        HStack(spacing: MinusEmailSpacing.md) {
            HStack(spacing: MinusEmailSpacing.sm) {
                Image(systemName: "magnifyingglass")
                    .foregroundColor(palette.textSecondary.color)
                TextField("Search mail", text: $model.query)
                    .textFieldStyle(.plain)
                    .minusEmailType(MinusEmailTypography.callout)
                    .autocorrectionDisabled()
                    .focused($macSearchFocused)
                    #if os(macOS)
                    // Escape in the field ends the search and leaves the field.
                    .onExitCommand { closeMacSearch() }
                    #else
                    .textInputAutocapitalization(.never)
                    .submitLabel(.search)
                    // The same, from a keyboard attached to an iPad or an
                    // iPhone.
                    .onKeyPress(.escape) {
                        closeMacSearch()
                        return .handled
                    }
                    #endif
                    // Left empty, it is put away.
                    .onChange(of: macSearchFocused) { _, focused in
                        if !focused, model.query.isEmpty {
                            macSearchOpen = false
                        }
                    }
                if !model.query.isEmpty {
                    Button {
                        closeMacSearch()
                    } label: {
                        Image(systemName: "xmark.circle.fill")
                            .foregroundColor(palette.textTertiary.color)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Clear the search")
                }
            }
            .padding(.horizontal, MinusEmailSpacing.md)
            .frame(height: MinusEmailControlSize.medium)
            .macSearchField(palette)
            if !Platform.isMac {
                Button("Cancel") {
                    closeMacSearch()
                }
                .buttonStyle(.plain)
                .minusEmailType(MinusEmailTypography.body)
                .foregroundColor(palette.accent.color)
            }
        }
    }

    var macBar: some View {
        VStack(spacing: MinusEmailSpacing.sm) {
            ZStack {
                HStack(spacing: MinusEmailSpacing.sm) {
                    if selection == nil {
                        MacBarButton(systemImage: "line.3.horizontal", label: "Mailboxes") {
                            model.isMailboxMenuPresented = true
                        }
                        Spacer(minLength: 0)
                        if accounts.accounts.count > 1 {
                            AccountSwitcher(isOpen: $accountMenuOpen)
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
                        MacBarButton(systemImage: "xmark", label: "Stop selecting") {
                            selection = nil
                        }
                    }
                }
                if let picked = selection {
                    Text(picked.isEmpty ? "Select" : "\(picked.count) selected")
                        .minusEmailType(MinusEmailTypography.callout)
                        .fontWeight(.semibold)
                        .foregroundColor(palette.textPrimary.color)
                } else {
                    unreadSwitch
                        .padding(.horizontal, MacBar.buttonSize + MinusEmailSpacing.sm)
                }
            }
            if macSearchShown {
                searchField
            }
        }
        .padding(.horizontal, MacBar.margin)
        .padding(.top, MacBar.topPadding)
        .padding(.bottom, MacBar.bottomPadding)
        .background(MacBarBackground(floating: true))
    }
}
