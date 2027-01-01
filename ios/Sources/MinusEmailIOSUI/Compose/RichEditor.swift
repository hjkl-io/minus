import Foundation
import MinusEmailDesign
import MinusEmailIOS
import SwiftUI

#if canImport(UIKit)
import UIKit
typealias RichFont = UIFont
typealias RichColor = UIColor
#elseif os(macOS)
import AppKit
typealias RichFont = NSFont
typealias RichColor = NSColor
#endif

// The editor a message, a reply and a signature are written in. It shows
// text as it will be sent and has no toolbar: formatting is a menu over the
// selection, the usual keys, and a few things typed at the start of a line.
// What it holds is handed on twice at every change: as plain text, which is
// what the rest of the app works with, and as HTML, which keeps the
// formatting.

/// The editor. `text` is what it holds as plain text and `html` the same
/// with its formatting. Text put in `text` from outside is shown as it is,
/// with `signature` in it formatted as `signatureHTML` says.
struct RichEditor: View {
    @Binding var text: String
    @Binding var html: String?
    var signature = ""
    var signatureHTML: String?
    var placeholder = ""
    /// Nil fills the room it is given and scrolls inside it. A range makes
    /// it as tall as its text, within the range.
    var heights: ClosedRange<CGFloat>?
    var isEnabled = true
    var focus: Binding<Bool>?

    @Environment(\.minusEmailPalette) private var palette
    @StateObject private var controller = RichEditorController()

    var body: some View {
        RichTextView(
            text: $text,
            html: $html,
            signature: signature,
            signatureHTML: signatureHTML,
            style: RichStyle(palette),
            heights: heights,
            isEnabled: isEnabled,
            focus: focus,
            controller: controller
        )
        .overlay(alignment: .topLeading) {
            if text.isEmpty, !placeholder.isEmpty {
                Text(placeholder)
                    .font(MinusEmailTypography.body.font)
                    .foregroundColor(palette.textTertiary.color)
                    .padding(.top, RichMetrics.inset)
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
            }
        }
        #if os(macOS)
        .overlay(alignment: .topLeading) {
            GeometryReader { proxy in
                if let rect = controller.selectionRect, isEnabled {
                    RichFormatBar(engine: controller.engine)
                        .offset(
                            x: min(
                                max(0, rect.midX - RichFormatBar.width / 2),
                                max(0, proxy.size.width - RichFormatBar.width)
                            ),
                            y: heights == nil && rect.minY < RichFormatBar.height + MinusEmailSpacing.sm
                                ? rect.maxY + MinusEmailSpacing.xs
                                : rect.minY - RichFormatBar.height - MinusEmailSpacing.xs
                        )
                }
            }
        }
        #endif
        .alert("Link", isPresented: $controller.isAskingLink) {
            TextField("https://", text: $controller.linkAddress)
                .autocorrectionDisabled()
                #if os(iOS)
                .textInputAutocapitalization(.never)
                .keyboardType(.URL)
                #endif
            Button("Save") {
                controller.engine.setLink(RichText.linkAddress(controller.linkAddress))
            }
            Button("Remove Link", role: .destructive) {
                controller.engine.setLink(nil)
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("The address the selected text opens.")
        }
    }
}

enum RichMetrics {
    /// Above and below the text, inside the editor.
    static let inset: CGFloat = Platform.isMac ? MinusEmailSpacing.xs : MinusEmailSpacing.sm
}

#if os(macOS)
/// The Mac's menu over a selection.
private struct RichFormatBar: View {
    static let width: CGFloat = 292
    /// The bar is dark over a light page and a dark one alike.
    private static let palette = MinusEmailPalette.dark
    static let height: CGFloat = MinusEmailControlSize.medium

    let engine: RichEngine

    var body: some View {
        HStack(spacing: MinusEmailSpacing.hairline) {
            letter("B", "Bold", weight: .bold) { engine.toggle(RichTrait.bold) }
            letter("I", "Italic", italic: true) { engine.toggle(RichTrait.italic) }
            letter("U", "Underline", underline: true) { engine.toggle(RichTrait.underline) }
            letter("S", "Strikethrough", strike: true) { engine.toggle(RichTrait.strike) }
            divider
            symbol("link", "Link") { engine.askLink() }
            divider
            symbol("list.bullet", "Bulleted list") { engine.toggle(RichLine.bullet) }
            symbol("list.number", "Numbered list") { engine.toggle(RichLine.numbered) }
            symbol("text.quote", "Quote") { engine.toggle(RichLine.quote) }
        }
        .padding(.horizontal, MinusEmailSpacing.xs)
        .frame(width: Self.width, height: Self.height)
        .background(
            RoundedRectangle(cornerRadius: MinusEmailRadius.large, style: .continuous)
                .fill(Self.palette.background.color)
        )
        .shadow(MinusEmailShadow.menu)
    }

    private var divider: some View {
        Rectangle()
            .fill(Self.palette.textTertiary.color)
            .frame(width: MinusEmailLine.thin, height: MinusEmailSpacing.lg)
            .padding(.horizontal, MinusEmailSpacing.xxs)
    }

    private func letter(
        _ text: String,
        _ label: String,
        weight: Font.Weight = .regular,
        italic: Bool = false,
        underline: Bool = false,
        strike: Bool = false,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            Text(text)
                .font(MinusEmailTypography.body.font(weight: weight))
                .italic(italic)
                .underline(underline)
                .strikethrough(strike)
                .foregroundColor(Self.palette.textPrimary.color)
                .frame(width: MinusEmailControlSize.small, height: MinusEmailControlSize.small)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(label)
        .accessibilityLabel(label)
    }

    private func symbol(_ name: String, _ label: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: name)
                .symbolSize(MinusEmailIconSize.small, weight: .medium)
                .foregroundColor(Self.palette.textPrimary.color)
                .frame(width: MinusEmailControlSize.small, height: MinusEmailControlSize.small)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(label)
        .accessibilityLabel(label)
    }
}
#endif
