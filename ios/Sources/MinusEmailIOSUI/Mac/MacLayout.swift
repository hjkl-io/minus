import MinusEmailDesign
import MinusEmailIOS
import SwiftUI

#if canImport(UIKit)
import UIKit
#elseif canImport(AppKit)
import AppKit
#endif

/// Which shape the app takes. The iPhone and the iPad show one screen at a
/// time; the Mac keeps the list and opens a thread beside it.
///
/// The Mac app is built for the Mac itself and drawn by the Mac's own
/// toolkit, from the same screens as the phone's.
enum Platform {
    #if os(macOS)
    static let isMac = true
    #else
    static let isMac = false
    #endif

    /// An iPad, which shows the phone's screens with more room.
    @MainActor
    static var isPad: Bool {
        #if canImport(UIKit)
        UIDevice.current.userInterfaceIdiom == .pad
        #else
        false
        #endif
    }

    /// From the screen's edge to a row's text in the list. On the phone it
    /// is where the system puts the edge of the search field; the Mac, which
    /// draws its own bar, takes a little more.
    static let listMargin: CGFloat = isMac ? 18 : 22

    /// What to call the device in a sentence: "this Mac".
    @MainActor
    static var deviceName: String {
        if isMac {
            return "Mac"
        }
        #if canImport(UIKit)
        return UIDevice.current.userInterfaceIdiom == .pad ? "iPad" : "iPhone"
        #else
        return "device"
        #endif
    }
}

/// The Mac window: the app's main screens in a column as narrow as a phone,
/// and an open thread in a panel that slides out to its right. The panel
/// closes with its button or the Escape key, and the window goes back to
/// the width it had. The list keeps its width throughout.
struct MacMainView: View {
    @EnvironmentObject private var model: MobileAppModel
    @Environment(\.minusEmailPalette) private var palette

    #if os(macOS)
    @Environment(\.openWindow) private var openWindow
    #endif

    /// The window's width with no thread open, which is the list's width.
    @State private var closedWidth: CGFloat = 0
    /// False from a thread opening until the window is narrow again after
    /// the thread has closed. The list keeps a fixed width for that long,
    /// so the window changing size under it never moves it.
    @State private var settled = true

    private var openThreadID: String? {
        model.path.last
    }

    /// The list's width beside a thread: the window's own, unless the window
    /// was wide enough to hold some of the thread already.
    private var listWidth: CGFloat {
        min(closedWidth, MacWindow.widestList)
    }

    var body: some View {
        GeometryReader { proxy in
            let free = (openThreadID == nil && settled) || closedWidth <= 0
            HStack(spacing: 0) {
                MainTabView()
                    .frame(width: free ? proxy.size.width : listWidth)
                if let threadID = openThreadID {
                    Rectangle()
                        .fill(palette.separator.color)
                        .frame(width: MinusEmailLine.thin)
                        .ignoresSafeArea()
                    NavigationStack {
                        // Its own identity per thread, as in the list's stack.
                        ThreadScreen(threadID: threadID)
                            .id(threadID)
                            .thinScrollBars()
                    }
                    .frame(maxWidth: .infinity)
                }
            }
            .frame(width: proxy.size.width, alignment: .leading)
            .onChange(of: proxy.size.width, initial: true) { _, width in
                if openThreadID == nil, settled {
                    closedWidth = width
                }
            }
            .onChange(of: settled) { _, isSettled in
                if isSettled, openThreadID == nil {
                    closedWidth = proxy.size.width
                }
            }
            .onChange(of: openThreadID == nil) { _, closed in
                if closed {
                    MacWindow.setWidth(closedWidth)
                    MacWindow.remember(closedWidth: 0)
                    Task { @MainActor in
                        // Long enough for the window to have shrunk.
                        try? await Task.sleep(nanoseconds: 450_000_000)
                        if openThreadID == nil {
                            settled = true
                        }
                    }
                } else {
                    settled = false
                    if closedWidth <= 0 {
                        closedWidth = proxy.size.width
                    }
                    MacWindow.setWidth(max(closedWidth, listWidth + 1 + MacWindow.panelWidth))
                    MacWindow.remember(closedWidth: closedWidth)
                }
            }
        }
        #if os(macOS)
        // Up into the strip the window keeps for a title it does not show.
        .ignoresSafeArea(.container, edges: .top)
        #endif
        #if os(macOS)
        .background(MacWindowAnchor())
        #endif
        .onAppear {
            MacWindow.prepare()
            #if os(macOS)
            MacMenuBar.shared.openWindow = { openWindow(id: MacMenuBar.windowID) }
            MacMenuBar.shared.install(model: model)
            #endif
        }
        #if os(macOS)
        // The menus act on the account in front, which All Inboxes changes
        // without drawing the window anew.
        .onChange(of: ObjectIdentifier(model)) { _, _ in
            MacMenuBar.shared.install(model: model)
        }
        #endif
    }
}

/// The Mac's own top bars: the list's and an open thread's have the same
/// margins and the same round buttons, so the two line up across the window.
enum MacBar {
    /// From the window's edge to a button, the search field and a row's
    /// text alike.
    static let margin = Platform.listMargin
    static let buttonSize = MinusEmailBar.buttonSize.value
    /// The Mac's own window shows no title strip and no buttons in it, so
    /// the bars start as far from the window's top edge as from its sides.
    static let topPadding: CGFloat = Platform.isMac ? margin : MinusEmailSpacing.xs
    /// Under the bars at the foot of the window: on the Mac's own app, the
    /// same distance again.
    static let footPadding: CGFloat = Platform.isMac ? margin : MinusEmailSpacing.md
    static let bottomPadding = MinusEmailSpacing.sm
}

/// A round button in one of the Mac's top bars.
struct MacBarButton: View {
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
                .frame(width: MacBar.buttonSize, height: MacBar.buttonSize)
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .glassBar(palette)
        .accessibilityLabel(label)
    }
}

#if os(macOS)
/// Tells the window code which window the layout is in.
private struct MacWindowAnchor: NSViewRepresentable {
    func makeNSView(context: Context) -> Anchor {
        Anchor()
    }

    func updateNSView(_ view: Anchor, context: Context) {}

    final class Anchor: NSView {
        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            if let window {
                MacWindow.own = window
            }
        }
    }
}
#endif

/// The Mac window's frame. Sizes here are in the app's own points; the
/// system's may be scaled, so the ratio is measured from the window.
@MainActor
enum MacWindow {
    /// The list alone, when the app first opens.
    static let listWidth: CGFloat = Platform.isMac ? 380 : 440
    /// The widest the list stays once a thread is open beside it.
    static let widestList: CGFloat = Platform.isMac ? 480 : 600
    /// The room a thread is given.
    static let panelWidth: CGFloat = Platform.isMac ? 640 : 780
    static let narrowest: CGFloat = Platform.isMac ? 320 : 360

    private static let preparedKey = "minus.mac.windowPrepared"
    private static let closedWidthKey = "minus.mac.closedWidth"

    /// Remembers the width to go back to while a thread is open (zero when
    /// none is), so that an app that quit with one open does not start as a
    /// wide list.
    static func remember(closedWidth: CGFloat) {
        UserDefaults.standard.set(Double(closedWidth), forKey: closedWidthKey)
    }

    #if os(macOS)
    /// The window the layout is drawn in, as the layout itself reports it.
    fileprivate static weak var own: NSWindow?

    /// The app's window: the one the layout is in. Before the layout has
    /// said which, the first that is not a sheet or a panel. A guess alone
    /// can land on another window, and the thread then opens in a window
    /// that never widens to show it.
    private static var window: NSWindow? {
        if let own, own.isVisible {
            return own
        }
        return NSApp.windows.first { $0.isVisible && !$0.isSheet && $0.canBecomeMain } ?? NSApp.mainWindow
    }

    /// Once per window: no title over the content, and the narrow width the
    /// first time the app runs. After that the window is as it was left.
    static func prepare() {
        // The window may not be on screen in the same turn the view is.
        Task { @MainActor in
            guard let window else { return }
            window.titleVisibility = .hidden
            window.titlebarAppearsTransparent = true
            window.minSize = NSSize(width: narrowest, height: 480)
            window.tabbingMode = .disallowed

            let defaults = UserDefaults.standard
            let left = CGFloat(defaults.double(forKey: closedWidthKey))
            defaults.set(0.0, forKey: closedWidthKey)
            if !defaults.bool(forKey: preparedKey) {
                defaults.set(true, forKey: preparedKey)
                resize(window, to: listWidth, animated: false)
            } else if left > 0 {
                resize(window, to: left, animated: false)
            }
        }
    }

    /// Makes the window this wide, keeping its left edge where it is unless
    /// that would put its right edge off the screen.
    static func setWidth(_ points: CGFloat) {
        // Not inside the view update that asked for it.
        Task { @MainActor in
            guard let window else { return }
            resize(window, to: points, animated: true)
        }
    }

    private static func resize(_ window: NSWindow, to points: CGFloat, animated: Bool) {
        guard points > 0, !window.styleMask.contains(.fullScreen) else { return }
        var frame = window.frame
        frame.size.width = max(narrowest, points)
        if let visible = window.screen?.visibleFrame, frame.maxX > visible.maxX {
            frame.origin.x = max(visible.minX, visible.maxX - frame.width)
        }
        guard animated else {
            window.setFrame(frame, display: true)
            return
        }
        NSAnimationContext.runAnimationGroup { context in
            context.duration = 0.18
            context.timingFunction = CAMediaTimingFunction(name: .easeOut)
            window.animator().setFrame(frame, display: true)
        }
    }
    #else
    static func prepare() {}
    static func setWidth(_ points: CGFloat) {}
    #endif
}

/// The background of one of the Mac's top bars, up under the window's own
/// strip.
///
/// A floating bar has no background at all: its glass
/// buttons sit over the screen, which scrolls under them and fades out at
/// the top, as under the phone's bars.
struct MacBarBackground: View {
    @Environment(\.minusEmailPalette) private var palette
    var floating = false

    var body: some View {
        if floating, Platform.isMac {
            Color.clear
        } else {
            palette.background.color.ignoresSafeArea(edges: .top)
        }
    }
}

extension View {
    /// A bar on top of a screen, on the Mac and the iPad, to the margins
    /// of the list's bar. The Mac's window has no bar of its own for a
    /// screen to put its buttons in; the iPad's is put away, so that every
    /// screen's buttons are the size and the place of the list's.
    @ViewBuilder
    func macTopBar<Bar: View>(@ViewBuilder _ bar: () -> Bar) -> some View {
        if Platform.isMac || Platform.isPad {
            withoutSystemBarOnPad().safeAreaInset(edge: .top, spacing: 0) {
                bar()
                    .frame(minHeight: MacBar.buttonSize)
                    .frame(maxWidth: .infinity)
                    .padding(.horizontal, MacBar.margin)
                    .padding(.top, MacBar.topPadding)
                    .padding(.bottom, MacBar.bottomPadding)
                    .background(MacBarBackground())
            }
        } else {
            self
        }
    }

    private func withoutSystemBarOnPad() -> some View {
        #if os(iOS)
        toolbar(Platform.isPad ? .hidden : .automatic, for: .navigationBar)
        #else
        self
        #endif
    }

    /// A form in the phone's grouped look, which the Mac would otherwise
    /// lay out in its own two columns.
    @ViewBuilder
    func macGroupedForm() -> some View {
        #if os(macOS)
        formStyle(.grouped)
        #else
        self
        #endif
    }

    /// The size of a sheet on the Mac, where a sheet is only as large as
    /// what is in it asks to be.
    @ViewBuilder
    func macSheetSize(
        width: CGFloat = MinusEmailSheetWidth.regular,
        height: CGFloat = MinusEmailSheetHeight.tall
    ) -> some View {
        #if os(macOS)
        frame(minWidth: width, idealWidth: width, minHeight: height, idealHeight: height)
            .thinScrollBars()
        #else
        self
        #endif
    }
}

extension View {
    /// A menu whose label is all there is to see of it. The Mac otherwise
    /// draws a menu as a button of its own, with a border and an arrow,
    /// around whatever the label is; a touch screen never does.
    @ViewBuilder
    func bareMenu() -> some View {
        #if os(macOS)
        menuStyle(.button)
            .buttonStyle(.plain)
            .menuIndicator(.hidden)
        #else
        self
        #endif
    }
}

extension View {
    /// A menu on a secondary click, on the Mac only: on a touch screen the
    /// same press starts a selection.
    @ViewBuilder
    func macContextMenu<Items: View>(@ViewBuilder _ items: () -> Items) -> some View {
        if Platform.isMac {
            contextMenu(menuItems: items)
        } else {
            self
        }
    }
}

extension View {
    /// Pulling the screen down past its top refreshes it. The phone has
    /// this from the system; the Mac's scrolling has no such thing, so
    /// there the pull is read from how far the trackpad has stretched the
    /// content past its top. The content says so with `pullAnchor()`.
    @ViewBuilder
    func pullToRefresh(_ action: @escaping @Sendable () async -> Void) -> some View {
        #if os(macOS)
        modifier(MacPullToRefresh(action: action))
        #else
        refreshable(action: action)
        #endif
    }
}

extension View {
    /// Marks the content of a scrolling view whose pull refreshes the
    /// screen it is on, for the Mac. The phone's scrolling does it alone.
    @ViewBuilder
    func pullAnchor() -> some View {
        #if os(macOS)
        modifier(MacPullAnchorModifier())
        #else
        self
        #endif
    }
}

/// A switch between a few choices in a top bar the app draws itself, on
/// the Mac and the iPad: a glass capsule with the chosen side a shade
/// darker and its words heavier, and no colour, as the system draws the
/// same switch in a phone's bar. The system's own switch is not used
/// here: outside its own bar its mark swells past the capsule and smears
/// the words under it as it moves. Colour over mail is kept for the bar
/// between the screens.
struct GlassSwitch<Value: Hashable>: View {
    @Environment(\.minusEmailPalette) private var palette
    @Environment(\.isEnabled) private var isEnabled
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Binding var selection: Value
    let choices: [(value: Value, title: String)]

    var body: some View {
        HStack(spacing: 0) {
            ForEach(choices, id: \.value) { choice in
                let selected = choice.value == selection
                Button {
                    selection = choice.value
                } label: {
                    Text(choice.title)
                        .minusEmailType(Platform.isMac ? MinusEmailTypography.footnote : MinusEmailTypography.callout)
                        .fontWeight(selected ? .semibold : .regular)
                        .foregroundColor(palette.textPrimary.color)
                        .lineLimit(1)
                        .frame(maxWidth: .infinity)
                        .frame(height: MacBar.buttonSize)
                        .background(
                            Capsule()
                                .fill(palette.textPrimary.color.opacity(MinusEmailOpacity.tint))
                                .padding(MinusEmailSpacing.xxs)
                                .opacity(selected ? 1 : 0)
                                .animation(reduceMotion ? nil : markFade(arriving: selected), value: selected)
                        )
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(selected ? .isSelected : [])
            }
        }
        .opacity(isEnabled ? 1 : MinusEmailOpacity.disabled)
        .glassBar(palette)
    }

    /// The mark does not travel: it fades from the side left, and only
    /// then onto the side chosen, as the system's switch does in a
    /// phone's bar.
    private func markFade(arriving: Bool) -> Animation {
        arriving
            ? .easeOut(duration: MinusEmailMotion.quick).delay(MinusEmailMotion.quick)
            : .easeIn(duration: MinusEmailMotion.quick)
    }
}

extension View {
    /// On the Mac, the scroll bars of this view's window are the thin ones
    /// that lie over the content and show only while it scrolls, whatever
    /// the system is set to. The always-shown bar takes a strip off the
    /// right of a column laid out to the same margin on both sides.
    @ViewBuilder
    func thinScrollBars() -> some View {
        #if os(macOS)
        background(MacScrollBars().frame(width: 0, height: 0).accessibilityHidden(true))
        #else
        self
        #endif
    }
}

#if os(macOS)
/// Marks a place in a window. When it arrives there, and whenever the
/// system's setting changes, every scrolling view of the window is given
/// the overlay bars.
private struct MacScrollBars: NSViewRepresentable {
    func makeNSView(context: Context) -> Anchor {
        Anchor()
    }

    func updateNSView(_ view: Anchor, context: Context) {
        view.applySoon()
    }

    final class Anchor: NSView {
        private var watch: NSObjectProtocol?

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            if let watch {
                NotificationCenter.default.removeObserver(watch)
                self.watch = nil
            }
            guard window != nil else { return }
            // A scrolling view goes back to the system's style by itself
            // when the setting changes.
            watch = NotificationCenter.default.addObserver(
                forName: NSScroller.preferredScrollerStyleDidChangeNotification,
                object: nil,
                queue: .main
            ) { [weak self] _ in
                MainActor.assumeIsolated { self?.applySoon() }
            }
            applySoon()
        }

        /// Now, and again once views that are made late have been made.
        func applySoon() {
            for delay in [0, 0.3, 1.0] {
                DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self] in
                    MainActor.assumeIsolated { self?.apply() }
                }
            }
        }

        private func apply() {
            guard let root = window?.contentView else { return }
            var pending: [NSView] = [root]
            while let view = pending.popLast() {
                if let scroll = view as? NSScrollView, scroll.scrollerStyle != .overlay {
                    scroll.scrollerStyle = .overlay
                }
                pending.append(contentsOf: view.subviews)
            }
        }
    }
}
#endif
