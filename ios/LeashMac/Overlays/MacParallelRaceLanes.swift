import SwiftUI

// MARK: - Parallel Race Models & Lane Views

struct RaceLane: Identifiable {
    enum Status: Equatable { case launching, running, finished, stopped, failed(String) }
    let id: String; let agentId: String; let label: String
    var sessionId: String?; var status: Status = .launching
    var startedAt: Date; var finishedAt: Date?; var finishRank: Int?
    var isLaunching: Bool { status == .launching }; var isRunningState: Bool { status == .running }
    var isFinished: Bool { status == .finished }; var isStopped: Bool { status == .stopped }
    var errorMessage: String? { if case .failed(let msg) = status { return msg }; return nil }
}

struct RaceAgentChip: View {
    let agent: AgentInfo; let ready: Bool; let selected: Bool; let action: () -> Void
    private var aura: Color { AgentAura.color(for: agent.id) }
    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 12, style: .continuous)
        Button(action: action) {
            HStack(spacing: 8) {
                AgentIcon(agent: agent.id, size: 15).opacity(ready ? 1 : 0.45)
                VStack(alignment: .leading, spacing: 1) {
                    Text(verbatim: agent.label).font(.system(size: 12.5, weight: selected ? .semibold : .medium))
                        .foregroundStyle(ready ? Theme.textPrimary : Theme.textTertiary).lineLimit(1)
                    Text(ready ? (selected ? "Selected" : "Ready") : "Offline").font(.system(size: 10.5)).foregroundStyle(selected ? aura : Theme.textTertiary)
                }
                Spacer(minLength: 4)
                if ready { Image(systemName: selected ? "checkmark.circle.fill" : "circle").font(.system(size: 14, weight: .semibold)).foregroundStyle(selected ? aura : Theme.textTertiary.opacity(0.45)) }
            }
            .padding(.horizontal, 11).padding(.vertical, 9).frame(maxWidth: .infinity, alignment: .leading)
            .background(selected ? aura.opacity(0.13) : Theme.bgSunken, in: shape)
            .overlay { shape.strokeBorder(selected ? aura.opacity(0.55) : Theme.hairline, lineWidth: selected ? 1.25 : 1) }.contentShape(shape)
        }.buttonStyle(.pressable).disabled(!ready).animation(Motion.press, value: selected)
    }
}

struct RaceLaneColumn: View {
    let lane: RaceLane; let store: ChatStore?
    let onFinish: (Bool) -> Void; let onFail: (String) -> Void; let onAdopt: (String) -> Void
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var aura: Color { AgentAura.color(for: lane.agentId) }
    private var isLive: Bool { lane.isLaunching || (store?.running ?? lane.isRunningState) }
    private var rankColor: Color {
        lane.finishRank == 1 ? Theme.success : (lane.finishRank == 2 ? Color(red: 0.92, green: 0.70, blue: 0.20) : Color(red: 0.64, green: 0.68, blue: 0.75))
    }

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 16, style: .continuous)
        let border = lane.errorMessage != nil ? Theme.danger.opacity(0.45) : (lane.finishRank == 1 ? Theme.success.opacity(0.55) : (isLive ? aura.opacity(0.35) : Theme.hairline))
        let tint: Color = lane.finishRank == 1 ? Theme.success.opacity(0.06) : (isLive ? aura.opacity(0.05) : .clear)
        VStack(spacing: 0) {
            if isLive { MacAuroraBeam(primary: aura, secondary: AgentAura.secondary(for: lane.agentId), height: 2.5) }
            else if lane.errorMessage != nil { Rectangle().fill(Theme.danger.opacity(0.65)).frame(height: 2.5) }
            else if lane.finishRank == 1 { LinearGradient(colors: [Theme.success, Theme.success.opacity(0.55)], startPoint: .leading, endPoint: .trailing).frame(height: 2.5) }
            else { Rectangle().fill(aura.opacity(0.38)).frame(height: 2.5) }

            HStack(spacing: 9) {
                MacAgentOrb(agent: lane.agentId, size: 30, pulsing: isLive)
                VStack(alignment: .leading, spacing: 1) {
                    Text(verbatim: lane.label).font(.system(size: 13, weight: .semibold)).foregroundStyle(Theme.textPrimary).lineLimit(1)
                    telemetrySubline
                }
                Spacer(minLength: 6)
                if let rank = lane.finishRank {
                    HStack(spacing: 3) {
                        if rank == 1 { Image(systemName: "crown.fill").font(.system(size: 9)) }
                        Text(verbatim: "#\(rank)").font(.system(size: 11, weight: .bold).monospacedDigit())
                    }.foregroundStyle(rankColor).padding(.horizontal, 7).padding(.vertical, 3).background(rankColor.opacity(0.15), in: Capsule()).transition(Motion.pop)
                }
            }.padding(.horizontal, 12).padding(.vertical, 10)
            Divider().overlay(Theme.hairline)

            if let err = lane.errorMessage {
                VStack(spacing: 10) {
                    Image(systemName: "exclamationmark.triangle.fill").font(.system(size: 22)).foregroundStyle(Theme.danger)
                    Text(verbatim: err).font(.system(size: 12.5)).foregroundStyle(Theme.textSecondary).multilineTextAlignment(.center).textSelection(.enabled)
                }.padding(20).frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if let store { RaceLaneTranscript(store: store, aura: aura, isLive: isLive, reduceMotion: reduceMotion) }
            else {
                VStack(spacing: 10) { MacLiveEqualizer(tint: aura, height: 14); Text("Launching session…").font(.system(size: 12.5)).foregroundStyle(Theme.textSecondary) }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
            Divider().overlay(Theme.hairline); laneFooter
        }
        .background {
            ZStack(alignment: .top) {
                Theme.bgRaised
                LinearGradient(colors: [tint, .clear], startPoint: .top, endPoint: .center)
            }
        }
        .clipShape(shape)
        .overlay { shape.strokeBorder(border, lineWidth: lane.finishRank == 1 ? 1.25 : 1).allowsHitTesting(false) }
        .shadow(color: .black.opacity(lane.finishRank == 1 ? 0.14 : 0.08), radius: lane.finishRank == 1 ? 14 : 8, y: 4)
        .onChange(of: store?.running ?? false) { was, now in if let store, was && !now { settle(store) } }
        .onChange(of: store?.latestTurnStats?.id) { _, _ in if let store, lane.isRunningState, !store.running { settle(store) } }
        .onChange(of: store?.composerError) { _, err in if let err, let store, !store.running, !hasText(store) { onFail(err) } }
    }

    @ViewBuilder private var telemetrySubline: some View {
        if isLive {
            TimelineView(.periodic(from: .now, by: 0.25)) { ctx in
                let snap = store?.liveTelemetrySnapshot(at: ctx.date)
                let elapsed = max(0, ctx.date.timeIntervalSince(store?.turnStartedAt ?? lane.startedAt))
                HStack(spacing: 5) {
                    if let tps = snap?.instantTps ?? snap?.displayTps {
                        Text(verbatim: LiveTelemetryFormat.speed(tps)).foregroundStyle(aura).fontWeight(.semibold).contentTransition(.numericText())
                        Text(verbatim: "·").foregroundStyle(Theme.textTertiary)
                    }
                    Text(verbatim: LiveTelemetryFormat.elapsed(elapsed)).foregroundStyle(Theme.textSecondary)
                }.font(.system(size: 11).monospacedDigit()).lineLimit(1)
            }
        } else if lane.errorMessage != nil {
            Text("Failed to start").font(.system(size: 11, weight: .medium)).foregroundStyle(Theme.danger)
        } else if lane.isStopped {
            Text("Stopped").font(.system(size: 11, weight: .medium)).foregroundStyle(Theme.textTertiary)
        } else {
            let stats = store?.latestTurnStats
            let elapsed = stats?.durationMs.map { Double($0) / 1000.0 } ?? lane.finishedAt.map { max(0, $0.timeIntervalSince(lane.startedAt)) }
            HStack(spacing: 5) {
                if let tps = stats?.tokensPerSecond { Text(verbatim: LiveTelemetryFormat.speed(tps)).foregroundStyle(Theme.textSecondary); Text(verbatim: "·").foregroundStyle(Theme.textTertiary) }
                if let elapsed { Text(verbatim: LiveTelemetryFormat.elapsed(elapsed)).foregroundStyle(Theme.textTertiary) }
            }.font(.system(size: 11).monospacedDigit()).lineLimit(1)
        }
    }

    private var laneFooter: some View {
        let canAdopt = lane.sessionId != nil; let prominent = lane.isFinished && canAdopt
        let fill: LinearGradient = prominent
            ? (lane.finishRank == 1 ? LinearGradient(colors: [Theme.success, Theme.success.opacity(0.82)], startPoint: .leading, endPoint: .trailing) : AgentAura.gradient(for: lane.agentId))
            : LinearGradient(colors: [Theme.bgRaised, Theme.bgRaised], startPoint: .leading, endPoint: .trailing)
        return HStack(spacing: 8) {
            if let tokens = store?.latestTurnStats?.outputTokens { Text(verbatim: "↓\(compactNumber(tokens)) tok").font(.system(size: 11).monospacedDigit()).foregroundStyle(Theme.textTertiary) }
            else if isLive { Text(lane.isLaunching ? "Connecting…" : "Streaming…").font(.system(size: 11)).foregroundStyle(Theme.textTertiary) }
            Spacer(minLength: 4)
            Button { if let sid = lane.sessionId { onAdopt(sid) } } label: {
                HStack(spacing: 5) {
                    Image(systemName: lane.finishRank == 1 ? "trophy.fill" : "arrow.up.right.circle.fill").font(.system(size: 11, weight: .semibold))
                    Text(prominent ? "Adopt Winner" : "Adopt").font(.system(size: 12, weight: .semibold))
                }
                .foregroundStyle(prominent ? .white : Theme.textPrimary).padding(.horizontal, 12).frame(height: 28)
                .background(fill, in: Capsule()).overlay { if !prominent { Capsule().strokeBorder(Theme.hairline) } }
                .opacity(canAdopt ? 1 : 0.45).contentShape(Capsule())
            }.buttonStyle(.pressable).disabled(!canAdopt)
        }.padding(.horizontal, 12).padding(.vertical, 9)
    }

    private func settle(_ store: ChatStore) {
        if let err = store.composerError, !hasText(store) { onFail(err) } else { onFinish(store.lastStopReason == "cancelled") }
    }
    private func hasText(_ store: ChatStore) -> Bool {
        store.entries.contains { if case .message(let m) = $0 { return m.role == .agent && m.hasVisibleContent }; return false }
    }
}

private struct RaceLaneTranscript: View {
    let store: ChatStore; let aura: Color; let isLive: Bool; let reduceMotion: Bool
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
                            Image(systemName: "wrench.and.screwdriver.fill").font(.system(size: 10)).foregroundStyle(aura)
                            Text(tools.count == 1 ? "1 tool call" : "\(tools.count) tool calls").font(.system(size: 11, weight: .semibold)).foregroundStyle(Theme.textSecondary)
                            if let activeTool { Text(verbatim: "· \(activeTool)").font(.system(size: 11)).foregroundStyle(Theme.textTertiary).lineLimit(1) }
                            Spacer(minLength: 0)
                        }.padding(.horizontal, 9).padding(.vertical, 6).background(aura.opacity(0.08), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                    }
                    if answers.isEmpty {
                        if isLive {
                            VStack(alignment: .leading, spacing: 8) {
                                HStack(spacing: 7) { MacLiveEqualizer(tint: aura, height: 11); Text(activeTool ?? String(localized: "Thinking…")).font(.system(size: 12, weight: .medium)).foregroundStyle(Theme.textSecondary).lineLimit(1) }
                                if let thought { RaceMessageChunk(message: thought, dimmed: true) }
                            }.padding(.top, 4)
                        } else if errors.isEmpty { Text("No text response.").font(.system(size: 12.5)).foregroundStyle(Theme.textTertiary) }
                    } else { ForEach(answers) { RaceMessageChunk(message: $0, dimmed: false) } }
                    ForEach(errors) { MacSheetBanner.error($0.detail ?? $0.title) }
                    Color.clear.frame(height: 1).id("race-bottom")
                }.padding(13).frame(maxWidth: .infinity, alignment: .leading)
            }
            .onChange(of: store.structureVersion) { _, _ in
                guard isLive else { return }
                if reduceMotion { proxy.scrollTo("race-bottom", anchor: .bottom) } else { withAnimation(Motion.quick) { proxy.scrollTo("race-bottom", anchor: .bottom) } }
            }
            .onChange(of: answers.last?.text.count ?? 0) { _, _ in if isLive { proxy.scrollTo("race-bottom", anchor: .bottom) } }
        }.frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

private struct RaceMessageChunk: View {
    let message: MessageItem; let dimmed: Bool
    var body: some View {
        Text(verbatim: message.text.trimmingCharacters(in: .whitespacesAndNewlines)).font(.system(size: dimmed ? 12 : 13)).lineSpacing(dimmed ? 3 : 4.5)
            .foregroundStyle(dimmed ? Theme.thoughtInk : Theme.textPrimary).textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading)
    }
}
