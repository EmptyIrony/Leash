import AppKit
import SwiftUI
import UniformTypeIdentifiers

// MARK: - Daily Cyber Receipt Sheet

/// Modal collector's sheet presenting an interactive 3D-tilting Holographic Daily Cyber Receipt
/// for Today or 7 Days, with 2x Retina PNG clipboard copy and file export.
struct MacDailyReceiptSheet: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    @State private var period: UsagePeriod
    @State private var report: UsageReport?
    @State private var loading = false
    @State private var pointer = CGPoint(x: 0.5, y: 0.5)
    @State private var hovering = false
    @State private var cardSize = CGSize(width: 440, height: 520)
    @State private var copiedFeedback = false
    @State private var copyResetTask: Task<Void, Never>?

    static let cardWidth: CGFloat = 440
    private static let maxTilt: Double = 5.5

    init(initialPeriod: UsagePeriod = .today) { _period = State(initialValue: initialPeriod == .days7 ? .days7 : .today) }
    private var activeReport: UsageReport? { (report?.period == period ? report : nil) ?? model.usageReports[period] }
    private var tiltX: Double { hovering && !reduceMotion ? -(pointer.y - 0.5) * 2 * Self.maxTilt : 0 }
    private var tiltY: Double { hovering && !reduceMotion ? (pointer.x - 0.5) * 2 * Self.maxTilt : 0 }

    var body: some View {
        VStack(spacing: 0) {
            MacSheetHeader("Orbit Debrief", cancelShortcut: true, close: { dismiss() }) {
                Picker("Period", selection: $period) { Text("Today").tag(UsagePeriod.today); Text("7 Days").tag(UsagePeriod.days7) }
                    .pickerStyle(.segmented).labelsHidden().frame(width: 148)
            } subtitle: {
                if loading && activeReport == nil { Text("Syncing orbital telemetry…") }
                else if let err = model.usageError, activeReport == nil { Text(verbatim: err) }
                else { Text("Move pointer across card to inspect finish · export at 2x Retina") }
            }
            Divider().overlay(Theme.hairline)
            stage.padding(.horizontal, 44).padding(.vertical, 34).frame(maxWidth: .infinity).background(Theme.bgSunken.opacity(0.55))
            MacSheetFooter {
                if loading {
                    HStack(spacing: 6) { ProgressView().controlSize(.small); Text("Refreshing telemetry…").foregroundStyle(Theme.textSecondary) }
                } else if let r = activeReport {
                    Text("Updated \(r.generatedAt.formatted(.relative(presentation: .named)))")
                } else {
                    Text("2x Retina PNG export")
                }
            } actions: {
                Button(action: copyCard) { Label(copiedFeedback ? "Copied" : "Copy Card", systemImage: copiedFeedback ? "checkmark" : "doc.on.doc") }
                    .keyboardShortcut("c", modifiers: .command).buttonStyle(.glass).controlSize(.large)
                Button(action: savePNG) { Label("Save PNG…", systemImage: "square.and.arrow.down") }
                    .keyboardShortcut("s", modifiers: .command).buttonStyle(.glass).controlSize(.large)
                Button("Done") { dismiss() }.keyboardShortcut(.defaultAction).buttonStyle(.glassProminent).controlSize(.large)
            }
        }
        .frame(width: 528).fixedSize(horizontal: false, vertical: true).background(Theme.bgBase)
        .task(id: period) { await load(period) }
        .onChange(of: period) { _, _ in LeashSoundEngine.shared.play(.swap) }
        .onDisappear { copyResetTask?.cancel() }
    }

    private var stage: some View {
        let activeHover = hovering && !reduceMotion
        let shadowX = activeHover ? -(pointer.x - 0.5) * 12 : 0
        return ZStack {
            MacDailyReceiptCard(report: activeReport, period: period, pointer: pointer, hovering: activeHover, forExport: false)
                .frame(width: Self.cardWidth)
                .environment(\.colorScheme, .dark)
                .rotation3DEffect(.degrees(tiltX), axis: (x: 1, y: 0, z: 0), perspective: 0.48)
                .rotation3DEffect(.degrees(tiltY), axis: (x: 0, y: 1, z: 0), perspective: 0.48)
                .shadow(color: .black.opacity(hovering ? 0.34 : 0.24), radius: hovering ? 22 : 16, x: shadowX, y: hovering ? 14 : 12)
                .animation(hovering ? .interactiveSpring(response: 0.18, dampingFraction: 0.84) : .spring(response: 0.46, dampingFraction: 0.72), value: pointer)
                .animation(.spring(response: 0.42, dampingFraction: 0.78), value: hovering)
        }
        .frame(width: Self.cardWidth)
        .contentShape(RoundedRectangle(cornerRadius: 22, style: .continuous))
        .onGeometryChange(for: CGSize.self) { $0.size } action: { sz in if sz.width > 1, sz.height > 1 { cardSize = sz } }
        .onContinuousHover(coordinateSpace: .local) { phase in
            switch phase {
            case .active(let loc):
                pointer = CGPoint(x: min(max(loc.x / max(cardSize.width, 1), 0), 1), y: min(max(loc.y / max(cardSize.height, 1), 0), 1))
                if !hovering { hovering = true }
            case .ended:
                hovering = false
                pointer = CGPoint(x: 0.5, y: 0.5)
            }
        }
    }

    private func load(_ target: UsagePeriod) async {
        loading = true
        defer { if period == target { loading = false } }
        if let fetched = await model.refreshUsage(period: target), period == target { report = fetched }
    }

    // MARK: - 2x Retina Export

    @MainActor
    private func renderExportCGImage() -> CGImage? {
        let card = MacDailyReceiptCard(report: activeReport, period: period, pointer: CGPoint(x: 0.22, y: 0.14), hovering: false, forExport: true)
            .frame(width: Self.cardWidth).environment(\.colorScheme, .dark)
        let renderer = ImageRenderer(content: card)
        renderer.scale = 2.0
        var cg: CGImage?
        if let dark = NSAppearance(named: .darkAqua) { dark.performAsCurrentDrawingAppearance { cg = renderer.cgImage } } else { cg = renderer.cgImage }
        return cg
    }

    @MainActor
    private func copyCard() {
        guard let cg = renderExportCGImage() else { return }
        let nsImage = NSImage(cgImage: cg, size: NSSize(width: CGFloat(cg.width) / 2, height: CGFloat(cg.height) / 2))
        NSPasteboard.general.clearContents(); NSPasteboard.general.writeObjects([nsImage])
        LeashSoundEngine.shared.play(.approve)
        MacToastCenter.shared.show(String(localized: "Receipt card copied"), systemImage: "doc.on.doc.fill", tint: Theme.success)
        copyResetTask?.cancel()
        withAnimation(Motion.quick) { copiedFeedback = true }
        copyResetTask = Task {
            try? await Task.sleep(for: .seconds(1.5))
            guard !Task.isCancelled else { return }
            withAnimation(Motion.quick) { copiedFeedback = false }
        }
    }

    @MainActor
    private func savePNG() {
        guard let cg = renderExportCGImage(), let pngData = NSBitmapImageRep(cgImage: cg).representation(using: .png, properties: [:]) else { return }
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.png]; panel.canCreateDirectories = true; panel.isExtensionHidden = false
        panel.nameFieldStringValue = "leash-orbit-debrief-\(period == .days7 ? "7d" : "today")-\(ReceiptFormatting.fileStamp(activeReport?.generatedAt ?? Date())).png"
        panel.begin { response in
            guard response == .OK, let url = panel.url else { return }
            Task { @MainActor in
                do {
                    try pngData.write(to: url, options: .atomic)
                    LeashSoundEngine.shared.play(.approve)
                    MacToastCenter.shared.show(String(localized: "Saved PNG receipt"), systemImage: "arrow.down.circle.fill", tint: Theme.success)
                } catch {
                    MacToastCenter.shared.show(error.localizedDescription, systemImage: "exclamationmark.triangle.fill", tint: Theme.danger)
                }
            }
        }
    }
}

// MARK: - Holographic Obsidian Collector's Card

/// Reusable high-craft Orbit Debrief card designed for live hover inspection and 2x `ImageRenderer` export.
struct MacDailyReceiptCard: View {
    let report: UsageReport?
    let period: UsagePeriod
    var pointer: CGPoint = CGPoint(x: 0.5, y: 0.5)
    var hovering: Bool = false
    var forExport: Bool = false

    private static let radius: CGFloat = 22
    private static let emerald = Color(red: 0.23, green: 0.86, blue: 0.58)
    private static let amber = Color(red: 0.96, green: 0.73, blue: 0.34)
    private static let inkPrimary = Color.white.opacity(0.95)
    private static let inkSecondary = Color.white.opacity(0.64)
    private static let inkMuted = Color.white.opacity(0.42)

    private var totals: UsageTotals? { report?.totals }
    private var activeAgents: [UsageAgentRow] {
        (report?.byAgent ?? []).filter { $0.costUsd > 0 || $0.totalTokens > 0 || $0.turns > 0 }
            .sorted { $0.costUsd != $1.costUsd ? $0.costUsd > $1.costUsd : $0.totalTokens > $1.totalTokens }
    }
    private var mvpAgent: UsageAgentRow? { activeAgents.first }
    private var mvpAccent: Color { mvpAgent.map { AgentAura.color(for: $0.id) } ?? Color(red: 0.46, green: 0.58, blue: 0.99) }
    private var mvpSecondary: Color { mvpAgent.map { AgentAura.secondary(for: $0.id) } ?? Color(red: 0.69, green: 0.44, blue: 0.99) }
    private var topModel: UsageModelRow? { (report?.byModel ?? []).max { $0.costUsd != $1.costUsd ? $0.costUsd < $1.costUsd : $0.totalTokens < $1.totalTokens } }
    private var mvpSharePct: Int {
        guard let mvp = mvpAgent else { return 0 }
        let totalCost = activeAgents.reduce(0) { $0 + $1.costUsd }
        if totalCost > 0 { return Int(((mvp.costUsd / totalCost) * 100).rounded()) }
        let totalTok = activeAgents.reduce(0) { $0 + $1.totalTokens }
        return totalTok > 0 ? Int(((Double(mvp.totalTokens) / Double(totalTok)) * 100).rounded()) : 0
    }

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: Self.radius, style: .continuous)
        VStack(alignment: .leading, spacing: 16) {
            telemetryHeader; heroMetricBlock; mvpSpotlight; energyMixSection; telemetryGrid; perforationRule; debriefFooter
        }
        .padding(.horizontal, 22).padding(.vertical, 20)
        .background { obsidianSurface }.overlay { specularSheenLayer }.clipShape(shape).overlay { machinedRimStroke(shape: shape) }
    }

    private var obsidianSurface: some View {
        ZStack {
            LinearGradient(colors: [Color(red: 0.085, green: 0.098, blue: 0.145), Color(red: 0.055, green: 0.063, blue: 0.095), Color(red: 0.035, green: 0.041, blue: 0.064)], startPoint: .topLeading, endPoint: .bottomTrailing)
            RadialGradient(colors: [mvpAccent.opacity(0.18), mvpSecondary.opacity(0.06), .clear], center: UnitPoint(x: 0.88, y: 0.12), startRadius: 8, endRadius: 230)
            ReceiptDotMatrix().equatable()
        }
    }

    private var hasDirectionalLight: Bool { hovering || forExport }

    private var specularSheenLayer: some View {
        let focus = hasDirectionalLight ? UnitPoint(x: pointer.x, y: pointer.y) : UnitPoint(x: 0.20, y: 0.12)
        let diagStart = hasDirectionalLight ? UnitPoint(x: pointer.x - 0.55, y: pointer.y - 0.55) : UnitPoint(x: -0.1, y: -0.1)
        let diagEnd = hasDirectionalLight ? UnitPoint(x: pointer.x + 0.55, y: pointer.y + 0.55) : UnitPoint(x: 0.9, y: 0.85)
        return ZStack {
            RadialGradient(colors: [.white.opacity(hovering ? 0.14 : 0.085), mvpSecondary.opacity(hovering ? 0.08 : 0.035), .clear], center: focus, startRadius: 6, endRadius: hovering ? 240 : 210)
            LinearGradient(stops: [.init(color: .clear, location: 0.0), .init(color: .white.opacity(hovering ? 0.075 : 0.045), location: 0.46), .init(color: mvpAccent.opacity(hovering ? 0.055 : 0.025), location: 0.54), .init(color: .clear, location: 1.0)], startPoint: diagStart, endPoint: diagEnd)
        }
        .blendMode(.plusLighter).allowsHitTesting(false)
    }

    private func machinedRimStroke(shape: RoundedRectangle) -> some View {
        let start = hasDirectionalLight ? UnitPoint(x: pointer.x, y: pointer.y) : UnitPoint.topLeading
        let end = hasDirectionalLight ? UnitPoint(x: 1 - pointer.x, y: 1 - pointer.y) : UnitPoint.bottomTrailing
        return ZStack {
            shape.strokeBorder(LinearGradient(colors: [.white.opacity(hovering ? 0.38 : 0.24), mvpAccent.opacity(hovering ? 0.34 : 0.20), .white.opacity(0.06), .white.opacity(0.16)], startPoint: start, endPoint: end), lineWidth: 1.15)
            shape.inset(by: 1.2).strokeBorder(Color.white.opacity(0.05), lineWidth: 0.5)
        }.allowsHitTesting(false)
    }

    // MARK: - Telemetry Sections

    private var telemetryHeader: some View {
        let refDate = report?.generatedAt ?? Date()
        return VStack(alignment: .leading, spacing: 5) {
            HStack(spacing: 8) {
                Circle().fill(mvpAccent).frame(width: 6, height: 6).shadow(color: mvpAccent.opacity(0.85), radius: 4)
                Text(verbatim: "LEASH // ORBIT DEBRIEF").font(.system(size: 10, weight: .bold, design: .monospaced)).tracking(1.6).foregroundStyle(Self.inkPrimary)
                Spacer(minLength: 6)
                badge(ReceiptFormatting.missionCode(date: refDate, period: period), tint: .white, text: Self.inkSecondary, fill: 0.06, stroke: 0.10)
            }
            HStack(spacing: 8) {
                Text(verbatim: ReceiptFormatting.dateWindowLabel(date: refDate, period: period)).font(.system(size: 10, weight: .medium, design: .monospaced)).tracking(0.6).foregroundStyle(Self.inkMuted)
                Spacer(minLength: 6)
                if let tz = report?.timezone, !tz.isEmpty {
                    Text(verbatim: tz).font(.system(size: 9.5, design: .monospaced)).foregroundStyle(Color.white.opacity(0.32)).lineLimit(1)
                }
            }
        }
    }

    private var heroMetricBlock: some View {
        let cost = totals?.costUsd ?? 0
        let delta = UsageFormat.delta(current: cost, previous: report?.previous?.costUsd)
        return VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 8) {
                microLabel("ESTIMATED API VALUE")
                if let delta {
                    let c = delta.increased ? Self.amber : Self.emerald
                    badge("\(delta.text) \(period.comparisonCaption)", tint: c, text: c, fill: 0.14, stroke: 0.25)
                }
            }
            Text(verbatim: UsageFormat.usd(cost))
                .font(.system(size: 42, weight: .bold, design: .monospaced).monospacedDigit()).tracking(-1.0)
                .foregroundStyle(LinearGradient(colors: [.white, Color(white: 0.78)], startPoint: .top, endPoint: .bottom))
                .lineLimit(1).minimumScaleFactor(0.75).contentTransition(.numericText())
            HStack(spacing: 8) {
                Text(verbatim: "\(compactNumber(totals?.totalTokens ?? 0)) TOKENS")
                    .font(.system(size: 11.5, weight: .semibold, design: .monospaced).monospacedDigit()).foregroundStyle(Self.inkSecondary)
                if let hit = totals?.cacheHitRate {
                    let high = hit >= 0.50
                    let tint = high ? Self.emerald : Color.white
                    HStack(spacing: 4) {
                        Image(systemName: "bolt.fill").font(.system(size: 8.5, weight: .bold))
                        Text(verbatim: "Cache \(Int((hit * 100).rounded()))%").font(.system(size: 10.5, weight: .semibold, design: .monospaced).monospacedDigit())
                    }
                    .foregroundStyle(high ? Self.emerald : Self.inkSecondary)
                    .padding(.horizontal, 8).padding(.vertical, 3)
                    .background(tint.opacity(high ? 0.14 : 0.08), in: Capsule())
                    .overlay { Capsule().strokeBorder(tint.opacity(high ? 0.35 : 0.12), lineWidth: 0.75) }
                } else {
                    badge("STANDBY", tint: .white, text: Self.inkMuted, fill: 0.06, stroke: 0.09)
                }
            }
        }
    }

    private var mvpSpotlight: some View {
        let shape = RoundedRectangle(cornerRadius: 14, style: .continuous)
        return HStack(spacing: 12) {
            if let mvp = mvpAgent {
                ReceiptObsidianOrb(agent: mvp.id, size: 38, pulsing: !forExport).frame(width: 44, height: 44)
                VStack(alignment: .leading, spacing: 2) {
                    microLabel("MVP AGENT", color: mvpAccent)
                    Text(verbatim: mvp.label).font(.system(size: 14.5, weight: .semibold)).foregroundStyle(Self.inkPrimary).lineLimit(1)
                }
                Spacer(minLength: 8)
                VStack(alignment: .trailing, spacing: 3) {
                    badge("\(mvpSharePct)% SHARE", tint: mvpAccent, text: mvpAccent, fill: 0.15, stroke: 0.32)
                    Text(verbatim: "\(UsageFormat.usd(mvp.costUsd)) · \(mvp.turns) turns").font(.system(size: 10, design: .monospaced).monospacedDigit()).foregroundStyle(Self.inkMuted)
                }
            } else {
                ZStack {
                    Circle().fill(Color.white.opacity(0.06)).frame(width: 38, height: 38)
                    Image(systemName: "dot.radiowaves.left.and.right").font(.system(size: 15, weight: .medium)).foregroundStyle(Self.inkMuted)
                }
                VStack(alignment: .leading, spacing: 2) {
                    microLabel("MVP AGENT")
                    Text(verbatim: "Awaiting orbital telemetry").font(.system(size: 13, weight: .medium)).foregroundStyle(Self.inkSecondary)
                }
                Spacer()
            }
        }
        .padding(.horizontal, 13).padding(.vertical, 10)
        .background(Color.white.opacity(0.042), in: shape)
        .overlay { shape.strokeBorder(mvpAgent != nil ? mvpAccent.opacity(0.24) : Color.white.opacity(0.08), lineWidth: 0.9) }
    }

    private var energyMixSection: some View {
        let rows = Array(activeAgents.prefix(4))
        return VStack(alignment: .leading, spacing: 8) {
            HStack {
                microLabel("AGENT ENERGY MIX"); Spacer()
                Text(verbatim: "\(activeAgents.count) ACTIVE").font(.system(size: 9, weight: .medium, design: .monospaced)).foregroundStyle(Color.white.opacity(0.34))
            }
            energyBar(rows: rows)
            if !rows.isEmpty {
                VStack(spacing: 4.5) {
                    ForEach(rows) { row in
                        HStack(spacing: 7) {
                            Circle().fill(AgentAura.color(for: row.id)).frame(width: 6.5, height: 6.5)
                            Text(verbatim: row.label).font(.system(size: 11.5, weight: .medium)).foregroundStyle(Self.inkPrimary).lineLimit(1)
                            Spacer(minLength: 8)
                            Text(verbatim: "\(compactNumber(row.totalTokens)) tok").font(.system(size: 10.5, design: .monospaced).monospacedDigit()).foregroundStyle(Self.inkMuted)
                            Text(verbatim: UsageFormat.usd(row.costUsd)).font(.system(size: 11, weight: .semibold, design: .monospaced).monospacedDigit()).foregroundStyle(Self.inkPrimary).frame(minWidth: 52, alignment: .trailing)
                        }
                    }
                }.padding(.top, 2)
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
                let grad = Gradient(colors: [AgentAura.color(for: seg.id), AgentAura.secondary(for: seg.id)])
                ctx.fill(Path(roundedRect: rect, cornerRadius: h / 2), with: .linearGradient(grad, startPoint: CGPoint(x: rect.minX, y: 0), endPoint: CGPoint(x: rect.maxX, y: 0)))
                x += rect.width + gap
            }
        }.frame(height: 8)
    }

    private var telemetryGrid: some View {
        let t = totals, cachedRead = t?.cachedReadTokens ?? 0
        let shape = RoundedRectangle(cornerRadius: 12, style: .continuous)
        return VStack(spacing: 0) {
            HStack(spacing: 0) {
                telemetryCell(label: "TURNS", value: "\(t?.turns ?? 0)", tint: Self.inkPrimary)
                Rectangle().fill(Color.white.opacity(0.08)).frame(width: 1)
                telemetryCell(label: "IN / OUT", value: "↑\(compactNumber(t?.inputTokens ?? 0))  ↓\(compactNumber(t?.outputTokens ?? 0))", tint: Self.inkPrimary)
            }
            Rectangle().fill(Color.white.opacity(0.08)).frame(height: 1)
            HStack(spacing: 0) {
                telemetryCell(label: "TOP MODEL", value: topModel?.model ?? "—", tint: Self.inkPrimary, truncateMiddle: true)
                Rectangle().fill(Color.white.opacity(0.08)).frame(width: 1)
                telemetryCell(label: "CACHE SAVED", value: "\(compactNumber(cachedRead)) tok", tint: cachedRead > 0 ? Self.emerald : Self.inkSecondary)
            }
        }.background(Color.white.opacity(0.032), in: shape).overlay { shape.strokeBorder(Color.white.opacity(0.09), lineWidth: 0.85) }
    }

    private func telemetryCell(label: String, value: String, tint: Color, truncateMiddle: Bool = false) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            microLabel(label, size: 8.5)
            Text(verbatim: value)
                .font(.system(size: 12, weight: .semibold, design: .monospaced).monospacedDigit())
                .foregroundStyle(tint).lineLimit(1).truncationMode(truncateMiddle ? .middle : .tail)
        }
        .frame(maxWidth: .infinity, alignment: .leading).padding(.horizontal, 12).padding(.vertical, 9)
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
        return VStack(alignment: .leading, spacing: 8) {
            Text(verbatim: debriefNote).font(.system(size: 11.5, weight: .medium)).foregroundStyle(Color.white.opacity(0.76)).lineLimit(1).minimumScaleFactor(0.88)
            HStack(spacing: 8) {
                Text(verbatim: "LEASH.APP · \(period == .days7 ? "7D LOG" : "24H LOG")").font(.system(size: 8.5, weight: .semibold, design: .monospaced)).tracking(1.2).foregroundStyle(Color.white.opacity(0.32))
                Spacer()
                Text(verbatim: "VERIFIED TELEMETRY").font(.system(size: 8.5, weight: .medium, design: .monospaced)).tracking(1.0).foregroundStyle(Color.white.opacity(0.32))
                HStack(spacing: 1.5) {
                    ForEach(Array(bars.enumerated()), id: \.offset) { _, w in Rectangle().fill(Color.white.opacity(0.28)).frame(width: w, height: 10) }
                }
            }
        }
    }

    private var debriefNote: String {
        guard let t = totals, t.turns > 0 || t.totalTokens > 0 else { return "Orbit quiet — engines idling on standby." }
        if let hit = t.cacheHitRate, hit >= 0.75 { return "Prompt cache singing at \(Int((hit * 100).rounded()))% — barely touched cold silicon." }
        if t.costUsd >= 50 { return "Heavy-lift orbit — \(UsageFormat.usd(t.costUsd)) in API firepower logged." }
        if activeAgents.count >= 2 { return "\(activeAgents.count)-agent orbital relay locked across \(t.turns) turns." }
        if let hit = t.cacheHitRate, hit >= 0.50 { return "Clean burn — \(compactNumber(t.cachedReadTokens)) tokens served hot from cache." }
        return "\(t.turns) turns in orbit — steady burn, zero turbulence."
    }

    private func microLabel(_ text: String, size: CGFloat = 9, color: Color = inkMuted) -> some View {
        Text(verbatim: text).font(.system(size: size, weight: .semibold, design: .monospaced)).tracking(1.3).foregroundStyle(color)
    }

    private func badge(_ text: String, tint: Color, text fg: Color, fill: Double, stroke: Double) -> some View {
        Text(verbatim: text)
            .font(.system(size: 9.5, weight: .semibold, design: .monospaced).monospacedDigit()).foregroundStyle(fg)
            .padding(.horizontal, 7).padding(.vertical, 2.5)
            .background(tint.opacity(fill), in: Capsule())
            .overlay { Capsule().strokeBorder(tint.opacity(stroke), lineWidth: 0.75) }
    }
}

private struct ReceiptDotMatrix: View, Equatable {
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

private struct ReceiptObsidianOrb: View {
    let agent: String
    var size: CGFloat = 38
    var pulsing: Bool = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var breathe = false

    private var primary: Color { AgentAura.color(for: agent) }
    private var secondary: Color { AgentAura.secondary(for: agent) }

    var body: some View {
        ZStack {
            Circle()
                .fill(RadialGradient(colors: [primary.opacity(pulsing ? 0.24 : 0.14), .clear], center: .center, startRadius: size * 0.2, endRadius: size * 0.78))
                .frame(width: size * 1.45, height: size * 1.45)
                .scaleEffect(pulsing && breathe && !reduceMotion ? 1.05 : 0.98)
            Circle()
                .fill(Color(red: 0.10, green: 0.12, blue: 0.16))
                .frame(width: size, height: size).shadow(color: primary.opacity(0.18), radius: 7, y: 2)
                .overlay { Circle().strokeBorder(LinearGradient(colors: [primary.opacity(0.55), secondary.opacity(0.24)], startPoint: .topLeading, endPoint: .bottomTrailing), lineWidth: 1.2) }
            glyph.frame(width: size * 0.5, height: size * 0.5).accessibilityHidden(true)
        }
        .onAppear {
            guard pulsing, !reduceMotion else { return }
            withAnimation(.easeInOut(duration: 2.6).repeatForever(autoreverses: true)) { breathe = true }
        }
    }

    @ViewBuilder private var glyph: some View {
        switch agent {
        case "claude": Image("ProviderClaude").resizable().scaledToFit()
        case "codex": Image("ProviderOpenAI").renderingMode(.template).resizable().scaledToFit().foregroundStyle(Color.white)
        default: Image("ProviderGemini").resizable().scaledToFit()
        }
    }
}

private enum ReceiptFormatting {
    private static let missionFmt = make("yyMMdd"), fileFmt = make("yyyy-MM-dd"), shortDayFmt = make("MMM dd"), fullDayFmt = make("MMM dd, yyyy")
    private static func make(_ pattern: String) -> DateFormatter {
        let fmt = DateFormatter(); fmt.locale = Locale(identifier: "en_US_POSIX"); fmt.dateFormat = pattern; return fmt
    }
    static func fileStamp(_ date: Date) -> String { fileFmt.string(from: date) }
    static func missionCode(date: Date, period: UsagePeriod) -> String { "ORB-\(missionFmt.string(from: date))·\(period == .days7 ? "7D" : "D1")" }
    static func dateWindowLabel(date: Date, period: UsagePeriod) -> String {
        if period == .days7, let start = Calendar.current.date(byAdding: .day, value: -6, to: date) {
            return "\(shortDayFmt.string(from: start).uppercased()) – \(fullDayFmt.string(from: date).uppercased()) · 7D ROLLING"
        }
        return "\(fullDayFmt.string(from: date).uppercased()) · 24H WINDOW"
    }
}
