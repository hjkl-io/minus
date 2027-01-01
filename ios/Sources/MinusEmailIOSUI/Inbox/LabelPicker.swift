import MinusEmailCore
import MinusEmailDesign
import MinusEmailIOS
import SwiftUI

/// The account's labels with a mark for those the chosen threads carry.
/// A tap puts the label on all of them, or takes it off when all have it.
struct LabelPicker: View {
    @EnvironmentObject private var model: MobileAppModel
    @Environment(\.minusEmailPalette) private var palette
    @Environment(\.dismiss) private var dismiss
    let threadIDs: [String]

    private enum Mark {
        case none
        case some
        case all
    }

    var body: some View {
        NavigationStack {
            List {
                if model.labelRows.isEmpty {
                    Text("No labels yet. Labels made in Gmail appear here.")
                        .minusEmailType(MinusEmailTypography.footnote)
                        .foregroundColor(palette.textSecondary.color)
                        .formRows()
                }
                ForEach(model.labelRows) { row in
                    let mark = mark(for: row.id)
                    Button {
                        toggle(row.id, mark: mark)
                    } label: {
                        HStack(spacing: MinusEmailSpacing.sm) {
                            Image(systemName: "tag")
                                .foregroundColor(palette.textSecondary.color)
                            Text(row.title)
                                .foregroundColor(palette.textPrimary.color)
                                .lineLimit(1)
                            Spacer()
                            switch mark {
                            case .all:
                                Image(systemName: "checkmark")
                                    .foregroundColor(palette.accent.color)
                            case .some:
                                Image(systemName: "minus")
                                    .foregroundColor(palette.textSecondary.color)
                            case .none:
                                EmptyView()
                            }
                        }
                        .padding(.leading, CGFloat(row.depth) * MinusEmailSpacing.lg)
                    }
                    .accessibilityLabel(row.title)
                    .accessibilityValue(mark == .all ? "On" : mark == .some ? "On some" : "Off")
                }
                .formRows()
            }
            .sheetTitle(threadIDs.count == 1 ? "Label" : "Label \(threadIDs.count) threads") { dismiss() }
        }
    }

    /// Among the chosen threads still on screen.
    private func mark(for labelID: String) -> Mark {
        let chosen = Set(threadIDs)
        let threads = model.visibleThreads.filter { chosen.contains($0.id) }
        let carrying = threads.filter { thread in
            thread.labels.contains { $0.id == labelID }
        }
        if threads.isEmpty || carrying.isEmpty { return .none }
        return carrying.count == threads.count ? .all : .some
    }

    private func toggle(_ labelID: String, mark: Mark) {
        guard let label = model.labels.first(where: { $0.id == labelID }) else { return }
        Task {
            await model.setLabel(label, applied: mark != .all, threadIDs: threadIDs)
        }
    }
}
