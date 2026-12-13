import SwiftUI

// MARK: - Request swapping

/// Overlays the content of the request being replaced and the next one's, sized by the current request's content
/// alone: the outgoing content blurs out over the incoming one instead of pushing the tray open (as a VStack or
/// ZStack would until the removal ends, then snap), and the tray's height animates from one to the other.
struct RequestSwap: Layout {
    let current: String

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        guard let live = live(subviews) else { return .zero }
        return live.sizeThatFits(proposal)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let live = live(subviews)
        for s in subviews {
            let p = s == live ? ProposedViewSize(bounds.size) : ProposedViewSize(width: bounds.width, height: proposal.height)
            s.place(at: bounds.origin, anchor: .topLeading, proposal: p)
        }
    }

    private func live(_ subviews: Subviews) -> LayoutSubview? {
        subviews.last(where: { $0[RequestKey.self] == current }) ?? subviews.last
    }
}

struct RequestKey: LayoutValueKey {
    static var defaultValue: String? { nil }
}

extension View {
    /// Content belonging to one request inside a `RequestSwap`: a new request replaces it with `transition`.
    func swapped(as key: String, with transition: AnyTransition) -> some View {
        layoutValue(key: RequestKey.self, value: key).id(key).transition(transition)
    }
}

extension View {

    /// The tray's glass, which stays put across requests; its contents are clipped to it so outgoing content
    /// never spills past the shrinking glass.
    func requestTrayShell(key: String) -> some View {
        padding(14)
            #if os(macOS)
            .macDockedCard()   // clips to the tray's shape itself
            #else
            .clipShape(.rect(cornerRadius: Theme.Radius.tray))
            .glassEffect(.regular, in: .rect(cornerRadius: Theme.Radius.tray))
            #endif
            .animation(Motion.layout, value: key)
    }
}

/// "1 of 3", counting down as requests are answered.
struct RequestCounter: View {
    let index: Int
    let total: Int

    var body: some View {
        Group {
            if total > 1 {
                #if os(macOS)
                Text("\(index) of \(total)").font(Theme.MacFont.trayDetail.monospacedDigit()).foregroundStyle(Theme.textSecondary)
                    .contentTransition(.numericText(countsDown: true))
                    .transition(.opacity)
                #else
                Text("\(index) of \(total)").font(.caption.monospacedDigit()).foregroundStyle(Theme.textSecondary)
                    .contentTransition(.numericText(countsDown: true))
                    .transition(.opacity)
                #endif
            }
        }
        .animation(Motion.quick, value: total)
    }
}

/// How the docked request trays differ by platform. iPhone: thumb-sized controls, full-width buttons. Mac: the
/// pointer's denser metrics (13 pt body, ~30 pt rows) and dialog buttons at their own width on the trailing edge.
enum TrayStyle {
    #if os(macOS)
    static let titleFont = Theme.MacFont.trayTitle
    static let rowMinHeight: CGFloat = 30
    static let rowVerticalPadding: CGFloat = 6
    static let rowHorizontalPadding: CGFloat = 10
    static let rowSpacing: CGFloat = 4
    #else
    static let titleFont = Font.subheadline.weight(.semibold)
    static let rowMinHeight: CGFloat = 44
    static let rowVerticalPadding: CGFloat = 10
    static let rowHorizontalPadding: CGFloat = 12
    static let rowSpacing: CGFloat = 6
    #endif
}

extension View {
    /// A text field in a form that already says what it is for (section header, prompt): a Mac form would otherwise
    /// draw its title again as a label column beside it.
    @ViewBuilder func formFieldLabelHidden() -> some View {
        #if os(macOS)
        self.labelsHidden()
        #else
        self
        #endif
    }

    /// A tray button's label: fills its share of the row on iPhone, keeps its own width on the Mac.
    @ViewBuilder func trayButtonWidth() -> some View {
        #if os(macOS)
        self.padding(.horizontal, 4)
        #else
        self.frame(maxWidth: .infinity)
        #endif
    }
}
