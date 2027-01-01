import MinusEmailCore
import MinusEmailDesign
import MinusEmailIOS
import SwiftUI

/// The accounts, and the mailboxes and labels of the one on show, in a panel
/// that slides in from the leading edge and covers the whole screen. It
/// opens from the list's button or a swipe in from that edge, and goes with
/// its close button, the Escape key or a slide back towards the edge.
struct MailboxMenu: View {
    @EnvironmentObject private var model: MobileAppModel
    @EnvironmentObject private var accounts: MobileAccountsModel
    @Environment(\.minusEmailPalette) private var palette

    /// How far the panel has been pulled back towards the edge it came from.
    @GestureState(resetTransaction: Transaction(animation: .easeOut(duration: MinusEmailMotion.standard)))
    private var pull: CGFloat = 0
    /// A page of the settings is open over them: there the slide back is
    /// that page's own, to the settings.
    @State private var settingsPageIsOpen = false

    var body: some View {
        ZStack(alignment: .leading) {
            if model.isMailboxMenuPresented {
                panel
                    .offset(x: model.isSettingsPresented ? 0 : min(0, pull))
                    .simultaneousGesture(closingDrag)
                    .transition(.move(edge: .leading))
            }
        }
        .animation(.easeOut(duration: MinusEmailMotion.maximum), value: model.isMailboxMenuPresented)
        .onChange(of: model.isMailboxMenuPresented) { _, shown in
            guard !shown else { return }
            // Once it is out of sight it is the mailboxes again.
            Task { @MainActor in
                try? await Task.sleep(nanoseconds: 300_000_000)
                if !model.isMailboxMenuPresented {
                    model.isSettingsPresented = false
                }
            }
        }
    }

    /// A slide towards the leading edge puts the panel away. It follows the
    /// finger, and goes when it has been taken far enough or let go moving.
    /// With the settings showing, the slide is the other way and goes back
    /// to the mailboxes, as their Back button does: the settings came in
    /// from the trailing edge and leave towards it.
    private var closingDrag: some Gesture {
        DragGesture(minimumDistance: 16)
            .updating($pull) { value, pull, _ in
                let moved = value.translation
                if abs(moved.width) > abs(moved.height) {
                    pull = moved.width
                }
            }
            .onEnded { value in
                let moved = value.translation
                guard abs(moved.width) > abs(moved.height) else { return }
                if model.isSettingsPresented {
                    if !settingsPageIsOpen, (moved.width > 90 || value.predictedEndTranslation.width > 240) {
                        model.isSettingsPresented = false
                    }
                } else if moved.width < -90 || value.predictedEndTranslation.width < -240 {
                    model.isMailboxMenuPresented = false
                }
            }
    }

    /// The whole screen: the accounts and the mailboxes, or the settings
    /// in their place.
    private var panel: some View {
        ZStack {
            HStack(spacing: 0) {
                rail
                folders
            }
            if model.isSettingsPresented {
                SettingsScreen(
                    onBack: { model.isSettingsPresented = false },
                    pageOpened: { settingsPageIsOpen = $0 }
                )
                .id(model.accountKey)
                    .background(palette.background.color)
                    .offset(x: settingsPageIsOpen ? 0 : max(0, pull))
                    .transition(.move(edge: .trailing))
            }
        }
        .animation(.easeOut(duration: MinusEmailMotion.maximum), value: model.isSettingsPresented)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background {
            palette.background.color.ignoresSafeArea()
        }
        .accessibilityAddTraits(.isModal)
        .accessibilityAction(.escape) { model.isMailboxMenuPresented = false }
    }

    // MARK: - The accounts

    private static let railWidth: CGFloat = 60
    private static let badgeSize = MinusEmailAvatarSize.large + MinusEmailFocus.ringOffset

    /// Down the leading edge: every account as a round badge, its picture
    /// or its letter on its colour, the one on show with a ring around it;
    /// with several, all of them as one first. Then the way to add one,
    /// and at the foot the settings.
    private var rail: some View {
        VStack(spacing: MinusEmailSpacing.md) {
            if accounts.accounts.count > 1 {
                badge(
                    selected: accounts.showsAllInboxes,
                    label: "All Inboxes"
                ) {
                    Image(systemName: "tray.full")
                        .symbolSize(MinusEmailIconSize.medium)
                } action: {
                    accounts.showAllInboxes()
                }
            }
            ForEach(accounts.accounts) { account in
                let shown = account.id == accounts.currentKey && !accounts.showsAllInboxes
                Button {
                    model.isMailboxMenuPresented = false
                    accounts.show(account.id)
                } label: {
                    AccountBadge(account, size: MinusEmailAvatarSize.large, selected: shown)
                }
                .buttonStyle(.plain)
                .accessibilityLabel(Self.spoken(account))
                .accessibilityAddTraits(shown ? .isSelected : [])
                .overlay(alignment: .topTrailing) {
                    if account.needsReconnect {
                        mark(palette.danger.color)
                    } else if account.unread > 0, !shown {
                        mark(palette.accent.color)
                    }
                }
            }
            if accounts.canAddAccount {
                Button {
                    model.isMailboxMenuPresented = false
                    accounts.beginAdding()
                } label: {
                    Image(systemName: "plus")
                        .symbolSize(MinusEmailIconSize.medium)
                        .foregroundColor(palette.textSecondary.color)
                        .frame(width: Self.badgeSize, height: Self.badgeSize)
                        .overlay(Circle().stroke(palette.separator.color, lineWidth: MinusEmailLine.thin))
                        .contentShape(Circle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Add account")
            }
            Spacer(minLength: MinusEmailSpacing.md)
            Button {
                model.isSettingsPresented = true
            } label: {
                Image(systemName: "gearshape")
                    .symbolSize(MinusEmailIconSize.medium)
                    .foregroundColor(palette.textSecondary.color)
                    .frame(width: Self.badgeSize, height: Self.badgeSize)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Settings")
        }
        .padding(.top, MinusEmailSpacing.lg)
        .padding(.bottom, MinusEmailSpacing.lg)
        .frame(width: Self.railWidth)
        .frame(maxHeight: .infinity)
    }

    private func badge<Face: View>(
        selected: Bool,
        label: String,
        @ViewBuilder face: () -> Face,
        action: @escaping () -> Void
    ) -> some View {
        Button {
            model.isMailboxMenuPresented = false
            action()
        } label: {
            // The same on show or not, as an account's picture is: the one
            // on show has a ring around it, as an account has.
            face()
                .foregroundColor(palette.textPrimary.color)
                .frame(width: MinusEmailAvatarSize.large, height: MinusEmailAvatarSize.large)
                .background(Circle().fill(palette.surface.color))
                .overlay(Circle().stroke(palette.separator.color, lineWidth: MinusEmailLine.thin))
                .padding(MinusEmailFocus.ringOffset)
                .overlay(Circle().stroke(selected ? palette.accent.color : Color.clear, lineWidth: MinusEmailFocus.ringWidth))
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(label)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }

    /// A dot on an account's badge: unread mail, or a sign-in that ran out.
    private func mark(_ color: Color) -> some View {
        Circle()
            .fill(color)
            .frame(width: MinusEmailMark.badge, height: MinusEmailMark.badge)
            .overlay(Circle().stroke(palette.background.color, lineWidth: MinusEmailLine.focus))
            .offset(x: MinusEmailLine.thin, y: -MinusEmailLine.thin)
            .accessibilityHidden(true)
    }

    private static func spoken(_ account: MobileAccountsModel.Account) -> String {
        if account.needsReconnect {
            return "\(account.title), needs signing in again"
        }
        return account.unread > 0 ? "\(account.title), \(account.unread) unread" : account.title
    }

    // MARK: - The mailboxes

    /// Beside the accounts: whose mail this is, then its mailboxes and
    /// labels.
    private var folders: some View {
        let labels = model.labelRows
        return ScrollView {
            VStack(alignment: .leading, spacing: MinusEmailSpacing.xxs) {
                HStack(spacing: MinusEmailSpacing.sm) {
                VStack(alignment: .leading, spacing: MinusEmailSpacing.hairline) {
                    Text(accounts.showsAllInboxes ? "All Inboxes" : model.accountTitle)
                        .minusEmailType(MinusEmailTypography.callout)
                        .fontWeight(.semibold)
                        .foregroundColor(palette.textPrimary.color)
                        .lineLimit(1)
                        .truncationMode(.middle)
                    if let under = headerDetail {
                        Text(under)
                            .minusEmailType(MinusEmailTypography.footnote)
                            .foregroundColor(palette.textSecondary.color)
                            .lineLimit(1)
                            .truncationMode(.middle)
                    }
                }
                .accessibilityElement(children: .combine)
                .accessibilityAddTraits(.isHeader)
                Spacer(minLength: 0)
                Button {
                    model.isMailboxMenuPresented = false
                } label: {
                    Image(systemName: "xmark")
                        .symbolSize(MinusEmailIconSize.medium)
                        .foregroundColor(palette.textSecondary.color)
                        .frame(width: Self.badgeSize, height: Self.badgeSize)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Close mailboxes")
                }
                .padding(.leading, MinusEmailSpacing.md)
                .frame(minHeight: Self.badgeSize)
                .padding(.top, MinusEmailSpacing.lg)
                .padding(.bottom, MinusEmailSpacing.sm)

                ForEach(MobileMailboxView.systemViews, id: \.self) { view in
                    systemRow(view)
                    if view == .inbox, accounts.showsAllInboxes {
                        // The inbox above is everybody's. The lists from
                        // here down are one account's: say whose.
                        caption(model.accountTitle)
                    }
                    if view == .sent {
                        draftsRow
                    }
                }

                if !labels.isEmpty {
                    caption("Labels")

                    ForEach(labels) { label in
                        row(label.view, title: label.view.title, depth: label.depth, count: nil, countLabel: nil)
                    }
                }
            }
            .padding(.trailing, MinusEmailSpacing.sm)
            .padding(.bottom, MinusEmailSpacing.xxl)
        }
        .frame(maxWidth: .infinity)
    }

    /// What is under the name at the head: the address of an account that
    /// goes by a name, or how many accounts the inbox is made of.
    private var headerDetail: String? {
        if accounts.showsAllInboxes {
            return "\(accounts.accounts.count) accounts"
        }
        return model.accountTitle == model.accountLabel ? nil : model.accountLabel
    }

    private func caption(_ text: String) -> some View {
        Text(text)
            .minusEmailType(MinusEmailTypography.caption)
            .foregroundColor(palette.textTertiary.color)
            .lineLimit(1)
            .truncationMode(.middle)
            .padding(.horizontal, MinusEmailSpacing.md)
            .padding(.top, MinusEmailSpacing.xl)
            .padding(.bottom, MinusEmailSpacing.xs)
            .accessibilityAddTraits(.isHeader)
    }

    /// One of the fixed mailboxes. The inbox says how much is unread, and
    /// is everybody's when the accounts are shown as one. Later says how
    /// many messages are waiting to go out.
    @ViewBuilder
    private func systemRow(_ view: MobileMailboxView) -> some View {
        let waiting = model.queueItems.count
        switch view {
        case .inbox:
            row(
                view,
                title: accounts.showsAllInboxes ? "All Inboxes" : view.title,
                depth: 0,
                count: model.unreadBadge,
                countLabel: model.unreadBadge.map { "\($0) unread" }
            )
        case .snoozed where waiting > 0:
            row(
                view,
                title: view.title,
                depth: 0,
                count: "\(waiting)",
                countLabel: waiting == 1 ? "1 waiting to be sent" : "\(waiting) waiting to be sent"
            )
        default:
            row(view, title: view.title, depth: 0, count: nil, countLabel: nil)
        }
    }

    private func row(
        _ view: MobileMailboxView,
        title: String,
        depth: Int,
        count: String?,
        countLabel: String?
    ) -> some View {
        let selected = view == model.mailboxView && !model.isDraftsPresented
        return Button {
            Task { await model.show(view) }
        } label: {
            rowLabel(
                title: title,
                systemImage: view.systemImage,
                selected: selected,
                depth: depth,
                count: count,
                countLabel: countLabel
            )
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }

    /// The messages being written, shown where the list of mail would be.
    private var draftsRow: some View {
        let count = model.drafts.count
        return Button {
            model.showDrafts()
        } label: {
            rowLabel(
                title: "Drafts",
                systemImage: "doc",
                selected: model.isDraftsPresented,
                depth: 0,
                count: count > 0 ? "\(count)" : nil,
                countLabel: count == 1 ? "1 draft" : "\(count) drafts"
            )
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(model.isDraftsPresented ? .isSelected : [])
    }

    private func rowLabel(
        title: String,
        systemImage: String,
        selected: Bool,
        depth: Int,
        count: String?,
        countLabel: String?
    ) -> some View {
        HStack(spacing: MinusEmailSpacing.md) {
            Image(systemName: systemImage)
                .symbolSize(MinusEmailIconSize.medium)
                .foregroundColor(selected ? palette.accent.color : palette.textSecondary.color)
                .frame(width: MinusEmailSpacing.xxl)
                .accessibilityHidden(true)
            // The size of a sender's name in the list.
            Text(title)
                .minusEmailType(MinusEmailTypography.callout)
                .foregroundColor(palette.textPrimary.color)
                .fontWeight(selected ? .semibold : .regular)
                .lineLimit(1)
            Spacer(minLength: MinusEmailSpacing.sm)
            if let count {
                Text(count)
                    .minusEmailType(MinusEmailTypography.footnote)
                    .foregroundColor(palette.textSecondary.color)
                    .accessibilityLabel(countLabel ?? count)
            }
        }
        .padding(.leading, MinusEmailSpacing.md + CGFloat(depth) * MinusEmailSpacing.lg)
        .padding(.trailing, MinusEmailSpacing.md)
        .frame(minHeight: MinusEmailRowHeight.menu.value)
        .background(
            RoundedRectangle(cornerRadius: MinusEmailRadius.large, style: .continuous)
                .fill(selected ? palette.surface.color : Color.clear)
        )
        .contentShape(Rectangle())
    }
}
