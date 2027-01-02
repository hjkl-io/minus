import MinusEmailDesign
import MinusEmailIOS
import SwiftUI

/// The app's main screens. Moving between them happens only from the bar at
/// the bottom of a main screen: a thread, once open, has no such bar. The
/// settings and what is waiting to be sent open from the panel of mailboxes.
public enum MobileTab: Hashable, CaseIterable, Sendable {
    case mail
    case calendar

    var title: String {
        switch self {
        case .mail: return "Mail"
        case .calendar: return "Calendar"
        }
    }

    var systemImage: String {
        switch self {
        case .mail: return "tray"
        case .calendar: return "calendar"
        }
    }
}

/// The main screens and the app's own bar for moving between them.
///
/// The bar is drawn here rather than by a `TabView`: the system's bar could
/// not be made shorter, kept its titles for the tabs that were not selected,
/// and stayed on screen over an open thread.
struct MainTabView: View {
    @EnvironmentObject private var model: MobileAppModel
    @Environment(\.minusEmailPalette) private var palette

    /// A screen is built when first shown and kept from then on, so going
    /// back to it finds it as it was left.
    @State private var visited: Set<MobileTab> = [.mail]
    @State private var keyboardShown = false

    init() {
        #if canImport(UIKit)
        _ = SwitchTitles.styled
        #endif
    }

    var body: some View {
        ZStack {
            ForEach(MobileTab.allCases, id: \.self) { tab in
                if visited.contains(tab) || model.tab == tab {
                    screen(tab)
                        .thinScrollBars()
                        .opacity(model.tab == tab ? 1 : 0)
                        .allowsHitTesting(model.tab == tab)
                        .accessibilityHidden(model.tab != tab)
                }
            }
        }
        .tint(palette.accent.color)
        .onChange(of: model.tab, initial: true) { _, tab in
            visited.insert(tab)
        }
        .safeAreaInset(edge: .bottom, spacing: 0) {
            VStack(spacing: 0) {
                // An open thread shows the banner itself, under its own
                // bars. Here it would cover them.
                if !threadCoversScreen {
                    RetractBannerView()
                }
                if showsBar {
                    bar
                }
            }
        }
        #if canImport(UIKit)
        // The bar would otherwise ride up on top of the keyboard.
        .onReceive(NotificationCenter.default.publisher(for: UIResponder.keyboardWillShowNotification)) { _ in
            keyboardShown = true
        }
        .onReceive(NotificationCenter.default.publisher(for: UIResponder.keyboardWillHideNotification)) { _ in
            keyboardShown = false
        }
        #endif
        .overlay(alignment: .leading) {
            edgeSwipe
        }
        // Over the bar too, so the panel reads as a layer above the app.
        .overlay {
            MailboxMenu()
        }
        .background {
            KeyboardShortcutLayer()
        }
    }

    /// Only on a main screen: not over an open thread, a selection in the
    /// list (which has its own bar there), or the keyboard.
    private var showsBar: Bool {
        !keyboardShown && !model.isSelectingThreads && (model.tab != .mail || !threadCoversScreen)
    }

    /// An open thread takes the whole screen, except on the Mac, where it
    /// opens beside the list.
    private var threadCoversScreen: Bool {
        !model.path.isEmpty && !Platform.isMac
    }

    @ViewBuilder
    private func screen(_ tab: MobileTab) -> some View {
        switch tab {
        case .mail: InboxScreen()
        // Built for one account: in the combined inbox the account under
        // the screens changes, and these start again for the new one.
        case .calendar: CalendarScreen().id(model.accountKey)
        }
    }

    /// The bar fills an iPhone's width. On the wider screens it keeps to
    /// the width of its icons.
    private var barWidth: CGFloat {
        #if canImport(UIKit)
        if UIDevice.current.userInterfaceIdiom == .phone {
            return .infinity
        }
        #endif
        return MinusEmailMaxWidth.tabBar.value
    }

    /// A button of the bar that does something instead of showing a screen.
    private func barButton(_ systemImage: String, label: String, action: @escaping () -> Void) -> some View {
        Button {
            Haptics.light()
            action()
        } label: {
            Image(systemName: systemImage)
                .symbolSize(MinusEmailBar.tabSymbol)
                .foregroundColor(palette.textSecondary.color)
                .frame(maxWidth: .infinity)
                .frame(height: MinusEmailBar.tallHeight.value)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(label)
    }

    /// A strip down the leading edge of the list, on a touch screen: a
    /// swipe that starts there and goes inwards opens the mailboxes. A
    /// swipe that starts on a row is the row's own.
    @ViewBuilder
    private var edgeSwipe: some View {
        if !Platform.isMac, model.tab == .mail, model.path.isEmpty,
           !model.isSelectingThreads, !model.isMailboxMenuPresented {
            Color.clear
                .frame(width: MinusEmailSpacing.xl)
                .frame(maxHeight: .infinity)
                .contentShape(Rectangle())
                .gesture(
                    DragGesture(minimumDistance: 12)
                        .onEnded { value in
                            let moved = value.translation
                            if moved.width > 36, abs(moved.width) > abs(moved.height) {
                                model.isMailboxMenuPresented = true
                            }
                        }
                )
                // Clear of the bar's button, which is in that corner.
                .padding(.top, MinusEmailControlSize.large + MinusEmailSpacing.md)
                .accessibilityHidden(true)
        }
    }

    /// Icons only, in a glass capsule that floats over the screen. Halfway
    /// in height between the system's bar and the first one drawn here, and
    /// a little taller than the bars under an open thread. The screens come
    /// first, then search and the button for a new message, which are not
    /// screens and are never the selected one. Search brings out the field
    /// over the list, which is put away again with Escape or its Cancel.
    private var bar: some View {
        HStack(spacing: 0) {
            ForEach(MobileTab.allCases, id: \.self) { tab in
                let selected = model.tab == tab
                Button {
                    Haptics.light()
                    model.tab = tab
                } label: {
                    Image(systemName: tab.systemImage)
                        .symbolVariant(selected ? .fill : .none)
                        .symbolSize(MinusEmailBar.tabSymbol)
                        .foregroundColor(selected ? palette.accent.color : palette.textSecondary.color)
                        .frame(maxWidth: .infinity)
                        .frame(height: MinusEmailBar.tallHeight.value)
                        .background(
                            Capsule()
                                .fill(selected ? palette.selection.color : Color.clear)
                                .padding(MinusEmailSpacing.xxs)
                        )
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(tab.title)
                .accessibilityAddTraits(selected ? .isSelected : [])
            }
            barButton("magnifyingglass", label: "Search") {
                model.tab = .mail
                // The field comes out over the list, once the list is the
                // screen on show.
                DispatchQueue.main.async { model.keyRequest = .search }
            }
            barButton("square.and.pencil", label: "New message") {
                model.beginCompose()
            }
        }
        .frame(maxWidth: barWidth)
        .glassBar(palette)
        .padding(.horizontal, MinusEmailSpacing.xxxl)
        .padding(.top, MinusEmailSpacing.xs)
        // A Mac window has no strip under the bar, as the phone has for
        // its home indicator, so the bar brings its own room.
        .padding(.bottom, Platform.isMac ? MacBar.footPadding : MinusEmailSpacing.xxs)
    }
}

#if canImport(UIKit)
import UIKit

/// The switches in the top bars (Inbox and Unread; Day, Week and Month) show
/// the chosen side in a heavier weight, so it reads without the highlight.
@MainActor
enum SwitchTitles {
    /// Set once: the appearance applies to every switch made afterwards.
    static let styled: Void = {
        let size = UIFont.preferredFont(forTextStyle: .subheadline).pointSize
        let switches = UISegmentedControl.appearance()
        switches.setTitleTextAttributes(
            [.font: UIFont.systemFont(ofSize: size, weight: .regular)],
            for: .normal
        )
        switches.setTitleTextAttributes(
            [.font: UIFont.systemFont(ofSize: size, weight: .semibold)],
            for: .selected
        )
    }()
}
#endif

struct LaunchView: View {
    @Environment(\.minusEmailPalette) private var palette

    var body: some View {
        VStack(spacing: MinusEmailSpacing.lg) {
            Text("Minus")
                .minusEmailType(MinusEmailTypography.title)
                .foregroundColor(palette.textPrimary.color)
            ProgressView()
                .tint(palette.accent.color)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .minusEmailScreenBackground(palette)
    }
}

public struct MinusEmailRootView: View {
    @EnvironmentObject private var model: MobileAppModel
    @EnvironmentObject private var accounts: MobileAccountsModel
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.scenePhase) private var scenePhase
    @AppStorage(Appearance.key) private var appearance = Appearance.system.rawValue

    public init() {}

    private var palette: MinusEmailPalette {
        colorScheme == .dark ? .dark : .light
    }

    public var body: some View {
        Group {
            switch model.phase {
            case .launching:
                LaunchView()
            case .signedOut:
                SignInScreen()
            case .ready:
                if Platform.isMac {
                    MacMainView()
                } else {
                    MainTabView()
                }
            }
        }
        .environment(\.minusEmailPalette, palette)
        .tint(palette.accent.color)
        .minusEmailScreenBackground(palette)
        .preferredColorScheme(Appearance(stored: appearance).colorScheme)
        #if os(macOS)
        // The window has no bar of its own: each screen draws one.
        .toolbar(.hidden, for: .windowToolbar)
        #endif
        .thinScrollBars()
        // A link to write to someone, from another app or from a message.
        .onOpenURL { url in
            if !model.open(widgetLink: url) {
                model.beginCompose(mailto: url)
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: .minusEmailMailto)) { note in
            if let url = note.object as? URL {
                model.beginCompose(mailto: url)
            }
        }
        .onChange(of: model.phase == .ready) { _, ready in
            if ready {
                model.composePendingMailto()
            }
        }
        .writingSheet(isPresented: $model.isComposerPresented) {
            ReplyComposerScreen()
                .macSheetSize(width: MinusEmailSheetWidth.wide, height: MinusEmailSheetHeight.tall)
                .environment(\.minusEmailPalette, palette)
        }
        // A reminder of an event was tapped.
        .onReceive(NotificationCenter.default.publisher(for: .minusEmailShowCalendar)) { note in
            if let key = note.object as? String, key != accounts.currentKey {
                accounts.show(key)
            }
            accounts.current.showCalendar()
        }
        .onAppear {
            accounts.start()
        }
        .onChange(of: scenePhase) { _, phase in
            // Every account, not only the one on screen.
            switch phase {
            case .active: accounts.scenePhaseChanged(.active)
            case .inactive: accounts.scenePhaseChanged(.inactive)
            case .background: accounts.scenePhaseChanged(.background)
            @unknown default: break
            }
        }
        .alert("Something needs attention", isPresented: errorBinding) {
            Button("OK") { model.clearError() }
        } message: {
            Text(model.errorMessage ?? "")
        }
    }

    private var errorBinding: Binding<Bool> {
        Binding(
            get: { model.errorMessage != nil },
            set: { presented in
                if !presented {
                    model.clearError()
                }
            }
        )
    }
}

extension Notification.Name {
    /// A `mailto:` link was followed inside a message: its URL is the object.
    static let minusEmailMailto = Notification.Name("minus.mailto")
    /// A reminder of an event was tapped: the account's key is the object.
    static let minusEmailShowCalendar = Notification.Name("minus.showCalendar")
}
