import AppKit
import SwiftUI

/// Multi-Brain Split Race sheet for LeashMac:
/// Setup (ready agent chips, unified workspace with Claude Code container mapping, prompt + `⌘Return`)
/// and Live Racing (side-by-side Liquid Glass telemetry lanes with tok/s, elapsed clock, rank badges, and Adopt Winner).
struct MacParallelRaceSheet: View {
    let initialPrompt: String
    let initialWorkspace: String
    let onAdopt: (String) -> Void
    let onDismiss: () -> Void

    @Environment(AppModel.self) private var model
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    @State private var isRacing = false
    @State private var selectedAgents: [String] = []
    @State private var canonicalWorkspace = "~"
    @State private var prompt = ""
    @State private var lanes: [RaceLane] = []
    @State private var nextRank = 1
    @State private var showWorkspacePopover = false
    @State private var showRemoteBrowser = false
    @FocusState private var promptFocused: Bool

    init(initialPrompt: String = "", initialWorkspace: String = "~", onAdopt: @escaping (String) -> Void, onDismiss: @escaping () -> Void) {
        self.initialPrompt = initialPrompt; self.initialWorkspace = initialWorkspace
        self.onAdopt = onAdopt; self.onDismiss = onDismiss
    }

    private var availableAgents: [AgentInfo] {
        model.agents.isEmpty
            ? [AgentInfo(id: "agy", label: model.agentLabel("agy"), state: model.agentReady ? "ready" : "offline", imageInput: model.imageInput)]
            : model.agents
    }
    private var readyAgents: [AgentInfo] { availableAgents.filter { model.isReady($0.id) } }
    private var workspaceCanonical: MacWorkspaceMapper.CanonicalWorkspace { MacWorkspaceMapper.canonicalize(canonicalWorkspace, agent: nil, model: model) }
    private var workspaceAgent: String {
        selectedAgents.first { MacWorkspaceMapper.isContainerizedCC($0, in: model) } ?? selectedAgents.first ?? readyAgents.first?.id ?? "agy"
    }
    private var ccWorkspaceNote: (mapped: String?, unmounted: String?) {
        for id in selectedAgents where MacWorkspaceMapper.isContainerizedCC(id, in: model) {
            switch MacWorkspaceMapper.resolve(canonicalWorkspace, for: id, in: model) {
            case .mapped(_, let display): return (display, nil)
            case .unmountedInCC(let mac): return (nil, String(localized: "\(model.agentLabel(id)) cannot access \(mac) (outside ~/workspace and ~/Downloads)."))
            }
        }
        return (nil, nil)
    }
    private var canStartRace: Bool { !prompt.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && selectedAgents.contains { model.isReady($0) } }
    private var finishedCount: Int { lanes.filter(\.isFinished).count }
    private var anyRunning: Bool { lanes.contains { $0.isLaunching || ($0.sessionId.flatMap { model.existingStore($0)?.running } ?? $0.isRunningState) } }
    private var raceStatusText: String {
        if finishedCount == 0 { return anyRunning ? String(localized: "Racing…") : String(localized: "Race ended") }
        return finishedCount == lanes.count ? String(localized: "All \(lanes.count) finished") : String(localized: "\(finishedCount) of \(lanes.count) finished")
    }
    private var launchGradient: LinearGradient {
        let colors = selectedAgents.map { AgentAura.color(for: $0) }
        return colors.count >= 2 ? LinearGradient(colors: colors, startPoint: .leading, endPoint: .trailing) : AgentAura.gradient(for: selectedAgents.first ?? "agy")
    }

    var body: some View {
        VStack(spacing: 0) {
            if !isRacing {
                setupView.transition(reduceMotion ? .opacity : .asymmetric(insertion: .opacity, removal: .opacity.combined(with: .scale(scale: 0.98))))
            } else {
                racingView.transition(reduceMotion ? .opacity : .asymmetric(insertion: .opacity.combined(with: .scale(scale: 0.985)), removal: .opacity))
            }
        }
        .frame(width: !isRacing ? 620 : (lanes.count >= 3 ? 1060 : 840), height: !isRacing ? nil : 640)
        .background {
            ZStack {
                Theme.bgBase
                if let lead = selectedAgents.first { RadialGradient(colors: [AgentAura.color(for: lead).opacity(0.08), .clear], center: .top, startRadius: 20, endRadius: 420) }
            }
        }
        .animation(Motion.layout, value: isRacing)
        .task {
            prompt = initialPrompt; promptFocused = true
            canonicalWorkspace = MacWorkspaceMapper.canonicalize(initialWorkspace, agent: nil, model: model).canonicalPath
            selectedAgents = Array(readyAgents.prefix(3).map(\.id))
        }
        .onChange(of: model.agents.map(\.state)) { _, _ in if !isRacing && selectedAgents.isEmpty { selectedAgents = Array(readyAgents.prefix(3).map(\.id)) } }
        .sheet(isPresented: $showRemoteBrowser) {
            let start: String? = { if case .mapped(let p, _) = MacWorkspaceMapper.resolve(canonicalWorkspace, for: workspaceAgent, in: model) { return p }; return nil }()
            MacFolderBrowserSheet(initialPath: start, agent: workspaceAgent) { canonicalWorkspace = MacWorkspaceMapper.canonicalize($0, agent: workspaceAgent, model: model).canonicalPath }.environment(model)
        }
    }

    // MARK: - Setup Phase

    private var setupView: some View {
        let ccNote = ccWorkspaceNote
        return VStack(spacing: 0) {
            MacSheetHeader("Parallel Race", subtitle: "Send one prompt to multiple agents head-to-head and adopt the winner", cancelShortcut: true, close: onDismiss)
            VStack(alignment: .leading, spacing: 14) {
                VStack(alignment: .leading, spacing: 8) {
                    HStack {
                        MacSheetSectionLabel("Racers (Up to 3)")
                        Spacer()
                        if readyAgents.count >= 2 && selectedAgents.count < min(3, readyAgents.count) {
                            Button("Select All Ready") { withAnimation(Motion.quick) { selectedAgents = Array(readyAgents.prefix(3).map(\.id)) } }
                                .buttonStyle(.plain).font(.system(size: 11.5, weight: .medium)).foregroundStyle(Theme.accent)
                        }
                    }
                    HStack(spacing: 10) {
                        ForEach(availableAgents) { agent in RaceAgentChip(agent: agent, ready: model.isReady(agent.id), selected: selectedAgents.contains(agent.id)) { toggleAgent(agent.id) } }
                    }
                    if readyAgents.isEmpty { MacSheetBanner(text: Text("No agents are ready right now. Connect your Bridge or start an agent first."), systemImage: "bolt.horizontal.circle", tint: Theme.attention) }
                }

                VStack(alignment: .leading, spacing: 8) {
                    MacSheetSectionLabel("Workspace")
                    HStack(spacing: 10) {
                        Button { showWorkspacePopover.toggle() } label: {
                            HStack(spacing: 9) {
                                Image(systemName: workspaceCanonical.isGeneral ? "tray.fill" : "folder.fill").font(.system(size: 13)).foregroundStyle(ccNote.unmounted != nil ? Theme.attention : Theme.accent)
                                VStack(alignment: .leading, spacing: 1) {
                                    Text(verbatim: workspaceCanonical.title).font(.system(size: 13, weight: .medium)).foregroundStyle(Theme.textPrimary).lineLimit(1)
                                    HStack(spacing: 5) {
                                        Text(verbatim: workspaceCanonical.canonicalPath).font(.system(size: 11, design: .monospaced)).foregroundStyle(Theme.textTertiary).lineLimit(1).truncationMode(.middle)
                                        if let ccPath = ccNote.mapped { Text(verbatim: "→ \(ccPath)").font(.system(size: 10.5, design: .monospaced)).foregroundStyle(AgentAura.color(for: "claude")).lineLimit(1).truncationMode(.middle) }
                                    }
                                }
                                Spacer(minLength: 8)
                                Image(systemName: "chevron.up.chevron.down").font(.system(size: 10, weight: .semibold)).foregroundStyle(Theme.textTertiary)
                            }
                            .padding(.horizontal, 12).padding(.vertical, 9)
                            .macSheetSunken(cornerRadius: 10, stroke: ccNote.unmounted != nil ? Theme.attention.opacity(0.45) : Theme.hairline)
                            .contentShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                        }
                        .buttonStyle(.pressable(scale: 0.99))
                        .popover(isPresented: $showWorkspacePopover, arrowEdge: .bottom) {
                            MacWorkspacePopover(selectedAgent: workspaceAgent, selectedCanonical: $canonicalWorkspace, onChooseMacFolder: pickMacFolder,
                                                onBrowseRemote: { showWorkspacePopover = false; showRemoteBrowser = true }, onPicked: { showWorkspacePopover = false }).environment(model)
                        }
                        Button(action: pickMacFolder) {
                            Image(systemName: "folder.badge.plus").font(.system(size: 13, weight: .medium)).foregroundStyle(Theme.textSecondary)
                                .frame(width: 36, height: 36).macSheetSunken(cornerRadius: 10).contentShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                        }.buttonStyle(.pressable).help(Text("Choose local Mac folder…"))
                    }
                    if let warning = ccNote.unmounted { MacSheetBanner(text: Text(verbatim: warning), systemImage: "shippingbox", tint: Theme.attention) }
                }

                VStack(alignment: .leading, spacing: 8) {
                    MacSheetSectionLabel("Prompt")
                    ZStack(alignment: .topLeading) {
                        TextEditor(text: $prompt).font(.system(size: 13.5)).foregroundStyle(Theme.textPrimary).scrollContentBackground(.hidden)
                            .focused($promptFocused).padding(8).frame(minHeight: 112, maxHeight: 168)
                        if prompt.isEmpty {
                            Text("Ask a hard question, propose an architecture, or compare fixes across agents…")
                                .font(.system(size: 13.5)).foregroundStyle(Theme.textTertiary).padding(.horizontal, 13).padding(.vertical, 10).allowsHitTesting(false)
                        }
                    }
                    .macSheetSunken(cornerRadius: 12, stroke: promptFocused ? Theme.accent.opacity(0.55) : Theme.hairline)
                    .animation(Motion.quick, value: promptFocused)
                }
            }.padding(.horizontal, 20).padding(.bottom, 18)

            MacSheetFooter {
                HStack(spacing: 6) {
                    MacKeycap("⌘↩")
                    Text(selectedAgents.count == 1 ? "1 agent selected" : "\(selectedAgents.count) agents racing side-by-side")
                }
            } actions: {
                Button("Cancel", role: .cancel) { onDismiss() }.buttonStyle(.glass).controlSize(.large)
                Button(action: startRace) {
                    HStack(spacing: 6) {
                        Image(systemName: "flag.checkered").font(.system(size: 12, weight: .semibold))
                        Text("Start Race").font(.system(size: 13, weight: .semibold))
                    }
                    .foregroundStyle(.white).padding(.horizontal, 16).frame(height: 34)
                    .background(launchGradient.opacity(canStartRace ? 1 : 0.35), in: Capsule()).contentShape(Capsule())
                }.buttonStyle(.pressable).keyboardShortcut(.return, modifiers: .command).disabled(!canStartRace)
            }
        }
    }

    // MARK: - Live Racing Phase

    private var racingView: some View {
        VStack(spacing: 0) {
            HStack(spacing: 12) {
                if anyRunning { MacLiveEqualizer(tint: Theme.running, height: 13) }
                else { Image(systemName: "flag.checkered.circle.fill").font(.system(size: 16)).foregroundStyle(Theme.success) }
                VStack(alignment: .leading, spacing: 1) {
                    HStack(spacing: 8) {
                        Text("Parallel Race").font(.system(size: 14.5, weight: .semibold)).foregroundStyle(Theme.textPrimary)
                        Text(verbatim: raceStatusText).font(.system(size: 11.5, weight: .semibold))
                            .foregroundStyle(anyRunning ? Theme.running : Theme.success).padding(.horizontal, 8).padding(.vertical, 2)
                            .background((anyRunning ? Theme.running : Theme.success).opacity(0.12), in: Capsule()).contentTransition(.numericText())
                    }
                    Text(verbatim: "\(workspaceCanonical.title) · \(prompt.trimmingCharacters(in: .whitespacesAndNewlines))")
                        .font(.system(size: 11.5)).foregroundStyle(Theme.textSecondary).lineLimit(1)
                }
                Spacer(minLength: 12)
                if anyRunning {
                    Button(action: stopAll) { Label("Stop All", systemImage: "stop.fill").font(.system(size: 12, weight: .semibold)) }
                        .buttonStyle(.glass).controlSize(.small).tint(Theme.danger)
                }
                MacSheetCloseButton(cancelShortcut: true, action: onDismiss)
            }.padding(.horizontal, 18).padding(.vertical, 13)
            Divider().overlay(Theme.hairline)
            HStack(spacing: 12) {
                ForEach(lanes) { lane in
                    RaceLaneColumn(
                        lane: lane, store: lane.sessionId.flatMap { model.existingStore($0) },
                        onFinish: { markLaneFinished(lane.id, cancelled: $0) }, onFail: { markLaneFailed(lane.id, message: $0) },
                        onAdopt: { LeashSoundEngine.shared.play(.complete); onAdopt($0) }
                    ).frame(maxWidth: .infinity, maxHeight: .infinity)
                }
            }.padding(16).frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    // MARK: - Actions

    private func toggleAgent(_ id: String) {
        guard model.isReady(id) else { return }
        withAnimation(Motion.quick) {
            if let idx = selectedAgents.firstIndex(of: id) { selectedAgents.remove(at: idx) }
            else if selectedAgents.count < 3 { selectedAgents.append(id) }
        }
    }

    private func pickMacFolder() {
        showWorkspacePopover = false
        let panel = NSOpenPanel()
        panel.canChooseFiles = false; panel.canChooseDirectories = true; panel.allowsMultipleSelection = false
        panel.prompt = String(localized: "Choose Workspace")
        panel.directoryURL = URL(fileURLWithPath: MacWorkspaceMapper.macHome + "/workspace")
        if panel.runModal() == .OK, let url = panel.url {
            canonicalWorkspace = MacWorkspaceMapper.canonicalize(url.path, agent: nil, model: model).canonicalPath
        }
    }

    private func startRace() {
        let trimmed = prompt.trimmingCharacters(in: .whitespacesAndNewlines)
        let activeAgents = selectedAgents.filter { model.isReady($0) }
        guard !trimmed.isEmpty, !activeAgents.isEmpty else { return }
        LeashSoundEngine.shared.play(.send)
        let now = Date(); nextRank = 1
        lanes = activeAgents.map { RaceLane(id: $0, agentId: $0, label: model.agentLabel($0), startedAt: now) }
        withAnimation(Motion.layout) { isRacing = true }
        let workspace = canonicalWorkspace
        Task { @MainActor in
            await withTaskGroup(of: Void.self) { group in
                for id in activeAgents { group.addTask { @MainActor in await launchLane(agentId: id, workspace: workspace, promptText: trimmed) } }
            }
        }
    }

    @MainActor private func launchLane(agentId: String, workspace: String, promptText: String) async {
        switch MacWorkspaceMapper.resolve(workspace, for: agentId, in: model) {
        case .unmountedInCC(let mac): markLaneFailed(agentId, message: String(localized: "Folder \(mac) is not mounted inside Claude Code."))
        case .mapped(let cwd, _):
            do {
                let sid = try await model.newSession(cwd: cwd, agent: agentId)
                let store = model.store(for: sid)
                if let idx = lanes.firstIndex(where: { $0.id == agentId }) { lanes[idx].sessionId = sid; lanes[idx].status = .running; lanes[idx].startedAt = Date() }
                model.send(store, text: promptText, images: [], sound: nil)
            } catch { markLaneFailed(agentId, message: error.localizedDescription) }
        }
    }

    private func markLaneFinished(_ id: String, cancelled: Bool) {
        guard let idx = lanes.firstIndex(where: { $0.id == id }), lanes[idx].isRunningState else { return }
        withAnimation(reduceMotion ? .easeOut(duration: 0.16) : .spring(duration: 0.36, bounce: 0.24)) {
            lanes[idx].status = cancelled ? .stopped : .finished; lanes[idx].finishedAt = Date()
            if !cancelled && lanes[idx].finishRank == nil { lanes[idx].finishRank = nextRank; nextRank += 1 }
        }
    }

    private func markLaneFailed(_ id: String, message: String) {
        guard let idx = lanes.firstIndex(where: { $0.id == id }) else { return }
        withAnimation(Motion.quick) { lanes[idx].status = .failed(message); lanes[idx].finishedAt = Date() }
    }

    private func stopAll() {
        for lane in lanes { if let sid = lane.sessionId, let store = model.existingStore(sid), store.running { model.cancel(store) } }
    }
}

// MARK: - Models & Lane Views

private struct RaceLane: Identifiable {
    enum Status: Equatable { case launching, running, finished, stopped, failed(String) }
    let id: String; let agentId: String; let label: String
    var sessionId: String?; var status: Status = .launching
    var startedAt: Date; var finishedAt: Date?; var finishRank: Int?
    var isLaunching: Bool { status == .launching }; var isRunningState: Bool { status == .running }
    var isFinished: Bool { status == .finished }; var isStopped: Bool { status == .stopped }
    var errorMessage: String? { if case .failed(let msg) = status { return msg }; return nil }
}

private struct RaceAgentChip: View {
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

private struct RaceLaneColumn: View {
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
        .clipShape(shape).glassEffect(.regular.tint(tint), in: .rect(cornerRadius: 16))
        .overlay { shape.strokeBorder(border, lineWidth: lane.finishRank == 1 ? 1.25 : 1).allowsHitTesting(false) }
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
