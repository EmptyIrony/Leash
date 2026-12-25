import SwiftUI

/// The coordinator, the divider and the pane along one axis: coordinator first when they stand side by side, the pane
/// first when they are stacked. One layout for both, so the views in it keep their place in the tree (their scroll
/// positions, drafts and the keyboard) while the placement changes, and glide to where they belong.
struct MacProjectSplit: Layout {
    enum Part: Int { case coordinator, divider, pane }
    let side: Bool

    fileprivate struct PartKey: LayoutValueKey { static let defaultValue = Part.coordinator }
    /// Its length along the axis; nil: its share of what is left.
    fileprivate struct LengthKey: LayoutValueKey { static let defaultValue: CGFloat? = nil }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        proposal.replacingUnspecifiedDimensions(by: CGSize(width: 800, height: 600))
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let ordered = subviews.sorted { a, b in
            let (a, b) = (a[PartKey.self].rawValue, b[PartKey.self].rawValue)
            return side ? a < b : a > b
        }
        let total = side ? bounds.width : bounds.height
        let fixed = ordered.compactMap { $0[LengthKey.self] }.reduce(0, +)
        let free = max(0, total - fixed) / CGFloat(max(1, ordered.count { $0[LengthKey.self] == nil }))
        var at: CGFloat = 0
        for view in ordered {
            let length = min(view[LengthKey.self] ?? free, max(0, total - at))
            let size = side ? CGSize(width: length, height: bounds.height) : CGSize(width: bounds.width, height: length)
            let origin = side ? CGPoint(x: bounds.minX + at, y: bounds.minY) : CGPoint(x: bounds.minX, y: bounds.minY + at)
            view.place(at: origin, proposal: ProposedViewSize(size))
            at += length
        }
    }
}

extension View {
    func splitPart(_ part: MacProjectSplit.Part, length: CGFloat? = nil) -> some View {
        layoutValue(key: MacProjectSplit.PartKey.self, value: part)
            .layoutValue(key: MacProjectSplit.LengthKey.self, value: length)
    }
}
