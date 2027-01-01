import MinusEmailDesign
import SwiftUI

/// A form on the app's own page, in one look on a phone and an iPad. Left
/// to the system, those two colour the page and the groups by where the
/// form is shown, and no two places agree.
///
/// A sheet's form is flat: its rows lie on the page with a line between
/// them. A settings page draws each group as a box in the surface colour,
/// since it has many groups to tell apart.
struct PageForm<Content: View>: View {
    var rows = FormRows.flat
    @ViewBuilder var content: () -> Content

    var body: some View {
        #if os(macOS)
        Form(content: content)
            .macGroupedForm()
        #else
        Form {
            Group(content: content)
                .formRows(rows)
        }
        .sheetPage()
        #endif
    }
}

/// How the rows of a form or a list are set off from the page.
enum FormRows {
    /// On the page itself.
    case flat
    /// Each group in a box of the surface colour.
    case boxed
}

private struct FormRowsLook: ViewModifier {
    @Environment(\.minusEmailPalette) private var palette
    let rows: FormRows

    func body(content: Content) -> some View {
        #if os(macOS)
        content
        #else
        content.listRowBackground(rows == .flat ? palette.background.color : palette.surface.color)
        #endif
    }
}

extension View {
    /// The rows of a list that is not a `PageForm`, drawn as its rows are.
    func formRows(_ rows: FormRows = .flat) -> some View {
        modifier(FormRowsLook(rows: rows))
    }
}

/// The title over a group of a form: small, heavy and in the text colour,
/// as the Mac sets it. A phone and an iPad would set it larger and grey.
struct FormHeading: View {
    @Environment(\.minusEmailPalette) private var palette
    private let title: String

    init(_ title: String) {
        self.title = title
    }

    var body: some View {
        #if os(macOS)
        Text(title)
        #else
        Text(title)
            .font(MinusEmailTypography.callout.font(weight: .semibold))
            .foregroundColor(palette.textPrimary.color)
            .textCase(nil)
        #endif
    }
}
