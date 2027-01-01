import Foundation
import MinusEmailDesign
import MinusEmailIOS
import SwiftUI
#if canImport(UIKit)
import UIKit
#elseif os(macOS)
import AppKit
#endif

/// The editor's working parts, shared by the phone's text view and the
/// Mac's.
@MainActor
final class RichEngine {
    weak var host: (any RichHost)?
    var style: RichStyle
    /// The plain text last handed on or taken in. When the text it is
    /// given differs, someone else changed it, and it is loaded again.
    private(set) var lastPlain = ""
    /// Plain text, then the same as HTML.
    var onChange: @MainActor (String, String) -> Void = { _, _ in }
    var onAskLink: @MainActor (String) -> Void = { _ in }
    private var linkRange: NSRange?

    init(style: RichStyle) {
        self.style = style
    }

    func load(text: String, html: String?, signature: String, signatureHTML: String?) {
        guard let host else { return }
        let document: RichText.Document
        if let html, RichText.document(html: html).plainText == text {
            document = RichText.document(html: html)
        } else {
            document = RichText.document(plain: text, signature: signature, signatureHTML: signatureHTML)
        }
        host.richSet(RichAttributed.attributed(document, style: style))
        host.richSelection = NSRange(location: 0, length: 0)
        host.richTyping = RichAttributed.plain(quote: false, style: style)
        host.richForgetUndo()
        lastPlain = text
    }

    /// The colours changed, as when the system goes dark.
    func restyle() {
        guard let storage = host?.richStorage else { return }
        RichAttributed.normalize(storage, style: style)
    }

    func shouldChange(range: NSRange, replacement: String) -> Bool {
        guard let host, let storage = host.richStorage, !host.richIsComposing else { return true }
        guard let change = RichEdits.intercept(storage, range: range, replacement: replacement, style: style) else {
            return true
        }
        finish(change)
        return false
    }

    func didChange() {
        guard let host, let storage = host.richStorage, !host.richIsComposing else { return }
        let selection = host.richSelection
        if selection.length == 0,
           let caret = RichEdits.boldShortcut(storage, caret: selection.location, style: style) {
            host.richSelection = NSRange(location: caret, length: 0)
            host.richTyping = RichEdits.setting(.bold, false, in: host.richTyping, style: style)
            host.richForgetUndo()
        }
        RichAttributed.normalize(storage, style: style)
        emit()
    }

    func selectionChanged() {
        guard let host, let storage = host.richStorage else { return }
        let selection = host.richSelection
        guard selection.length == 0 else { return }
        if let fixed = RichEdits.typing(host.richTyping, storage: storage, caret: selection.location, style: style) {
            host.richTyping = fixed
        }
    }

    func toggle(_ trait: RichTrait) {
        guard let host, let storage = host.richStorage else { return }
        let selection = host.richSelection
        if selection.length == 0 {
            let typing = host.richTyping
            host.richTyping = RichEdits.setting(trait, !RichEdits.has(trait, typing), in: typing, style: style)
            return
        }
        RichEdits.toggle(trait, in: storage, range: selection, style: style)
        host.richSelection = selection
        emit()
    }

    func toggle(_ kind: RichLine) {
        guard let host, let storage = host.richStorage else { return }
        finish(RichEdits.toggle(kind, in: storage, selection: host.richSelection, style: style))
    }

    /// Asks for the address the selection is to link to.
    func askLink() {
        guard let host, let storage = host.richStorage else { return }
        var range = host.richSelection
        var address = ""
        if let link = RichEdits.link(in: storage, at: range) {
            if range.length > 0 {
                address = link.address
            } else if range.location >= link.range.location, range.location <= NSMaxRange(link.range) {
                // The caret is in a link: it is that link being changed.
                address = link.address
                range = link.range
            }
        }
        linkRange = range
        onAskLink(address)
    }

    func setLink(_ address: String?) {
        guard let host, let storage = host.richStorage, let range = linkRange else { return }
        linkRange = nil
        let selection = RichEdits.setLink(address, in: storage, range: range, style: style)
        finish(RichChange(selection: selection, quoteTyping: nil))
    }

    private func finish(_ change: RichChange) {
        guard let host, let storage = host.richStorage else { return }
        host.richSelection = change.selection
        if let quote = change.quoteTyping {
            host.richTyping = RichAttributed.plain(quote: quote, style: style)
        }
        host.richForgetUndo()
        RichAttributed.normalize(storage, style: style)
        emit()
    }

    private func emit() {
        guard let storage = host?.richStorage else { return }
        let document = RichAttributed.document(storage)
        let plain = document.plainText
        lastPlain = plain
        onChange(plain, document.html)
    }
}

/// What the editor's surroundings share with it: the menu over a
/// selection, and the question a link asks.
@MainActor
final class RichEditorController: ObservableObject {
    let engine = RichEngine(style: RichStyle(MinusEmailPalette.light))
    /// Where the selection is in the editor, while there is one. The Mac
    /// floats its menu over it.
    @Published var selectionRect: CGRect?
    @Published var isAskingLink = false
    @Published var linkAddress = ""

    init() {
        engine.onAskLink = { [weak self] address in
            self?.linkAddress = address
            self?.isAskingLink = true
        }
    }
}
