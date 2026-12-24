import SwiftUI

/// The graph before there is anything to show: a quiet bottom trunk and three soft flowing strands fanning gently
/// upward in the same asymmetric Bézier family as the live graph.
struct ProjectGraphPlaceholder: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var drawn = false

    /// Takeoff, landing, head and height share of each placeholder strand (oldest/highest first).
    private static let strands: [(fork: CGFloat, land: CGFloat, end: CGFloat, y: CGFloat)] = [
        (0.08, 0.72, 0.86, 0.22),
        (0.22, 0.78, 0.94, 0.44),
        (0.42, 0.86, 0.96, 0.66),
    ]

    var body: some View {
        ZStack {
            strand(ProjectGhostStrand(fork: 0.04, land: 0.96, end: 0.96, y: nil), width: 1.5, order: 0)
            ForEach(0..<Self.strands.count, id: \.self) { i in
                let s = Self.strands[i]
                strand(ProjectGhostStrand(fork: s.fork, land: s.land, end: s.end, y: s.y), width: 2.2, order: i + 1)
            }
        }
        .onAppear { drawn = true }
        .accessibilityHidden(true)
    }

    private func strand(_ shape: ProjectGhostStrand, width: CGFloat, order: Int) -> some View {
        shape
            .trim(from: 0, to: (drawn || reduceMotion) ? 1 : 0)
            .stroke(Theme.textTertiary.opacity(order == 0 ? 0.34 : 0.42),
                    style: StrokeStyle(lineWidth: width, lineCap: .round, lineJoin: .round))
            .opacity((drawn || reduceMotion) ? 1 : 0)
            .animation(Motion.draw.delay(reduceMotion ? 0 : 0.10 * Double(order)), value: drawn)
    }
}

/// Quiet trunk (no `y`), or a soft `s1-breeze` strand peeling off it.
private struct ProjectGhostStrand: Shape {
    let fork: CGFloat
    let land: CGFloat
    let end: CGFloat
    let y: CGFloat?

    func path(in rect: CGRect) -> Path {
        let trunk = rect.minY + rect.height * 0.86
        let x0 = rect.minX + rect.width * fork
        let xEnd = rect.minX + rect.width * end
        var p = Path()
        p.move(to: CGPoint(x: x0, y: trunk))
        guard let y else {
            p.addLine(to: CGPoint(x: xEnd, y: trunk))
            return p
        }
        let xLand = rect.minX + rect.width * land
        let laneY = rect.minY + rect.height * y
        let run = max(0, xLand - x0)
        p.addCurve(
            to: CGPoint(x: xLand, y: laneY),
            control1: CGPoint(x: x0 + run * DispatchGraphLayout.Branch.c1Frac, y: trunk),
            control2: CGPoint(x: xLand - run * DispatchGraphLayout.Branch.c2Frac, y: laneY)
        )
        if xEnd > xLand { p.addLine(to: CGPoint(x: xEnd, y: laneY)) }
        return p
    }
}
