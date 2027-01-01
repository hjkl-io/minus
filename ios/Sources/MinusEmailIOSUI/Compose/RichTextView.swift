import Foundation
import MinusEmailDesign
import MinusEmailIOS
import SwiftUI
#if canImport(UIKit)
import UIKit
#elseif os(macOS)
import AppKit
#endif

#if canImport(UIKit)
final class RichUITextView: UITextView {
    var onWindow: (@MainActor () -> Void)?

    override func didMoveToWindow() {
        super.didMoveToWindow()
        if window != nil {
            onWindow?()
        }
    }
}

struct RichTextView: UIViewRepresentable {
    @Binding var text: String
    @Binding var html: String?
    let signature: String
    let signatureHTML: String?
    let style: RichStyle
    let heights: ClosedRange<CGFloat>?
    let isEnabled: Bool
    let focus: Binding<Bool>?
    let controller: RichEditorController

    func makeCoordinator() -> Coordinator {
        Coordinator(engine: controller.engine)
    }

    func makeUIView(context: Context) -> RichUITextView {
        let view = RichUITextView(frame: .zero, textContainer: nil)
        view.delegate = context.coordinator
        view.backgroundColor = .clear
        // The system's own bold, italic and underline, and their keys.
        view.allowsEditingTextAttributes = true
        view.textContainerInset = UIEdgeInsets(top: RichMetrics.inset, left: 0, bottom: RichMetrics.inset, right: 0)
        view.textContainer.lineFragmentPadding = 0
        view.font = style.font(bold: false, italic: false)
        view.textColor = style.primary
        view.keyboardDismissMode = .interactive
        view.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        let engine = controller.engine
        engine.style = style
        engine.host = view
        connect()
        engine.load(text: text, html: html, signature: signature, signatureHTML: signatureHTML)

        let coordinator = context.coordinator
        coordinator.view = view
        coordinator.focus = focus
        view.onWindow = { [weak coordinator] in
            coordinator?.applyFocus()
        }
        return view
    }

    func updateUIView(_ view: RichUITextView, context: Context) {
        let engine = controller.engine
        connect()
        if view.isEditable != isEnabled {
            view.isEditable = isEnabled
        }
        if engine.style != style {
            engine.style = style
            // Not the view's own font and colour: setting those flattens
            // every bold and italic in the text.
            engine.restyle()
        }
        if text != engine.lastPlain {
            engine.load(text: text, html: html, signature: signature, signatureHTML: signatureHTML)
        }
        context.coordinator.focus = focus
        context.coordinator.applyFocus()
    }

    func sizeThatFits(_ proposal: ProposedViewSize, uiView: RichUITextView, context: Context) -> CGSize? {
        guard let heights, let width = proposal.width, width > 0, width.isFinite else { return nil }
        let fitted = uiView.sizeThatFits(CGSize(width: width, height: CGFloat.greatestFiniteMagnitude)).height
        return CGSize(width: width, height: min(max(fitted, heights.lowerBound), heights.upperBound))
    }

    /// What is typed goes back out as plain text and as HTML: the HTML
    /// first, so whoever watches the text finds its formatting there.
    private func connect() {
        let text = $text
        let html = $html
        controller.engine.onChange = { plain, formatted in
            html.wrappedValue = formatted
            text.wrappedValue = plain
        }
    }

    @MainActor
    final class Coordinator: NSObject, UITextViewDelegate {
        let engine: RichEngine
        weak var view: UITextView?
        var focus: Binding<Bool>?

        init(engine: RichEngine) {
            self.engine = engine
        }

        /// The focus last asked for or seen. Only a change in what is
        /// asked moves the focus, so a tap into the editor is not undone
        /// before the tap has been told to its surroundings.
        private var applied: Bool?

        func applyFocus() {
            guard let focus, let view, view.window != nil else { return }
            let wanted = focus.wrappedValue
            guard wanted != applied else { return }
            applied = wanted
            if wanted, !view.isFirstResponder {
                view.becomeFirstResponder()
            } else if !wanted, view.isFirstResponder {
                view.resignFirstResponder()
            }
        }

        private func setFocus(_ on: Bool) {
            applied = on
            guard let focus, focus.wrappedValue != on else { return }
            // Not from inside a change of the view itself.
            Task { @MainActor in
                if focus.wrappedValue != on {
                    focus.wrappedValue = on
                }
            }
        }

        func textView(
            _ textView: UITextView,
            shouldChangeTextIn range: NSRange,
            replacementText text: String
        ) -> Bool {
            engine.shouldChange(range: range, replacement: text)
        }

        func textViewDidChange(_ textView: UITextView) {
            engine.didChange()
            // Its height follows its text where it grows.
            textView.invalidateIntrinsicContentSize()
        }

        func textViewDidChangeSelection(_ textView: UITextView) {
            engine.selectionChanged()
        }

        func textViewDidBeginEditing(_ textView: UITextView) {
            setFocus(true)
        }

        func textViewDidEndEditing(_ textView: UITextView) {
            setFocus(false)
        }

        /// The formatting goes in the menu the system floats over a
        /// selection, ahead of Copy and the rest.
        func textView(
            _ textView: UITextView,
            editMenuForTextIn range: NSRange,
            suggestedActions: [UIMenuElement]
        ) -> UIMenu? {
            let engine = self.engine
            var items: [UIMenuElement] = []
            if range.length > 0 {
                items.append(UIAction(title: "Bold") { _ in engine.toggle(RichTrait.bold) })
                items.append(UIAction(title: "Italic") { _ in engine.toggle(RichTrait.italic) })
                items.append(UIAction(title: "Underline") { _ in engine.toggle(RichTrait.underline) })
                items.append(UIAction(title: "Link") { _ in engine.askLink() })
                items.append(UIAction(title: "Strikethrough") { _ in engine.toggle(RichTrait.strike) })
            }
            items.append(UIAction(title: "List") { _ in engine.toggle(RichLine.bullet) })
            items.append(UIAction(title: "Numbered") { _ in engine.toggle(RichLine.numbered) })
            items.append(UIAction(title: "Quote") { _ in engine.toggle(RichLine.quote) })
            var children: [UIMenuElement] = [UIMenu(title: "", options: .displayInline, children: items)]
            children.append(contentsOf: suggestedActions)
            return UIMenu(children: children)
        }
    }
}

// MARK: - The Mac's text view

#elseif os(macOS)
/// Its coordinates start at the top, as SwiftUI's do.
final class RichScrollView: NSScrollView {
    override var isFlipped: Bool { true }
}

final class RichNSTextView: NSTextView {
    /// A key pressed with Command alone. True when it was a formatting key.
    var onCommand: (@MainActor (String) -> Bool)?
    var onFocus: (@MainActor (Bool) -> Void)?
    var onWindow: (@MainActor () -> Void)?

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if window != nil {
            onWindow?()
        }
    }

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        if event.type == .keyDown, window?.firstResponder === self,
           event.modifierFlags.intersection(.deviceIndependentFlagsMask) == .command,
           let key = event.charactersIgnoringModifiers?.lowercased(),
           onCommand?(key) == true {
            return true
        }
        return super.performKeyEquivalent(with: event)
    }

    /// Escape is for whoever is around the editor, not for the list of
    /// completions a text view answers it with.
    override func cancelOperation(_ sender: Any?) {
        nextResponder?.cancelOperation(sender)
    }

    override func becomeFirstResponder() -> Bool {
        let became = super.becomeFirstResponder()
        if became {
            onFocus?(true)
        }
        return became
    }

    override func resignFirstResponder() -> Bool {
        let resigned = super.resignFirstResponder()
        if resigned {
            onFocus?(false)
        }
        return resigned
    }
}

struct RichTextView: NSViewRepresentable {
    @Binding var text: String
    @Binding var html: String?
    let signature: String
    let signatureHTML: String?
    let style: RichStyle
    let heights: ClosedRange<CGFloat>?
    let isEnabled: Bool
    let focus: Binding<Bool>?
    let controller: RichEditorController

    func makeCoordinator() -> Coordinator {
        Coordinator(controller: controller)
    }

    func makeNSView(context: Context) -> RichScrollView {
        let scroll = RichScrollView()
        scroll.drawsBackground = false
        scroll.borderType = .noBorder
        scroll.hasVerticalScroller = true
        scroll.hasHorizontalScroller = false
        scroll.autohidesScrollers = true

        let view = RichNSTextView(frame: NSRect(x: 0, y: 0, width: 240, height: 40))
        view.minSize = NSSize(width: 0, height: 0)
        view.maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
        view.isVerticallyResizable = true
        view.isHorizontallyResizable = false
        view.autoresizingMask = [.width]
        view.textContainer?.widthTracksTextView = true
        view.textContainer?.lineFragmentPadding = 0
        view.textContainerInset = NSSize(width: 0, height: RichMetrics.inset)
        view.isRichText = true
        view.importsGraphics = false
        view.allowsUndo = true
        view.drawsBackground = false
        view.usesFontPanel = false
        view.isAutomaticLinkDetectionEnabled = false
        view.insertionPointColor = style.primary
        view.delegate = context.coordinator
        scroll.documentView = view

        let engine = controller.engine
        engine.style = style
        engine.host = view
        connect()
        engine.load(text: text, html: html, signature: signature, signatureHTML: signatureHTML)

        let coordinator = context.coordinator
        coordinator.view = view
        coordinator.focus = focus
        view.onCommand = { [weak engine] key in
            guard let engine else { return false }
            switch key {
            case "b": engine.toggle(RichTrait.bold)
            case "i": engine.toggle(RichTrait.italic)
            case "u": engine.toggle(RichTrait.underline)
            case "k": engine.askLink()
            default: return false
            }
            return true
        }
        view.onFocus = { [weak coordinator] focused in
            coordinator?.focusChanged(focused)
        }
        view.onWindow = { [weak coordinator] in
            coordinator?.applyFocus()
        }
        return scroll
    }

    func updateNSView(_ scroll: RichScrollView, context: Context) {
        guard let view = scroll.documentView as? RichNSTextView else { return }
        let engine = controller.engine
        connect()
        if view.isEditable != isEnabled {
            view.isEditable = isEnabled
        }
        if engine.style != style {
            engine.style = style
            view.insertionPointColor = style.primary
            engine.restyle()
        }
        if text != engine.lastPlain {
            engine.load(text: text, html: html, signature: signature, signatureHTML: signatureHTML)
        }
        context.coordinator.focus = focus
        context.coordinator.applyFocus()
    }

    func sizeThatFits(_ proposal: ProposedViewSize, nsView: RichScrollView, context: Context) -> CGSize? {
        guard let heights, let width = proposal.width, width > 0, width.isFinite,
              let view = nsView.documentView as? NSTextView,
              let layout = view.layoutManager, let container = view.textContainer
        else { return nil }
        if abs(container.size.width - width) > 0.5 {
            container.size = NSSize(width: width, height: CGFloat.greatestFiniteMagnitude)
        }
        layout.ensureLayout(for: container)
        let fitted = layout.usedRect(for: container).height + view.textContainerInset.height * 2
        return CGSize(width: width, height: min(max(fitted, heights.lowerBound), heights.upperBound))
    }

    /// What is typed goes back out as plain text and as HTML: the HTML
    /// first, so whoever watches the text finds its formatting there.
    private func connect() {
        let text = $text
        let html = $html
        controller.engine.onChange = { plain, formatted in
            html.wrappedValue = formatted
            text.wrappedValue = plain
        }
    }

    @MainActor
    final class Coordinator: NSObject, NSTextViewDelegate {
        let controller: RichEditorController
        weak var view: NSTextView?
        var focus: Binding<Bool>?

        init(controller: RichEditorController) {
            self.controller = controller
        }

        /// The focus last asked for or seen. Only a change in what is
        /// asked moves the focus, so a click into the editor is not undone
        /// before the click has been told to its surroundings.
        private var applied: Bool?

        func applyFocus() {
            guard let focus, let view, let window = view.window else { return }
            let wanted = focus.wrappedValue
            guard wanted != applied else { return }
            applied = wanted
            let focused = window.firstResponder === view
            if wanted, !focused {
                window.makeFirstResponder(view)
            } else if !wanted, focused {
                window.makeFirstResponder(nil)
            }
        }

        func focusChanged(_ focused: Bool) {
            applied = focused
            // Not from inside the change of first responder itself.
            Task { @MainActor [weak self] in
                guard let self else { return }
                if let focus = self.focus, focus.wrappedValue != focused {
                    focus.wrappedValue = focused
                }
                self.showSelection()
            }
        }

        func textView(
            _ textView: NSTextView,
            shouldChangeTextIn affectedCharRange: NSRange,
            replacementString: String?
        ) -> Bool {
            guard let replacementString else { return true }
            return controller.engine.shouldChange(range: affectedCharRange, replacement: replacementString)
        }

        func textDidChange(_ notification: Notification) {
            controller.engine.didChange()
            // Its height follows its text where it grows.
            view?.enclosingScrollView?.invalidateIntrinsicContentSize()
            showSelection()
        }

        func textViewDidChangeSelection(_ notification: Notification) {
            controller.engine.selectionChanged()
            showSelection()
        }

        /// Tells the menu where the selection is, in the editor's own
        /// coordinates, or that there is none.
        private func showSelection() {
            var rect: CGRect?
            if let view, let layout = view.layoutManager, let container = view.textContainer,
               let scroll = view.enclosingScrollView, view.window?.firstResponder === view {
                let range = view.selectedRange()
                if range.length > 0 {
                    let glyphs = layout.glyphRange(forCharacterRange: range, actualCharacterRange: nil)
                    let origin = view.textContainerOrigin
                    let box = layout.boundingRect(forGlyphRange: glyphs, in: container)
                        .offsetBy(dx: origin.x, dy: origin.y)
                    rect = view.convert(box, to: scroll)
                }
            }
            if controller.selectionRect != rect {
                controller.selectionRect = rect
            }
        }
    }
}
#endif
