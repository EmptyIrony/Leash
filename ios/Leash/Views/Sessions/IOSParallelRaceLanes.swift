#if os(iOS)
import SwiftUI

// MARK: - Parallel Race Models & Setup Pill

struct IOSRaceLane: Identifiable {
    enum Status: Equatable { case launching, running, finished, stopped, failed(String) }

    let id: String; let agentId: String; let label: String
    var sessionId: String?; var status: Status = .launching
    var startedAt: Date; var finishedAt: Date?; var finishRank: Int?

    var isLaunching: Bool { status == .launching }; var isRunningState: Bool { status == .running }
    var isFinished: Bool { status == .finished }; var isStopped: Bool { status == .stopped }
    var errorMessage: String? { if case .failed(let msg) = status { return msg }; return nil }
    var rankTint: Color { finishRank == 1 ? Theme.success : (finishRank == 2 ? Theme.attention : Theme.textSecondary) }
    var shortLabel: String {
        switch agentId {
        case "agy": return "AGY"
        case "claude": return "Claude"
        case "codex": return "Codex"
        default: return label
        }
    }
}

struct IOSRaceAgentPill: View {
    let agent: AgentInfo; let ready: Bool; let selected: Bool; let action: () -> Void
    private var tint: Color { Theme.agentTint(for: agent.id) }

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: Theme.Radius.row, style: .continuous)
        Button(action: action) {
            HStack(spacing: 8) {
                AgentIcon(agent: agent.id, size: 17).opacity(ready ? 1 : 0.4)
                VStack(alignment: .leading, spacing: 1) {
                    Text(verbatim: agent.label).font(.subheadline.weight(selected ? .semibold : .medium))
                        .foregroundStyle(ready ? Theme.textPrimary : Theme.textTertiary).lineLimit(1)
                    Text(ready ? (selected ? "Racing" : "Ready") : "Offline").font(.caption2.weight(.medium))
                        .foregroundStyle(selected ? tint : Theme.textTertiary)
                }
                Spacer(minLength: 4)
                if ready {
                    Image(systemName: selected ? "checkmark.circle.fill" : "circle")
                        .font(.system(size: 15, weight: .semibold)).foregroundStyle(selected ? tint : Theme.textTertiary.opacity(0.45))
                }
            }
            .padding(.horizontal, 11).padding(.vertical, 10).frame(maxWidth: .infinity, alignment: .leading)
            .background(selected ? tint.opacity(0.15) : Theme.bgRaised, in: shape)
            .overlay { shape.strokeBorder(selected ? tint.opacity(0.62) : Theme.hairline, lineWidth: selected ? 1.5 : 1) }
            .scaleEffect(selected ? 1.0 : 0.98).contentShape(shape)
        }.buttonStyle(.pressable).disabled(!ready).animation(.spring(duration: 0.26, bounce: 0.30), value: selected)
    }
}

// MARK: - Live Arena (Scoreboard Strip + Swipeable Lane Pager)

struct IOSRaceArenaView: View {
    let lanes: [IOSRaceLane]; @Binding var selectedLaneId: String
    let onFinish: (String, Bool) -> Void; let onFail: (String, String) -> Void; let onAdopt: (String) -> Void
    @Environment(AppModel.self) private var model

    var body: some View {
        VStack(spacing: 10) {
            HStack(spacing: 6) {
                ForEach(lanes) { lane in
                    IOSRaceScoreboardPill(
                        lane: lane, store: lane.sessionId.flatMap { model.existingStore($0) },
                        isSelected: selectedLaneId == lane.id, compact: lanes.count >= 3,
                        onSelect: {
                            guard selectedLaneId != lane.id else { return }
                            withAnimation(.spring(duration: 0.30, bounce: 0.20)) { selectedLaneId = lane.id }
                        },
                        onFinish: { onFinish(lane.id, $0) }, onFail: { onFail(lane.id, $0) }
                    )
                }
            }.padding(.horizontal, 14).padding(.top, 10)

            TabView(selection: $selectedLaneId) {
                ForEach(lanes) { lane in
                    IOSRaceLaneCard(
                        lane: lane, store: lane.sessionId.flatMap { model.existingStore($0) },
                        isSelected: selectedLaneId == lane.id, onAdopt: onAdopt
                    ).padding(.horizontal, 14).padding(.bottom, 12).tag(lane.id)
                }
            }
            .tabViewStyle(.page(indexDisplayMode: .never))
            .onChange(of: selectedLaneId) { _, _ in Haptics.selection() }
        }
    }
}

// MARK: - Scoreboard Pill (Always Mounted -> Reliable Settlement Observer)

private struct IOSRaceScoreboardPill: View {
    let lane: IOSRaceLane; let store: ChatStore?; let isSelected: Bool; let compact: Bool
    let onSelect: () -> Void; let onFinish: (Bool) -> Void; let onFail: (String) -> Void
    private var tint: Color { Theme.agentTint(for: lane.agentId) }
    private var isLive: Bool { lane.isLaunching || (store?.running ?? lane.isRunningState) }

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: Theme.Radius.row, style: .continuous)
        let border: Color = isSelected ? tint.opacity(0.75) : (lane.finishRank == 1 ? Theme.success.opacity(0.55) : Theme.hairline)
        let bar: Color = lane.errorMessage != nil ? Theme.danger : (lane.finishRank == 1 ? Theme.success : (isLive ? tint : tint.opacity(0.45)))
        Button(action: onSelect) {
            VStack(alignment: .leading, spacing: 5) {
                HStack(spacing: 4) {
                    AgentIcon(agent: lane.agentId, size: 13)
                    Text(verbatim: compact ? lane.shortLabel : lane.label).font(.caption.weight(.semibold))
                        .foregroundStyle(isSelected ? Theme.textPrimary : Theme.textSecondary)
                        .lineLimit(1).minimumScaleFactor(0.82)
                    Spacer(minLength: 2)
                    statusBadge
                }
                telemetryLine
                Capsule().fill(bar.opacity(isLive ? 0.85 : 0.72)).frame(height: 2).shimmer(isLive)
            }
            .padding(.horizontal, 9).padding(.vertical, 8).frame(maxWidth: .infinity, alignment: .leading)
            .background(isSelected ? tint.opacity(0.14) : Theme.bgRaised, in: shape)
            .overlay { shape.strokeBorder(border, lineWidth: isSelected ? 1.5 : 1) }.contentShape(shape)
        }
        .buttonStyle(.pressable)
        .onChange(of: store?.running ?? false) { was, now in if let store, was && !now { settle(store) } }
        .onChange(of: store?.latestTurnStats?.id) { _, _ in if let store, lane.isRunningState, !store.running { settle(store) } }
        .onChange(of: store?.composerError) { _, err in if let err, let store, !store.running, !hasAgentText(store) { onFail(err) } }
    }

    @ViewBuilder private var statusBadge: some View {
        if let rank = lane.finishRank {
            HStack(spacing: 2) {
                if rank == 1 { Image(systemName: "crown.fill").font(.system(size: 8.5)) }
                Text(verbatim: "#\(rank)").font(.caption2.weight(.bold).monospacedDigit())
            }
            .foregroundStyle(lane.rankTint).padding(.horizontal, 5).padding(.vertical, 2)
            .background(lane.rankTint.opacity(0.16), in: Capsule()).transition(Motion.pop)
        } else if lane.errorMessage != nil { Image(systemName: "exclamationmark.triangle.fill").font(.caption2).foregroundStyle(Theme.danger) }
        else if isLive { ActivitySpinner(size: 11, color: tint) }
    }

    @ViewBuilder private var telemetryLine: some View {
        if isLive {
            TimelineView(.periodic(from: .now, by: 0.25)) { ctx in
                let snap = store?.liveTelemetrySnapshot(at: ctx.date)
                let elapsed = max(0, ctx.date.timeIntervalSince(store?.turnStartedAt ?? lane.startedAt))
                HStack(spacing: 4) {
                    if let tps = snap?.instantTps ?? snap?.displayTps {
                        Text(verbatim: LiveTelemetryFormat.compactSpeed(tps)).foregroundStyle(tint).fontWeight(.semibold)
                    } else { Text(lane.isLaunching ? "Init" : "Think").foregroundStyle(Theme.textTertiary) }
                    Spacer(minLength: 2)
                    Text(verbatim: LiveTelemetryFormat.elapsed(elapsed)).foregroundStyle(Theme.textTertiary)
                }.font(.caption2.monospacedDigit()).lineLimit(1)
            }
        } else {
            let stats = store?.latestTurnStats
            let elapsed = stats?.durationMs.map { Double($0) / 1000.0 } ?? lane.finishedAt.map { max(0, $0.timeIntervalSince(lane.startedAt)) }
            HStack(spacing: 4) {
                if lane.errorMessage != nil { Text("Failed").foregroundStyle(Theme.danger) }
                else if lane.isStopped { Text("Stopped").foregroundStyle(Theme.textTertiary) }
                else if let tps = stats?.tokensPerSecond { Text(verbatim: LiveTelemetryFormat.compactSpeed(tps)).foregroundStyle(Theme.textSecondary) }
                else { Text("Done").foregroundStyle(Theme.success) }
                Spacer(minLength: 2)
                if let elapsed { Text(verbatim: LiveTelemetryFormat.elapsed(elapsed)).foregroundStyle(Theme.textTertiary) }
            }.font(.caption2.monospacedDigit()).lineLimit(1)
        }
    }

    private func settle(_ store: ChatStore) {
        if let err = store.composerError, !hasAgentText(store) { onFail(err) } else { onFinish(store.lastStopReason == "cancelled") }
    }
    private func hasAgentText(_ store: ChatStore) -> Bool {
        store.entries.contains { if case .message(let m) = $0 { return m.role == .agent && m.hasVisibleContent }; return false }
    }
}

// MARK: - Full Swipeable Lane Card

private struct IOSRaceLaneCard: View {
    let lane: IOSRaceLane; let store: ChatStore?; let isSelected: Bool; let onAdopt: (String) -> Void
    private var tint: Color { Theme.agentTint(for: lane.agentId) }
    private var isLive: Bool { lane.isLaunching || (store?.running ?? lane.isRunningState) }

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: Theme.Radius.card, style: .continuous)
        let border: Color = lane.errorMessage != nil ? Theme.danger.opacity(0.48)
            : (lane.finishRank == 1 ? Theme.success.opacity(0.60) : (isLive ? tint.opacity(0.38) : Theme.hairline))
        VStack(spacing: 0) {
            topHorizon; headerBar; Divider().overlay(Theme.hairline)
            transcriptBody; Divider().overlay(Theme.hairline); adoptFooter
        }
        .background { ZStack(alignment: .top) { Theme.bgRaised; LinearGradient(colors: [(lane.finishRank == 1 ? Theme.success : tint).opacity(0.06), .clear], startPoint: .top, endPoint: .center) } }
        .clipShape(shape).overlay { shape.strokeBorder(border, lineWidth: lane.finishRank == 1 ? 1.5 : 1).allowsHitTesting(false) }
    }

    @ViewBuilder private var topHorizon: some View {
        if let store, isLive { LivingHorizonBar(store: store, height: 2.5) }
        else if lane.errorMessage != nil { Rectangle().fill(Theme.danger.opacity(0.7)).frame(height: 2.5) }
        else if lane.finishRank == 1 { LinearGradient(colors: [Theme.success, Theme.success.opacity(0.55)], startPoint: .leading, endPoint: .trailing).frame(height: 2.5) }
        else { Rectangle().fill(tint.opacity(0.45)).frame(height: 2.5) }
    }

    private var headerBar: some View {
        HStack(spacing: 10) {
            ZStack { Circle().fill(tint.opacity(0.14)).frame(width: 34, height: 34); AgentIcon(agent: lane.agentId, size: 18) }
            VStack(alignment: .leading, spacing: 2) {
                Text(verbatim: lane.label).font(.subheadline.weight(.semibold)).foregroundStyle(Theme.textPrimary).lineLimit(1)
                headerTelemetry
            }
            Spacer(minLength: 6)
            if let rank = lane.finishRank {
                HStack(spacing: 3) {
                    if rank == 1 { Image(systemName: "crown.fill").font(.caption2) }
                    Text(verbatim: "#\(rank)").font(.caption.weight(.bold).monospacedDigit())
                }.foregroundStyle(lane.rankTint).padding(.horizontal, 8).padding(.vertical, 4).background(lane.rankTint.opacity(0.16), in: Capsule()).transition(Motion.pop)
            }
        }.padding(.horizontal, 14).padding(.vertical, 10)
    }

    @ViewBuilder private var headerTelemetry: some View {
        if isLive {
            TimelineView(.periodic(from: .now, by: 0.25)) { ctx in
                let snap = store?.liveTelemetrySnapshot(at: ctx.date)
                let elapsed = max(0, ctx.date.timeIntervalSince(store?.turnStartedAt ?? lane.startedAt))
                HStack(spacing: 6) {
                    if let snap, snap.phase == .streaming { LiveSpeedBars(bars: snap.bars, tint: tint) }
                    if let tps = snap?.instantTps ?? snap?.displayTps {
                        Text(verbatim: LiveTelemetryFormat.speed(tps)).foregroundStyle(tint).fontWeight(.semibold)
                        Text(verbatim: "·").foregroundStyle(Theme.textTertiary)
                    }
                    if let tokens = snap?.outputTokens, tokens > 0 {
                        Text(verbatim: LiveTelemetryFormat.outputCount(tokens, estimated: snap?.outputIsEstimated ?? true)).foregroundStyle(Theme.textSecondary)
                        Text(verbatim: "·").foregroundStyle(Theme.textTertiary)
                    }
                    Text(verbatim: LiveTelemetryFormat.elapsed(elapsed)).foregroundStyle(Theme.textSecondary)
                }.font(.caption.monospacedDigit()).lineLimit(1)
            }
        } else if lane.errorMessage != nil { Text("Failed to run").font(.caption.weight(.medium)).foregroundStyle(Theme.danger) }
        else if lane.isStopped { Text("Stopped").font(.caption.weight(.medium)).foregroundStyle(Theme.textTertiary) }
        else {
            let stats = store?.latestTurnStats
            let elapsed = stats?.durationMs.map { Double($0) / 1000.0 } ?? lane.finishedAt.map { max(0, $0.timeIntervalSince(lane.startedAt)) }
            HStack(spacing: 6) {
                if let tps = stats?.tokensPerSecond { Text(verbatim: LiveTelemetryFormat.speed(tps)).foregroundStyle(Theme.textSecondary) }
                if let tokens = stats?.outputTokens { Text(verbatim: "· ↓\(compactNumber(tokens)) tok").foregroundStyle(Theme.textTertiary) }
                if let elapsed { Text(verbatim: "· \(LiveTelemetryFormat.elapsed(elapsed))").foregroundStyle(Theme.textTertiary) }
            }.font(.caption.monospacedDigit()).lineLimit(1)
        }
    }

    @ViewBuilder private var transcriptBody: some View {
        if let err = lane.errorMessage {
            VStack(spacing: 10) {
                Image(systemName: "exclamationmark.triangle.fill").font(.title2).foregroundStyle(Theme.danger)
                Text(verbatim: err).font(.subheadline).foregroundStyle(Theme.textSecondary).multilineTextAlignment(.center)
            }.padding(24).frame(maxWidth: .infinity, maxHeight: .infinity)
        } else if let store { IOSRaceLaneTranscript(store: store, tint: tint, isLive: isLive, isSelected: isSelected) }
        else {
            VStack(spacing: 10) { ActivitySpinner(size: 20, color: tint); Text("Launching \(lane.label)…").font(.subheadline).foregroundStyle(Theme.textSecondary) }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    private var adoptFooter: some View {
        let canAdopt = lane.sessionId != nil; let isWinner = lane.finishRank == 1 && canAdopt; let isDone = lane.isFinished && canAdopt
        let fill: Color = isWinner ? Theme.success : (isDone ? tint : Theme.bgSunken)
        return Button { if let sid = lane.sessionId { onAdopt(sid) } } label: {
            HStack(spacing: 7) {
                Image(systemName: isWinner ? "trophy.fill" : "arrow.up.right.circle.fill").font(.subheadline.weight(.semibold))
                Text(isWinner ? "Adopt Winner" : (isDone ? "Adopt \(lane.label)" : "Adopt")).font(.subheadline.weight(.semibold))
            }
            .foregroundStyle((isWinner || isDone) ? .white : Theme.textPrimary).frame(maxWidth: .infinity, minHeight: 44)
            .background(fill.opacity(canAdopt ? 1 : 0.45), in: Capsule())
            .overlay { if !(isWinner || isDone) { Capsule().strokeBorder(Theme.hairline, lineWidth: 1) } }.contentShape(Capsule())
        }.buttonStyle(.pressable(scale: 0.98)).disabled(!canAdopt).padding(.horizontal, 14).padding(.vertical, 10)
    }
}

// MARK: - Live Scrolling Lane Transcript

private struct IOSRaceLaneTranscript: View {
    let store: ChatStore; let tint: Color; let isLive: Bool; let isSelected: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var pinnedToBottom = true
    @State private var userScrolling = false

    private var answers: [MessageItem] { store.entries.compactMap { if case .message(let m) = $0, m.role == .agent, m.hasVisibleContent { return m }; return nil } }
    private var thought: MessageItem? { store.entries.reversed().compactMap { if case .message(let m) = $0, m.role == .thought, m.hasVisibleContent { return m }; return nil }.first }
    private var tools: [ToolItem] { store.entries.compactMap { if case .tool(let t) = $0, !t.isStepsTool { return t }; return nil } }
    private var errors: [NoticeItem] { store.entries.compactMap { if case .notice(let n) = $0, n.severity == "error" { return n }; return nil } }
    private var activeTool: String? { tools.reversed().first { $0.status == "in_progress" || $0.status == "pending" || $0.status.isEmpty }?.title }

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView {
                VStack(alignment: .leading, spacing: 10) {
                    if !tools.isEmpty || (isLive && activeTool != nil) {
                        HStack(spacing: 6) {
                            Image(systemName: "wrench.and.screwdriver.fill").font(.caption2).foregroundStyle(tint)
                            Text(tools.count == 1 ? "1 tool" : "\(tools.count) tools").font(.caption.weight(.semibold)).foregroundStyle(Theme.textSecondary)
                            if let activeTool { Text(verbatim: "· \(activeTool)").font(.caption).foregroundStyle(Theme.textTertiary).lineLimit(1) }
                            Spacer(minLength: 0)
                        }
                        .padding(.horizontal, 10).padding(.vertical, 6)
                        .background(tint.opacity(0.09), in: RoundedRectangle(cornerRadius: Theme.Radius.inset, style: .continuous))
                    }
                    if answers.isEmpty {
                        if isLive {
                            VStack(alignment: .leading, spacing: 8) {
                                HStack(spacing: 8) { ActivitySpinner(size: 14, color: tint); Text(activeTool ?? String(localized: "Thinking…")).font(.subheadline.weight(.medium)).foregroundStyle(Theme.textSecondary).lineLimit(1) }
                                if let thought { Text(verbatim: thought.text.trimmingCharacters(in: .whitespacesAndNewlines)).font(.footnote).foregroundStyle(Theme.thoughtInk).lineSpacing(3) }
                            }.padding(.top, 4)
                        } else if errors.isEmpty { Text("No text response.").font(.subheadline).foregroundStyle(Theme.textTertiary) }
                    } else {
                        ForEach(answers) { msg in
                            let clean = msg.text.trimmingCharacters(in: .whitespacesAndNewlines)
                            if isSelected || !isLive {
                                MarkdownView(text: clean, live: isLive && isSelected && msg.id == answers.last?.id)
                                    .environment(\.embedAgent, store.agent).environment(\.transcriptSession, store.sessionId)
                            } else {
                                Text(verbatim: clean).font(.subheadline).foregroundStyle(Theme.textPrimary).lineSpacing(4)
                            }
                        }
                    }
                    ForEach(errors) { err in
                        Label(err.detail ?? err.title, systemImage: "exclamationmark.triangle.fill").font(.footnote).foregroundStyle(Theme.danger)
                            .padding(10).frame(maxWidth: .infinity, alignment: .leading)
                            .background(Theme.danger.opacity(0.12), in: RoundedRectangle(cornerRadius: Theme.Radius.inset, style: .continuous))
                    }
                    Color.clear.frame(height: 1).id("race-bottom")
                }.padding(14).frame(maxWidth: .infinity, alignment: .leading)
            }
            .onScrollPhaseChange { _, phase in
                userScrolling = (phase == .interacting || phase == .decelerating)
            }
            .onScrollGeometryChange(for: Bool.self) { g in
                let remaining = g.contentSize.height - (g.contentOffset.y + g.containerSize.height)
                return remaining <= 44
            } action: { _, nearBottom in
                if nearBottom {
                    pinnedToBottom = true
                } else if userScrolling {
                    pinnedToBottom = false
                }
            }
            .onChange(of: store.structureVersion) { _, _ in
                guard isLive, isSelected, pinnedToBottom else { return }
                if reduceMotion { proxy.scrollTo("race-bottom", anchor: .bottom) }
                else { withAnimation(Motion.quick) { proxy.scrollTo("race-bottom", anchor: .bottom) } }
            }
            .onChange(of: answers.last?.text.count ?? 0) { _, _ in
                if isLive, isSelected, pinnedToBottom { proxy.scrollTo("race-bottom", anchor: .bottom) }
            }
        }.frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

#endif
