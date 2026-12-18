#if os(iOS)
import SwiftUI

// MARK: - Holographic Obsidian Orbit Debrief Card (iOS)

/// High-craft dark-glass collector's telemetry card designed for touch-drag 3D inspection
/// and crisp 3x Retina `ImageRenderer` export on iPhone.
struct IOSDailyReceiptCard: View {
    let report: UsageReport?
    let period: UsagePeriod
    var pointer: CGPoint = CGPoint(x: 0.5, y: 0.5)
    var tilting: Bool = false
    var forExport: Bool = false

    private static let radius: CGFloat = 24
    private static let emerald = Color(red: 0.23, green: 0.86, blue: 0.58)
    private static let amber = Color(red: 0.96, green: 0.73, blue: 0.34)
    private static let iridescentCyan = Color(red: 0.40, green: 0.88, blue: 0.98)
    private static let inkPrimary = Color.white.opacity(0.96)
    private static let inkSecondary = Color.white.opacity(0.70)
    private static let inkMuted = Color.white.opacity(0.54)

    private var totals: UsageTotals? { report?.totals }
    private var activeAgents: [UsageAgentRow] {
        (report?.byAgent ?? [])
            .filter { $0.costUsd > 0 || $0.totalTokens > 0 || $0.turns > 0 }
            .sorted { $0.costUsd != $1.costUsd ? $0.costUsd > $1.costUsd : $0.totalTokens > $1.totalTokens }
    }
    private var mvpAgent: UsageAgentRow? { activeAgents.first }
    private var mvpAccent: Color { mvpAgent.map { Self.agentAccent(for: $0.id) } ?? Theme.agentTint(for: "agy") }
    private var mvpSecondary: Color { mvpAgent.map { Self.agentSecondary(for: $0.id) } ?? Self.agentSecondary(for: "agy") }
    private var topModel: UsageModelRow? {
        (report?.byModel ?? []).max { $0.costUsd != $1.costUsd ? $0.costUsd < $1.costUsd : $0.totalTokens < $1.totalTokens }
    }
    private var mvpSharePct: Int {
        guard let mvp = mvpAgent else { return 0 }
        let totalCost = activeAgents.reduce(0) { $0 + $1.costUsd }
        if totalCost > 0 { return Int(((mvp.costUsd / totalCost) * 100).rounded()) }
        let totalTok = activeAgents.reduce(0) { $0 + $1.totalTokens }
        return totalTok > 0 ? Int(((Double(mvp.totalTokens) / Double(totalTok)) * 100).rounded()) : 0
    }
    private var hasDirectionalLight: Bool { tilting || forExport }

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: Self.radius, style: .continuous)
        VStack(alignment: .leading, spacing: 11) {
            telemetryHeader; heroMetricBlock; mvpSpotlight; energyMixSection; telemetryGrid; perforationRule; debriefFooter
        }
        .padding(.horizontal, 18).padding(.vertical, 16)
        .background { obsidianSurface }.overlay { specularSheenLayer }.clipShape(shape).overlay { iridescentRimStroke(shape: shape) }
        .environment(\.colorScheme, .dark)
    }

    // MARK: - Obsidian & Optical Surfaces

    private var obsidianSurface: some View {
        ZStack {
            LinearGradient(colors: [Color(red: 0.088, green: 0.100, blue: 0.150), Color(red: 0.052, green: 0.060, blue: 0.092), Color(red: 0.032, green: 0.038, blue: 0.060)], startPoint: .topLeading, endPoint: .bottomTrailing)
            RadialGradient(colors: [mvpAccent.opacity(0.22), mvpSecondary.opacity(0.08), .clear], center: UnitPoint(x: 0.88, y: 0.10), startRadius: 8, endRadius: 230)
            RadialGradient(colors: [mvpSecondary.opacity(0.10), .clear], center: UnitPoint(x: 0.12, y: 0.92), startRadius: 10, endRadius: 180)
            IOSReceiptDotMatrix().equatable()
        }
    }

    private var specularSheenLayer: some View {
        let focus = hasDirectionalLight ? UnitPoint(x: pointer.x, y: pointer.y) : UnitPoint(x: 0.22, y: 0.14)
        let diagStart = hasDirectionalLight ? UnitPoint(x: pointer.x - 0.58, y: pointer.y - 0.58) : UnitPoint(x: -0.10, y: -0.10)
        let diagEnd = hasDirectionalLight ? UnitPoint(x: pointer.x + 0.58, y: pointer.y + 0.58) : UnitPoint(x: 0.92, y: 0.86)
        return ZStack {
            RadialGradient(colors: [.white.opacity(tilting ? 0.16 : 0.085), mvpSecondary.opacity(tilting ? 0.095 : 0.04), .clear], center: focus, startRadius: 6, endRadius: tilting ? 240 : 205)
            LinearGradient(stops: [.init(color: .clear, location: 0.0), .init(color: Self.iridescentCyan.opacity(tilting ? 0.065 : 0.02), location: 0.36), .init(color: .white.opacity(tilting ? 0.105 : 0.048), location: 0.48), .init(color: mvpAccent.opacity(tilting ? 0.085 : 0.03), location: 0.58), .init(color: mvpSecondary.opacity(tilting ? 0.06 : 0.018), location: 0.68), .init(color: .clear, location: 1.0)], startPoint: diagStart, endPoint: diagEnd)
        }.blendMode(.plusLighter).allowsHitTesting(false)
    }

    private func iridescentRimStroke(shape: RoundedRectangle) -> some View {
        let start = hasDirectionalLight ? UnitPoint(x: pointer.x, y: pointer.y) : UnitPoint.topLeading
        let end = hasDirectionalLight ? UnitPoint(x: 1 - pointer.x, y: 1 - pointer.y) : UnitPoint.bottomTrailing
        return ZStack {
            shape.strokeBorder(LinearGradient(colors: [.white.opacity(tilting ? 0.44 : 0.26), Self.iridescentCyan.opacity(tilting ? 0.34 : 0.14), mvpAccent.opacity(tilting ? 0.42 : 0.24), .white.opacity(0.07), mvpSecondary.opacity(tilting ? 0.30 : 0.16)], startPoint: start, endPoint: end), lineWidth: 1.2)
            shape.inset(by: 1.2).strokeBorder(Color.white.opacity(0.06), lineWidth: 0.5)
        }.allowsHitTesting(false)
    }

    // MARK: - Telemetry Sections

    private var telemetryHeader: some View {
        let refDate = report?.generatedDate ?? Date()
        return VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 7) {
                Circle().fill(mvpAccent).frame(width: 6.5, height: 6.5).shadow(color: mvpAccent.opacity(0.9), radius: 4)
                Text("LEASH // ORBIT DEBRIEF").font(.system(size: 10, weight: .bold, design: .monospaced)).tracking(1.3).foregroundStyle(Self.inkPrimary).lineLimit(1).minimumScaleFactor(0.85)
                Spacer(minLength: 6)
                badge(IOSReceiptFormatting.missionCode(date: refDate, period: period), tint: .white, text: Self.inkSecondary, fill: 0.065, stroke: 0.12)
            }
            HStack(spacing: 8) {
                Text(verbatim: IOSReceiptFormatting.dateWindowLabel(date: refDate, period: period)).font(.system(size: 9.5, weight: .medium, design: .monospaced)).tracking(0.5).foregroundStyle(Self.inkMuted).lineLimit(1).minimumScaleFactor(0.85)
                Spacer(minLength: 6)
                if let tz = report?.timezone, !tz.isEmpty {
                    Text(verbatim: tz).font(.system(size: 9.5, design: .monospaced)).foregroundStyle(Color.white.opacity(0.48)).lineLimit(1)
                }
            }
        }
    }

    private var heroMetricBlock: some View {
        let cost = totals?.costUsd ?? 0
        let delta = UsageFormat.delta(current: cost, previous: report?.previous?.costUsd)
        return VStack(alignment: .leading, spacing: 5) {
            HStack(spacing: 7) {
                microLabel("ESTIMATED API VALUE")
                    .lineLimit(1)
                    .minimumScaleFactor(0.85)
                Spacer(minLength: 4)
                if let delta {
                    let c = delta.increased ? Self.amber : Self.emerald
                    badge("\(delta.text) \(period.comparisonCaption)", tint: c, text: c, fill: 0.15, stroke: 0.28)
                }
            }
            Text(verbatim: UsageFormat.usd(cost))
                .font(.system(size: 38, weight: .bold, design: .rounded).monospacedDigit()).tracking(-0.8)
                .foregroundStyle(LinearGradient(colors: [.white, Color(white: 0.80)], startPoint: .top, endPoint: .bottom))
                .lineLimit(1).minimumScaleFactor(0.72).contentTransition(.numericText())
            HStack(spacing: 8) {
                Text("\(compactNumber(totals?.totalTokens ?? 0)) TOKENS")
                    .font(.system(size: 11, weight: .semibold, design: .monospaced).monospacedDigit()).foregroundStyle(Self.inkSecondary)
                if let hit = totals?.cacheHitRate {
                    let high = hit >= 0.50, tint = high ? Self.emerald : Color.white
                    HStack(spacing: 4) {
                        Image(systemName: "bolt.fill").font(.system(size: 8.5, weight: .bold))
                        Text("Cache \(Int((hit * 100).rounded()))%").font(.system(size: 10, weight: .semibold, design: .monospaced).monospacedDigit())
                    }
                    .foregroundStyle(high ? Self.emerald : Self.inkSecondary)
                    .padding(.horizontal, 8).padding(.vertical, 2.5)
                    .background(tint.opacity(high ? 0.14 : 0.08), in: Capsule())
                    .overlay { Capsule().strokeBorder(tint.opacity(high ? 0.36 : 0.13), lineWidth: 0.75) }
                } else {
                    badge(String(localized: "STANDBY"), tint: .white, text: Self.inkMuted, fill: 0.06, stroke: 0.10)
                }
            }
        }
    }

    private var mvpSpotlight: some View {
        let shape = RoundedRectangle(cornerRadius: 14, style: .continuous)
        return HStack(spacing: 11) {
            if let mvp = mvpAgent {
                IOSReceiptAgentOrb(agent: mvp.id, accent: mvpAccent, secondary: mvpSecondary, pulsing: !forExport)
                VStack(alignment: .leading, spacing: 2) {
                    microLabel("MVP AGENT", color: mvpAccent)
                    Text(verbatim: Self.displayAgentName(mvp.id, fallback: mvp.label))
                        .font(.system(size: 14, weight: .semibold)).foregroundStyle(Self.inkPrimary).lineLimit(1)
                }
                Spacer(minLength: 6)
                VStack(alignment: .trailing, spacing: 3) {
                    badge(String(localized: "\(mvpSharePct)% SHARE"), tint: mvpAccent, text: mvpAccent, fill: 0.16, stroke: 0.34)
                    Text(verbatim: "\(compactNumber(mvp.totalTokens)) tok")
                        .font(.system(size: 10.5, weight: .medium, design: .monospaced).monospacedDigit()).foregroundStyle(Self.inkSecondary)
                }
            } else {
                ZStack {
                    Circle().fill(Color.white.opacity(0.06)).frame(width: 36, height: 36)
                    Image(systemName: "dot.radiowaves.left.and.right").font(.system(size: 14, weight: .medium)).foregroundStyle(Self.inkMuted)
                }
                VStack(alignment: .leading, spacing: 2) {
                    microLabel("MVP AGENT")
                    Text("Awaiting orbital telemetry").font(.system(size: 13, weight: .medium)).foregroundStyle(Self.inkSecondary)
                }
                Spacer(minLength: 0)
            }
        }
        .padding(.horizontal, 12).padding(.vertical, 9)
        .background(Color.white.opacity(0.045), in: shape)
        .overlay { shape.strokeBorder(mvpAgent != nil ? mvpAccent.opacity(0.28) : Color.white.opacity(0.09), lineWidth: 0.9) }
    }

    private var energyMixSection: some View {
        let rows = Array(activeAgents.prefix(4))
        return VStack(alignment: .leading, spacing: 7) {
            HStack {
                microLabel("AGENT ENERGY MIX"); Spacer()
                Text("\(activeAgents.count) ACTIVE").font(.system(size: 9, weight: .medium, design: .monospaced)).foregroundStyle(Color.white.opacity(0.36))
            }
            energyBar(rows: rows)
            if !rows.isEmpty {
                VStack(spacing: 4) {
                    ForEach(rows) { row in
                        HStack(spacing: 7) {
                            Circle().fill(Self.agentAccent(for: row.id)).frame(width: 6.5, height: 6.5)
                            Text(verbatim: Self.displayAgentName(row.id, fallback: row.label)).font(.system(size: 11.5, weight: .medium)).foregroundStyle(Self.inkPrimary).lineLimit(1)
                            Spacer(minLength: 6)
                            Text(verbatim: "\(compactNumber(row.totalTokens)) tok").font(.system(size: 10, design: .monospaced).monospacedDigit()).foregroundStyle(Self.inkMuted)
                            Text(verbatim: UsageFormat.usd(row.costUsd)).font(.system(size: 11, weight: .semibold, design: .monospaced).monospacedDigit()).foregroundStyle(Self.inkPrimary).frame(minWidth: 50, alignment: .trailing)
                        }
                    }
                }.padding(.top, 1)
            }
        }
    }

    private func energyBar(rows: [UsageAgentRow]) -> some View {
        let totalCost = rows.reduce(0) { $0 + $1.costUsd }, totalTok = rows.reduce(0) { $0 + $1.totalTokens }
        let segments: [(id: String, frac: Double)] = rows.map { r in
            (r.id, totalCost > 0 ? r.costUsd / totalCost : (totalTok > 0 ? Double(r.totalTokens) / Double(totalTok) : 1 / Double(max(rows.count, 1))))
        }
        return Canvas { ctx, size in
            let h = size.height
            ctx.fill(Path(roundedRect: CGRect(origin: .zero, size: size), cornerRadius: h / 2), with: .color(Color.white.opacity(0.08)))
            guard !segments.isEmpty, size.width > 0 else { return }
            let gap: CGFloat = segments.count > 1 ? 2.5 : 0
            let usable = max(0, size.width - gap * CGFloat(segments.count - 1))
            var x: CGFloat = 0
            for (idx, seg) in segments.enumerated() {
                let rawW = idx == segments.count - 1 ? size.width - x : usable * CGFloat(seg.frac)
                let rect = CGRect(x: x, y: 0, width: min(max(4, rawW), max(0, size.width - x)), height: h)
                let grad = Gradient(colors: [Self.agentAccent(for: seg.id), Self.agentSecondary(for: seg.id)])
                ctx.fill(Path(roundedRect: rect, cornerRadius: h / 2), with: .linearGradient(grad, startPoint: CGPoint(x: rect.minX, y: 0), endPoint: CGPoint(x: rect.maxX, y: 0)))
                x += rect.width + gap
            }
        }.frame(height: 7)
    }

    private var telemetryGrid: some View {
        let t = totals, cachedRead = t?.cachedReadTokens ?? 0
        let shape = RoundedRectangle(cornerRadius: 12, style: .continuous)
        return VStack(spacing: 0) {
            HStack(spacing: 0) {
                telemetryCell(label: "TURNS", value: "\(t?.turns ?? 0)", tint: Self.inkPrimary)
                Rectangle().fill(Color.white.opacity(0.08)).frame(width: 1)
                telemetryCell(label: "INPUT / OUTPUT", value: "↑\(compactNumber(t?.inputTokens ?? 0)) ↓\(compactNumber(t?.outputTokens ?? 0))", tint: Self.inkPrimary)
            }
            Rectangle().fill(Color.white.opacity(0.08)).frame(height: 1)
            HStack(spacing: 0) {
                telemetryCell(label: "TOP MODEL", value: topModel?.model ?? "—", tint: Self.inkPrimary, truncateMiddle: true)
                Rectangle().fill(Color.white.opacity(0.08)).frame(width: 1)
                telemetryCell(label: "CACHE SAVED", value: "\(compactNumber(cachedRead)) tok", tint: cachedRead > 0 ? Self.emerald : Self.inkSecondary)
            }
        }
        .background(Color.white.opacity(0.035), in: shape)
        .overlay { shape.strokeBorder(Color.white.opacity(0.09), lineWidth: 0.85) }
    }

    private func telemetryCell(label: LocalizedStringKey, value: String, tint: Color, truncateMiddle: Bool = false) -> some View {
        VStack(alignment: .leading, spacing: 2.5) {
            microLabel(label, size: 8.5)
            Text(verbatim: value)
                .font(.system(size: 11.5, weight: .semibold, design: .monospaced).monospacedDigit())
                .foregroundStyle(tint).lineLimit(1).minimumScaleFactor(0.84).truncationMode(truncateMiddle ? .middle : .tail)
        }.frame(maxWidth: .infinity, alignment: .leading).padding(.horizontal, 10).padding(.vertical, 7)
    }

    private var perforationRule: some View {
        Canvas { ctx, size in
            var path = Path()
            path.move(to: CGPoint(x: 0, y: size.height / 2))
            path.addLine(to: CGPoint(x: size.width, y: size.height / 2))
            ctx.stroke(path, with: .color(Color.white.opacity(0.16)), style: StrokeStyle(lineWidth: 1, dash: [3.5, 4]))
        }.frame(height: 4)
    }

    private var debriefFooter: some View {
        let bars: [CGFloat] = [1.5, 0.8, 2.2, 1.0, 1.6, 0.8, 2.0, 1.0]
        return HStack(spacing: 8) {
            Text("ORBIT TELEMETRY · LEASH").font(.system(size: 8.5, weight: .semibold, design: .monospaced)).tracking(1.1).foregroundStyle(Color.white.opacity(0.36))
            Spacer(minLength: 6)
            Text(period == .days7 ? LocalizedStringKey("7D LOG") : LocalizedStringKey("24H LOG")).font(.system(size: 8.5, weight: .medium, design: .monospaced)).tracking(0.9).foregroundStyle(Color.white.opacity(0.34))
            HStack(spacing: 1.5) {
                ForEach(Array(bars.enumerated()), id: \.offset) { _, w in Rectangle().fill(Color.white.opacity(0.28)).frame(width: w, height: 10) }
            }
        }
    }

    private func microLabel(_ text: LocalizedStringKey, size: CGFloat = 9, color: Color = inkMuted) -> some View {
        Text(text).font(.system(size: size, weight: .semibold, design: .monospaced)).tracking(1.2).foregroundStyle(color)
    }

    private func badge(_ text: String, tint: Color, text fg: Color, fill: Double, stroke: Double) -> some View {
        Text(verbatim: text)
            .font(.system(size: 9.5, weight: .semibold, design: .monospaced).monospacedDigit()).foregroundStyle(fg)
            .padding(.horizontal, 7).padding(.vertical, 2.5)
            .background(tint.opacity(fill), in: Capsule())
            .overlay { Capsule().strokeBorder(tint.opacity(stroke), lineWidth: 0.75) }
    }

    static func agentAccent(for id: String) -> Color { Theme.agentTint(for: id.lowercased()) }
    static func agentSecondary(for id: String) -> Color {
        switch id.lowercased() {
        case "claude": return Color(red: 0.96, green: 0.62, blue: 0.42)
        case "codex": return Color(red: 0.30, green: 0.86, blue: 0.72)
        case "agy": return Color(red: 0.69, green: 0.46, blue: 0.99)
        default: return Color(red: 0.54, green: 0.66, blue: 1.0)
        }
    }
    private static func displayAgentName(_ id: String, fallback: String) -> String {
        switch id.lowercased() {
        case "agy": return "Antigravity"
        case "claude": return "Claude Code"
        case "codex": return "Codex"
        default: return fallback.isEmpty ? id : fallback
        }
    }
}

private struct IOSReceiptDotMatrix: View, Equatable {
    static func == (lhs: Self, rhs: Self) -> Bool { true }
    var body: some View {
        Canvas { ctx, size in
            var path = Path()
            for y in stride(from: CGFloat(10), to: size.height, by: 14) {
                for x in stride(from: CGFloat(10), to: size.width, by: 14) {
                    path.addEllipse(in: CGRect(x: x, y: y, width: 1.2, height: 1.2))
                }
            }
            ctx.fill(path, with: .color(Color.white.opacity(0.032)))
        }.allowsHitTesting(false)
    }
}

private struct IOSReceiptAgentOrb: View {
    let agent: String
    let accent: Color
    let secondary: Color
    var pulsing: Bool = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var breathe = false

    var body: some View {
        ZStack {
            Circle()
                .fill(RadialGradient(colors: [accent.opacity(pulsing ? 0.26 : 0.16), .clear], center: .center, startRadius: 6, endRadius: 26))
                .frame(width: 48, height: 48).scaleEffect(pulsing && breathe && !reduceMotion ? 1.06 : 0.96)
            Circle()
                .fill(Color(red: 0.10, green: 0.12, blue: 0.17)).frame(width: 36, height: 36)
                .shadow(color: accent.opacity(0.24), radius: 7, y: 2)
                .overlay { Circle().strokeBorder(LinearGradient(colors: [accent.opacity(0.62), secondary.opacity(0.28)], startPoint: .topLeading, endPoint: .bottomTrailing), lineWidth: 1.2) }
            AgentIcon(agent: agent, size: 18)
        }
        .frame(width: 40, height: 40)
        .onAppear {
            guard pulsing, !reduceMotion else { return }
            withAnimation(.easeInOut(duration: 2.6).repeatForever(autoreverses: true)) { breathe = true }
        }
    }
}

enum IOSReceiptFormatting {
    private static let missionFmt = make("yyMMdd"), fileFmt = make("yyyy-MM-dd")
    private static func make(_ pattern: String) -> DateFormatter {
        let fmt = DateFormatter(); fmt.locale = Locale(identifier: "en_US_POSIX"); fmt.dateFormat = pattern; return fmt
    }
    static func fileStamp(_ date: Date) -> String { fileFmt.string(from: date) }
    static func missionCode(date: Date, period: UsagePeriod) -> String { "ORB-\(missionFmt.string(from: date))·\(period == .days7 ? "7D" : "D1")" }
    static func dateWindowLabel(date: Date, period: UsagePeriod) -> String {
        let endStr = date.formatted(.dateTime.year().month(.abbreviated).day()).uppercased()
        if period == .days7, let start = Calendar.current.date(byAdding: .day, value: -6, to: date) {
            let startStr = start.formatted(.dateTime.month(.abbreviated).day()).uppercased()
            return String(localized: "\(startStr) – \(endStr) · 7D")
        }
        return String(localized: "\(endStr) · 24H")
    }
}
#endif
