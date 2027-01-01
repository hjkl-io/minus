import SwiftUI

/// Views set one after another in rows, a new row when one is full. The
/// last view takes what is left of its row, and a row of its own when
/// what is left is too narrow for it: the text typed after a line of chips.
struct FlowLayout: Layout {
    var spacing: CGFloat
    /// The least width the last view is given beside the others.
    var tailMinimum: CGFloat

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let frames = arrange(width: proposal.width ?? .infinity, subviews: subviews)
        let height = frames.map(\.maxY).max() ?? 0
        let width = proposal.width ?? (frames.map(\.maxX).max() ?? 0)
        return CGSize(width: width, height: height)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let frames = arrange(width: bounds.width, subviews: subviews)
        for (subview, frame) in zip(subviews, frames) {
            subview.place(
                at: CGPoint(x: bounds.minX + frame.minX, y: bounds.minY + frame.minY),
                proposal: ProposedViewSize(width: frame.width, height: frame.height)
            )
        }
    }

    private func arrange(width: CGFloat, subviews: Subviews) -> [CGRect] {
        var frames: [CGRect] = []
        var rowStart = 0
        var x: CGFloat = 0
        var y: CGFloat = 0
        var rowHeight: CGFloat = 0

        func endRow() {
            // Each view sits at the middle of its row's height.
            for index in rowStart..<frames.count {
                frames[index].origin.y = y + (rowHeight - frames[index].height) / 2
            }
            y += rowHeight + spacing
            x = 0
            rowHeight = 0
            rowStart = frames.count
        }

        for (index, subview) in subviews.enumerated() {
            let isTail = index == subviews.count - 1
            var size: CGSize
            if isTail {
                if x > 0, width - x < tailMinimum {
                    endRow()
                }
                let left = width.isFinite ? width - x : tailMinimum
                size = subview.sizeThatFits(ProposedViewSize(width: left, height: nil))
                size.width = left
            } else {
                size = subview.sizeThatFits(ProposedViewSize(width: width.isFinite ? width : nil, height: nil))
                if width.isFinite {
                    size.width = min(size.width, width)
                }
                if x > 0, x + size.width > width {
                    endRow()
                }
            }
            frames.append(CGRect(origin: CGPoint(x: x, y: y), size: size))
            x += size.width + spacing
            rowHeight = max(rowHeight, size.height)
        }
        if rowStart < frames.count {
            endRow()
        }
        return frames
    }
}
