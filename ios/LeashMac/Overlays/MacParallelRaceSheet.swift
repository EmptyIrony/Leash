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
    @State private var promptBuffer = ComposerTextBuffer()
    @State private var lanes: [RaceLane] = []
    @State private var nextRank = 1
    @State private var transcriptHold = TranscriptHold()
    @State private var showWorkspacePopover = false
    @State private var showRemoteBrowser = false

    init(initialPrompt: String = "", initialWorkspace: String = "~", onAdopt: @escaping (String) -> Void, onDismiss: @escaping () -> Void) {
        self.initialPrompt = initialPrompt; self.initialWorkspace = initialWorkspace
        self.onAdopt = onAdopt; self.onDismiss = onDismiss
        _promptBuffer = State(initialValue: ComposerTextBuffer(initialPrompt))
        _canonicalWorkspace = State(initialValue: initialWorkspace)
    }

    init(snapshotPrompt: String, snapshotWorkspace: String = "~/workspace/Leash", snapshotLanes: [RaceLane]) {
        self.initialPrompt = snapshotPrompt; self.initialWorkspace = snapshotWorkspace
        self.onAdopt = { _ in }; self.onDismiss = {}
        _isRacing = State(initialValue: true); _promptBuffer = State(initialValue: ComposerTextBuffer(snapshotPrompt))
        _canonicalWorkspace = State(initialValue: snapshotWorkspace); _lanes = State(initialValue: snapshotLanes)
        _selectedAgents = State(initialValue: snapshotLanes.map(\.agentId))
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
    private var canStartRace: Bool { promptBuffer.summary.hasText && selectedAgents.contains { model.isReady($0) } }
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
        .onAppear {
            guard !isRacing, selectedAgents.isEmpty else { return }
            var tx = Transaction(); tx.disablesAnimations = true
            withTransaction(tx) {
                promptBuffer.requestFocus()
                canonicalWorkspace = MacWorkspaceMapper.canonicalize(initialWorkspace, agent: nil, model: model).canonicalPath
                selectedAgents = Array(readyAgents.prefix(3).map(\.id))
            }
        }
        // they run on, but nobody looks: one that is adopted is on screen by then
        .onDisappear {
            model.release(transcriptHold)
            for lane in lanes { if let sid = lane.sessionId, let store = model.existingStore(sid) { model.leave(store) } }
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
                    MacComposerTextView(
                        buffer: promptBuffer,
                        placeholder: String(localized: "Ask a hard question, propose an architecture, or compare fixes across agents…"),
                        accessibilityLabel: String(localized: "Prompt"),
                        font: .systemFont(ofSize: 13.5),
                        lineSpacing: 2,
                        maxLines: 8,
                        isEnabled: true,
                        acceptsAttachmentPaste: false,
                        submitOnReturn: false,
                        onSubmit: { startRace() }
                    )
                    .padding(.horizontal, 12)
                    .padding(.vertical, 10)
                    .frame(maxWidth: .infinity, minHeight: 112, maxHeight: 168, alignment: .topLeading)
                    .contentShape(Rectangle())
                    .onTapGesture { promptBuffer.requestFocus() }
                    .macSheetSunken(cornerRadius: 12, stroke: promptBuffer.isFocused ? Theme.accent.opacity(0.55) : Theme.hairline)
                    .animation(Motion.quick, value: promptBuffer.isFocused)
                }
            }.padding(.horizontal, 20).padding(.bottom, 18)

            MacSheetFooter {
                HStack(spacing: 6) {
                    MacKeycap("⌘↩")
                    Text(selectedAgents.count == 1 ? "1 agent selected" : "\(selectedAgents.count) agents racing side-by-side")
                }
            } actions: {
                Button { onDismiss() } label: {
                    Text("Cancel")
                        .font(.system(size: 12.5, weight: .medium))
                        .foregroundStyle(Theme.textPrimary)
                        .padding(.horizontal, 14).frame(height: 34)
                        .background(Theme.bgRaised, in: Capsule())
                        .overlay { Capsule().strokeBorder(Theme.macHairline, lineWidth: 1) }
                        .contentShape(Capsule())
                }.buttonStyle(.pressable).keyboardShortcut(.cancelAction)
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
                    Text(verbatim: "\(workspaceCanonical.title) · \(promptBuffer.text.trimmingCharacters(in: .whitespacesAndNewlines))")
                        .font(.system(size: 11.5)).foregroundStyle(Theme.textSecondary).lineLimit(1)
                }
                Spacer(minLength: 12)
                if anyRunning {
                    Button(action: stopAll) {
                        Label("Stop All", systemImage: "stop.fill")
                            .font(.system(size: 12, weight: .semibold))
                            .foregroundStyle(Theme.danger)
                            .padding(.horizontal, 11).frame(height: 28)
                            .background(Theme.danger.opacity(0.12), in: Capsule())
                            .overlay { Capsule().strokeBorder(Theme.danger.opacity(0.32), lineWidth: 1) }
                            .contentShape(Capsule())
                    }.buttonStyle(.pressable)
                }
                MacSheetCloseButton(cancelShortcut: true, action: onDismiss)
            }.padding(.horizontal, 18).padding(.vertical, 13)
            Divider().overlay(Theme.hairline)
            HStack(spacing: 12) {
                ForEach(lanes) { lane in
                    RaceLaneColumn(
                        lane: lane, store: lane.sessionId.flatMap { model.existingStore($0) },
                        onFinish: { markLaneFinished(lane.id, cancelled: $0) }, onFail: { markLaneFailed(lane.id, message: $0) },
                        onAdopt: { onAdopt($0) }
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
        let trimmed = promptBuffer.text.trimmingCharacters(in: .whitespacesAndNewlines)
        let activeAgents = selectedAgents.filter { model.isReady($0) }
        guard !trimmed.isEmpty, !activeAgents.isEmpty else { return }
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
        let hold = transcriptHold
        switch MacWorkspaceMapper.resolve(workspace, for: agentId, in: model) {
        case .unmountedInCC(let mac): markLaneFailed(agentId, message: String(localized: "Folder \(mac) is not mounted inside Claude Code."))
        case .mapped(let cwd, _):
            do {
                let sid = try await model.newSession(cwd: cwd, agent: agentId)
                let store = model.store(for: sid)
                if let idx = lanes.firstIndex(where: { $0.id == agentId }) { lanes[idx].sessionId = sid; lanes[idx].status = .running; lanes[idx].startedAt = Date() }
                if !hold.isOver { model.hold(hold, hold.sessionIds.union([sid])) }
                model.send(store, text: promptText, images: [])
                if hold.isOver { model.leave(store) }   // the sheet was closed before this one had started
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
