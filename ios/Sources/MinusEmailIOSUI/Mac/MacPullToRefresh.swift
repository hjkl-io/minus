import MinusEmailDesign
import MinusEmailIOS
import SwiftUI

#if canImport(UIKit)
import UIKit
#elseif canImport(AppKit)
import AppKit
#endif

#if os(macOS)
/// How far a screen has been pulled down past its top, and the refresh
/// that pull sets off. The scrolling view reports to it; the screen draws
/// from it.
@MainActor
final class MacPull: ObservableObject {
    @Published private(set) var distance: CGFloat = 0
    @Published private(set) var refreshing = false
    var action: (@Sendable () async -> Void)?
    /// One refresh for each pull: false until the content is let go.
    private var armed = true

    /// How far past its top the content must be pulled.
    static let threshold: CGFloat = 52

    func pulled(_ points: CGFloat) {
        let points = max(0, points)
        if abs(points - distance) >= 1 || (points == 0) != (distance == 0) {
            distance = points
        }
        if points < 4 {
            armed = true
        }
        guard points >= Self.threshold, armed, !refreshing else { return }
        armed = false
        refreshing = true
        Task { @MainActor in
            await action?()
            // Long enough to be seen when the answer is instant.
            try? await Task.sleep(nanoseconds: 500_000_000)
            refreshing = false
        }
    }
}

private struct MacPullKey: EnvironmentKey {
    static let defaultValue: MacPull? = nil
}

extension EnvironmentValues {
    var macPull: MacPull? {
        get { self[MacPullKey.self] }
        set { self[MacPullKey.self] = newValue }
    }
}

struct MacPullToRefresh: ViewModifier {
    let action: @Sendable () async -> Void
    @Environment(\.minusEmailPalette) private var palette
    @StateObject private var pull = MacPull()

    func body(content: Content) -> some View {
        content
            .environment(\.macPull, pull)
            .overlay(alignment: .top) {
                // An arrow that fills in as the pull nears the point where
                // it refreshes, then the wheel while it does.
                Group {
                    if pull.refreshing {
                        ProgressView()
                            .controlSize(.small)
                    } else if pull.distance > MinusEmailSpacing.xs {
                        Image(systemName: "arrow.down")
                            .symbolSize(MinusEmailIconSize.small, weight: .semibold)
                            .foregroundColor(palette.textSecondary.color)
                            .opacity(min(1, Double(pull.distance / MacPull.threshold)))
                    }
                }
                .frame(width: MinusEmailControlSize.small, height: MinusEmailControlSize.small)
                .padding(.top, MinusEmailSpacing.xs)
                .allowsHitTesting(false)
            }
            .onAppear { pull.action = action }
    }
}

/// Sits in the content of a scrolling view and tells the screen's pull how
/// far the content has been stretched past its top.
struct MacPullAnchor: NSViewRepresentable {
    let pull: MacPull?

    func makeNSView(context: Context) -> Anchor {
        Anchor()
    }

    func updateNSView(_ view: Anchor, context: Context) {
        view.pull = pull
        view.attachSoon()
    }

    final class Anchor: NSView {
        weak var pull: MacPull?
        private weak var watched: NSClipView?
        private var watch: NSObjectProtocol?

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            attachSoon()
        }

        /// Once the view has its place among the others.
        func attachSoon() {
            DispatchQueue.main.async { [weak self] in
                MainActor.assumeIsolated { self?.attach() }
            }
        }

        private func attach() {
            guard window != nil, let scroll = enclosingScrollView else {
                detach()
                return
            }
            let clip = scroll.contentView
            guard clip !== watched else { return }
            detach()
            clip.postsBoundsChangedNotifications = true
            watched = clip
            watch = NotificationCenter.default.addObserver(
                forName: NSView.boundsDidChangeNotification,
                object: clip,
                queue: .main
            ) { [weak self, weak scroll] _ in
                MainActor.assumeIsolated {
                    guard let self, let scroll else { return }
                    self.pull?.pulled(Self.overscroll(of: scroll))
                }
            }
        }

        private func detach() {
            if let watch {
                NotificationCenter.default.removeObserver(watch)
            }
            watch = nil
            watched = nil
        }

        /// How far the content's top has come down from where it rests.
        private static func overscroll(of scroll: NSScrollView) -> CGFloat {
            let clip = scroll.contentView
            let top = scroll.contentInsets.top
            if clip.isFlipped {
                return -(clip.bounds.minY + top)
            }
            guard let document = scroll.documentView else { return 0 }
            return clip.bounds.maxY - (document.frame.maxY + top)
        }
    }
}

struct MacPullAnchorModifier: ViewModifier {
    @Environment(\.macPull) private var pull

    func body(content: Content) -> some View {
        content.background(
            MacPullAnchor(pull: pull)
                .frame(width: 0, height: 0)
                .accessibilityHidden(true)
        )
    }
}
#endif
