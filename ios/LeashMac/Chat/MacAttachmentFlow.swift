import SwiftUI

/// The composer's attachments, wrapped onto as many rows as they need: the card grows upward, so every picked file is
/// in sight, not past the end of a row that scrolls sideways. Past three rows they scroll, the newest ones showing.
struct MacAttachmentFlow<Content: View>: View {
    @ViewBuilder let content: Content

    /// Three and a half rows of 44 pt chips: the cut row says there is more.
    private static var maxHeight: CGFloat { 184 }

    var body: some View {
        CappedHeight(max: Self.maxHeight) {
            ScrollView(.vertical) {
                WrapRows(spacing: 8) { content }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.top, 6).padding(.horizontal, 8)   // room for the remove buttons, which stick out
            }
            .scrollBounceBehavior(.basedOnSize)
            .defaultScrollAnchor(.bottom)
        }
    }
}

/// Subviews at their own size, left to right, on a new row when the next one doesn't fit; centred within their row.
private struct WrapRows: Layout {
    let spacing: CGFloat

    private struct Row {
        var items: [(index: Int, size: CGSize)] = []
        var width: CGFloat = 0
        var height: CGFloat = 0
    }

    private func wrap(_ subviews: Subviews, width: CGFloat) -> [Row] {
        var rows: [Row] = []
        for (i, view) in subviews.enumerated() {
            let size = view.sizeThatFits(.unspecified)
            if let last = rows.last, last.width + spacing + size.width <= width {
                rows[rows.count - 1].width += spacing + size.width
            } else {
                rows.append(Row(width: size.width))
            }
            rows[rows.count - 1].items.append((index: i, size: size))
            rows[rows.count - 1].height = max(rows[rows.count - 1].height, size.height)
        }
        return rows
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let rows = wrap(subviews, width: proposal.width ?? .infinity)
        let height = rows.reduce(0) { $0 + $1.height } + spacing * CGFloat(max(0, rows.count - 1))
        return CGSize(width: rows.map(\.width).max() ?? 0, height: height)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        var y = bounds.minY
        for row in wrap(subviews, width: bounds.width) {
            var x = bounds.minX
            for item in row.items {
                subviews[item.index].place(at: CGPoint(x: x, y: y + (row.height - item.size.height) / 2), proposal: ProposedViewSize(item.size))
                x += item.size.width + spacing
            }
            y += row.height + spacing
        }
    }
}

/// A scroll view as tall as its content, up to `max` (a scroll view alone takes all the height it is offered).
private struct CappedHeight: Layout {
    let max: CGFloat

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        guard let view = subviews.first else { return .zero }
        let ideal = view.sizeThatFits(ProposedViewSize(width: proposal.width, height: nil))
        return CGSize(width: proposal.width ?? ideal.width, height: min(ideal.height, max))
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        subviews.first?.place(at: bounds.origin, proposal: ProposedViewSize(bounds.size))
    }
}
