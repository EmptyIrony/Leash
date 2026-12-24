import SwiftUI

/// The graph before there is anything to show: a dashed trunk and three branches that draw themselves in once.
struct ProjectGraphPlaceholder: View {
    @State private var drawn = false

    /// Fork, end and height of each branch, as shares of the frame; one is still out.
    private static let branches: [(from: CGFloat, to: CGFloat, lane: CGFloat, merges: Bool)] = [
        (0.10, 0.62, 0.52, true), (0.26, 0.96, 0.30, false), (0.48, 0.90, 0.08, true),
    ]

    var body: some View {
        ZStack {
            line(ProjectGhostLine(from: 0.02, to: 0.98, lane: nil, merges: false), order: 0)
            ForEach(0..<Self.branches.count, id: \.self) { i in
                let b = Self.branches[i]
                line(ProjectGhostLine(from: b.from, to: b.to, lane: b.lane, merges: b.merges), order: i + 1)
            }
        }
        .onAppear { drawn = true }
        .accessibilityHidden(true)
    }

    private func line(_ shape: ProjectGhostLine, order: Int) -> some View {
        shape
            .trim(from: 0, to: drawn ? 1 : 0)
            .stroke(Theme.textTertiary.opacity(0.5), style: StrokeStyle(lineWidth: 1.5, lineCap: .round, dash: [3, 3]))
            .animation(Motion.draw.delay(0.12 * Double(order)), value: drawn)
    }
}

/// The trunk (no lane), or a branch off it.
private struct ProjectGhostLine: Shape {
    let from: CGFloat
    let to: CGFloat
    let lane: CGFloat?
    let merges: Bool

    func path(in rect: CGRect) -> Path {
        let trunk = rect.minY + rect.height * 0.86
        let x0 = rect.minX + rect.width * from, x1 = rect.minX + rect.width * to
        var p = Path()
        p.move(to: CGPoint(x: x0, y: trunk))
        guard let lane else {
            p.addLine(to: CGPoint(x: x1, y: trunk))
            return p
        }
        let y = rect.minY + rect.height * lane, e = rect.width * 0.09
        p.addCurve(to: CGPoint(x: x0 + e, y: y), control1: CGPoint(x: x0 + e / 2, y: trunk), control2: CGPoint(x: x0 + e / 2, y: y))
        p.addLine(to: CGPoint(x: merges ? x1 - e : x1, y: y))
        if merges {
            p.addCurve(to: CGPoint(x: x1, y: trunk), control1: CGPoint(x: x1 - e / 2, y: y), control2: CGPoint(x: x1 - e / 2, y: trunk))
        }
        return p
    }
}
