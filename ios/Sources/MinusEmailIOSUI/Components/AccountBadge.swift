import MinusEmailCore
import MinusEmailDesign
import MinusEmailIOS
import SwiftUI
#if canImport(UIKit)
import UIKit
#elseif canImport(AppKit)
import AppKit
#endif

extension MobileAccountColor {
    var color: Color {
        MinusEmailRGB(hex: hex).color
    }
}

/// An account as a round badge: its picture when it has one, otherwise its
/// first letter on its colour. The one on show has a ring around it.
struct AccountBadge: View {
    @Environment(\.minusEmailPalette) private var palette
    let title: String
    let color: MobileAccountColor
    let photo: URL?
    var size = MinusEmailAvatarSize.large
    var selected = false
    /// The room around the picture for the ring of the one on show. None
    /// where the badge stands in for a button of a bar and is never ringed.
    var inset = MinusEmailFocus.ringOffset

    var body: some View {
        Group {
            if let photo {
                AsyncImage(url: photo) { phase in
                    if let image = phase.image {
                        image.resizable().scaledToFill()
                    } else {
                        letter
                    }
                }
            } else {
                letter
            }
        }
        .frame(width: size, height: size)
        .clipShape(Circle())
        .padding(inset)
        .overlay(
            Circle().stroke(selected ? color.color : Color.clear, lineWidth: MinusEmailFocus.ringWidth)
        )
        .contentShape(Circle())
    }

    private var letter: some View {
        Text(MobileAccountLook.initial(of: title))
            .font(.system(size: size * 0.42, weight: .semibold))
            .foregroundColor(.white)
            .frame(width: size, height: size)
            .background(color.color)
    }
}

extension AccountBadge {
    init(_ account: MobileAccountsModel.Account, size: CGFloat = 38, selected: Bool = false, inset: CGFloat = 3) {
        self.init(
            title: account.title, color: account.color, photo: account.photo,
            size: size, selected: selected, inset: inset
        )
    }
}

/// In the list's top corner once there are several accounts: whose mail is
/// on show. On a phone or an iPad a tap goes to the next one in a round:
/// every inbox as one list, then each account, then all of them again. On
/// the Mac it opens a list of them, drawn inside the window.
struct AccountSwitcher: View {
    @EnvironmentObject private var model: MobileAppModel
    @EnvironmentObject private var accounts: MobileAccountsModel
    @Environment(\.minusEmailPalette) private var palette
    /// The same size as the button for the mailboxes across the bar from
    /// it. On the Mac that is the bar's round button, and the picture
    /// fills it. On a phone or an iPad the system draws the same glass
    /// round both, and the picture sits inside it as that button's icon
    /// does.
    var size = Platform.isMac ? MacBar.buttonSize : MinusEmailControlSize.small
    private var inset: CGFloat { Platform.isMac ? 0 : MinusEmailFocus.ringOffset }
    /// The Mac's list of accounts is open.
    var isOpen: Binding<Bool> = .constant(false)

    var body: some View {
        Button {
            if Platform.isMac {
                isOpen.wrappedValue.toggle()
            } else {
                Haptics.light()
                accounts.showNextInRound()
            }
        } label: {
            face
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Accounts")
        .accessibilityValue(accounts.showsAllInboxes ? "All Inboxes" : model.accountTitle)
        .accessibilityHint(Platform.isMac ? "Shows the accounts" : "Shows the next account")
    }

    @ViewBuilder
    private var face: some View {
        if accounts.showsAllInboxes {
            AllInboxesBadge(size: size, inset: inset, asBarButton: Platform.isMac)
        } else if let account = accounts.accounts.first(where: { $0.id == accounts.currentKey }) {
            AccountBadge(account, size: size, inset: inset)
        } else {
            AccountBadge(title: model.accountTitle, color: model.accountColor, photo: nil, size: size, inset: inset)
        }
    }
}

/// Every inbox as one list, as a badge among the accounts' own.
struct AllInboxesBadge: View {
    @Environment(\.minusEmailPalette) private var palette
    var size = MinusEmailControlSize.small
    var inset = MinusEmailFocus.ringOffset
    /// Drawn as one of the Mac bar's round buttons, beside which it sits.
    var asBarButton = false

    var body: some View {
        if asBarButton {
            Image(systemName: "tray.full")
                .barSymbol(palette)
                .frame(width: size, height: size)
                .contentShape(Circle())
                .glassBar(palette)
        } else {
            Image(systemName: "tray.full")
                .font(.system(size: size * 0.46, weight: .medium))
                .foregroundColor(palette.textPrimary.color)
                .frame(width: size, height: size)
                .background(Circle().fill(palette.surface.color))
                .overlay(Circle().stroke(palette.separator.color, lineWidth: MinusEmailLine.thin))
                .padding(inset)
                .contentShape(Circle())
        }
    }
}

/// The Mac's list of accounts, under the badge that opens it: every inbox
/// as one, each account with its picture, and the way to add another. It is
/// drawn by the list's own screen, so it never reaches past the window.
struct AccountMenuPanel: View {
    @EnvironmentObject private var accounts: MobileAccountsModel
    @Environment(\.minusEmailPalette) private var palette
    @Binding var isOpen: Bool

    private static let badge = MinusEmailAvatarSize.medium

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            row(
                title: "All Inboxes",
                detail: nil,
                chosen: accounts.showsAllInboxes
            ) {
                AllInboxesBadge(size: Self.badge)
            } action: {
                accounts.showAllInboxes()
            }
            ForEach(accounts.accounts) { account in
                row(
                    title: account.title,
                    detail: account.title == account.label ? nil : account.label,
                    chosen: !accounts.showsAllInboxes && account.id == accounts.currentKey
                ) {
                    AccountBadge(account, size: Self.badge)
                } action: {
                    accounts.show(account.id)
                }
            }
            if accounts.canAddAccount {
                Divider()
                    .padding(.vertical, MinusEmailSpacing.xs)
                row(title: "Add Account", detail: nil, chosen: false) {
                    Image(systemName: "plus")
                        .symbolSize(MinusEmailIconSize.small, weight: .medium)
                        .foregroundColor(palette.textSecondary.color)
                        .frame(width: Self.badge, height: Self.badge)
                        .padding(MinusEmailFocus.ringOffset)
                } action: {
                    accounts.beginAdding()
                }
            }
        }
        .padding(MinusEmailSpacing.xs)
        .background(
            RoundedRectangle(cornerRadius: MinusEmailRadius.large, style: .continuous)
                .fill(palette.surfaceElevated.color)
        )
        .overlay(
            RoundedRectangle(cornerRadius: MinusEmailRadius.large, style: .continuous)
                .stroke(palette.separator.color, lineWidth: MinusEmailLine.thin)
        )
        .shadow(MinusEmailShadow.menu)
        .accessibilityAddTraits(.isModal)
        .accessibilityAction(.escape) { isOpen = false }
    }

    private func row<Face: View>(
        title: String,
        detail: String?,
        chosen: Bool,
        @ViewBuilder face: () -> Face,
        action: @escaping () -> Void
    ) -> some View {
        Button {
            isOpen = false
            action()
        } label: {
            HStack(spacing: MinusEmailSpacing.sm) {
                face()
                VStack(alignment: .leading, spacing: 0) {
                    Text(title)
                        .minusEmailType(MinusEmailTypography.callout)
                        .foregroundColor(palette.textPrimary.color)
                        .lineLimit(1)
                    if let detail {
                        Text(detail)
                            .minusEmailType(MinusEmailTypography.caption)
                            .foregroundColor(palette.textSecondary.color)
                            .lineLimit(1)
                    }
                }
                Spacer(minLength: MinusEmailSpacing.sm)
                if chosen {
                    Image(systemName: "checkmark")
                        .symbolSize(MinusEmailIconSize.tiny, weight: .semibold)
                        .foregroundColor(palette.accent.color)
                }
            }
            .padding(.horizontal, MinusEmailSpacing.xs)
            .padding(.vertical, MinusEmailSpacing.xxs)
            .frame(maxWidth: .infinity, alignment: .leading)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(chosen ? .isSelected : [])
    }
}

/// Puts the Mac's list of accounts over the list of mail, under the badge
/// in the bar's corner. It is part of that screen, so it stays inside the
/// window however narrow that is. A click anywhere else closes it.
struct AccountMenuOverlay: ViewModifier {
    @EnvironmentObject private var accounts: MobileAccountsModel
    @Binding var isOpen: Bool

    func body(content: Content) -> some View {
        content
            .overlay(alignment: .topTrailing) {
                if Platform.isMac, isOpen {
                    ZStack(alignment: .topTrailing) {
                        Color.clear
                            .contentShape(Rectangle())
                            .onTapGesture { isOpen = false }
                        AccountMenuPanel(isOpen: $isOpen)
                            .frame(maxWidth: MinusEmailMaxWidth.menu)
                            .padding(.top, MacBar.topPadding + MacBar.buttonSize + MinusEmailSpacing.xxs)
                            .padding(.horizontal, MacBar.margin)
                            .padding(.bottom, MacBar.margin)
                    }
                    .transition(.opacity)
                }
            }
            .animation(.easeOut(duration: MinusEmailMotion.quick), value: isOpen)
            .onChange(of: accounts.accounts.count) { _, _ in isOpen = false }
    }
}

/// Down the trailing edge of a row in the combined inbox: a line in the
/// colour of the account the row belongs to, the full height of the row, so
/// the lines of neighbouring rows join into one.
struct AccountEdge: View {
    let color: MobileAccountColor?

    var body: some View {
        if let color {
            Rectangle()
                .fill(color.color)
                .frame(width: MinusEmailMark.edge)
                .accessibilityHidden(true)
        }
    }
}

/// The photo behind an empty inbox. One a week: fetched once, kept on the
/// device, and the week before's thrown away.
@MainActor
final class InboxPhoto: ObservableObject {
    static let shared = InboxPhoto()

    @Published private(set) var image: Image?
    private var shownName: String?
    private var task: Task<Void, Never>?

    private static var folder: URL {
        FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
    }

    func load(now: Date = Date()) {
        let name = MobileWeeklyPhoto.fileName(for: now)
        guard name != shownName, task == nil, let url = MobileWeeklyPhoto.url(for: now) else { return }
        let file = Self.folder.appendingPathComponent(name)
        task = Task { [weak self] in
            let data = await Self.photo(at: file, from: url)
            guard let self else { return }
            self.task = nil
            if let data, let image = Self.image(from: data) {
                self.image = image
                self.shownName = name
            }
        }
    }

    /// The photo's bytes: from the device when it has them, else fetched
    /// and kept.
    private nonisolated static func photo(at file: URL, from url: URL) async -> Data? {
        if let kept = try? Data(contentsOf: file), !kept.isEmpty {
            return kept
        }
        var request = URLRequest(url: url)
        request.timeoutInterval = 30
        guard let (data, response) = try? await URLSession.shared.data(for: request),
              (response as? HTTPURLResponse)?.statusCode == 200, !data.isEmpty
        else { return nil }
        // Last week's goes when this week's has come.
        let folder = file.deletingLastPathComponent()
        let old = (try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []
        for name in old where name.hasPrefix("inbox-zero-") && name != file.lastPathComponent {
            try? FileManager.default.removeItem(at: folder.appendingPathComponent(name))
        }
        try? data.write(to: file, options: .atomic)
        return data
    }

    private static func image(from data: Data) -> Image? {
        #if canImport(UIKit)
        return UIImage(data: data).map { Image(uiImage: $0) }
        #else
        return NSImage(data: data).map { Image(nsImage: $0) }
        #endif
    }
}

/// The week's photo over the whole list, darkened so that words on it read.
struct InboxPhotoBackground: View {
    @ObservedObject private var photo = InboxPhoto.shared

    var body: some View {
        Color.clear
            .overlay {
                if let image = photo.image {
                    image
                        .resizable()
                        .scaledToFill()
                        .overlay(MinusEmailPalette.light.scrim.color)
                        .transition(.opacity)
                }
            }
            .clipped()
            .ignoresSafeArea(.container, edges: .vertical)
            .animation(.easeOut(duration: MinusEmailMotion.maximum), value: photo.image != nil)
            .allowsHitTesting(false)
            .accessibilityHidden(true)
            .onAppear { photo.load() }
    }
}
