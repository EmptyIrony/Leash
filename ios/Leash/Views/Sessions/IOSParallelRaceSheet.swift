#if os(iOS)
import SwiftUI

/// Multi-Brain Parallel Race Arena for iPhone:
/// Setup (multi-select up to 3 ready agents, workspace menu, multiline prompt)
/// and Live Arena (simultaneous top scoreboard strip + swipeable lane pager with Adopt Winner).
struct IOSParallelRaceSheet: View {
    let initialWorkspace: String?
    let onAdopt: (String) -> Void

    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    @State private var isRacing = false
    @State private var selectedAgents: [String] = []
    @State private var workspace = "~"
    @State private var prompt = ""
    @State private var lanes: [IOSRaceLane] = []
    @State private var selectedLaneId = ""
    @State private var nextRank = 1
    @State private var launchTask: Task<Void, Never>?
    @State private var adoptedSessionId: String?
    @State private var transcriptHold = TranscriptHold()
    @State private var showCloseConfirm = false
    @FocusState private var promptFocused: Bool

    init(initialWorkspace: String? = nil, onAdopt: @escaping (String) -> Void) {
        self.initialWorkspace = initialWorkspace; self.onAdopt = onAdopt
    }

    init(snapshotPrompt: String, snapshotWorkspace: String = "~/workspace/Leash", snapshotLanes: [IOSRaceLane]) {
        self.initialWorkspace = snapshotWorkspace; self.onAdopt = { _ in }
        _isRacing = State(initialValue: true); _prompt = State(initialValue: snapshotPrompt)
        _workspace = State(initialValue: snapshotWorkspace); _lanes = State(initialValue: snapshotLanes)
        _selectedAgents = State(initialValue: snapshotLanes.map(\.agentId))
        _selectedLaneId = State(initialValue: snapshotLanes.first?.id ?? "")
    }

    private var availableAgents: [AgentInfo] {
        model.agents.isEmpty
            ? [AgentInfo(id: "agy", label: model.agentLabel("agy"), state: model.agentReady ? "ready" : "offline", imageInput: model.imageInput)]
            : model.agents
    }
    private var readyAgents: [AgentInfo] { availableAgents.filter { model.isReady($0.id) } }

    private var recentWorkspaces: [String] {
        var seen = Set<String>(["~"]); var out: [String] = []
        let ordered = selectedAgents + availableAgents.map(\.id).filter { !selectedAgents.contains($0) }
        for agentId in ordered {
            for raw in model.recentFolders(agent: agentId) {
                let short = normalizeWorkspace(raw, agent: agentId)
                if seen.insert(short).inserted { out.append(short) }
            }
        }
        return Array(out.prefix(12))
    }

    private var workspaceTitle: String { workspace == "~" ? String(localized: "Home") : (workspace as NSString).lastPathComponent }
    private var canStartRace: Bool { !prompt.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && selectedAgents.contains { model.isReady($0) } }
    private var finishedCount: Int { lanes.filter(\.isFinished).count }
    private var anyRunning: Bool {
        lanes.contains { $0.isLaunching || ($0.sessionId.flatMap { model.existingStore($0)?.running } ?? $0.isRunningState) }
    }
    private var raceStatusText: String {
        if finishedCount == 0 { return anyRunning ? String(localized: "Racing…") : String(localized: "Race ended") }
        return finishedCount == lanes.count ? String(localized: "All \(lanes.count) finished") : String(localized: "\(finishedCount) of \(lanes.count) finished")
    }
    private var launchGradient: LinearGradient {
        let colors = selectedAgents.map { Theme.agentTint(for: $0) }
        if colors.count >= 2 { return LinearGradient(colors: colors, startPoint: .leading, endPoint: .trailing) }
        let base = colors.first ?? Theme.accent
        return LinearGradient(colors: [base, base.opacity(0.78)], startPoint: .leading, endPoint: .trailing)
    }

    var body: some View {
        NavigationStack {
            Group {
                if !isRacing {
                    setupView.transition(reduceMotion ? .opacity : .asymmetric(insertion: .opacity, removal: .opacity.combined(with: .scale(scale: 0.98))))
                } else {
                    racingView.transition(reduceMotion ? .opacity : .asymmetric(insertion: .opacity.combined(with: .scale(scale: 0.985)), removal: .opacity))
                }
            }
            .animation(Motion.layout, value: isRacing)
            .background {
                ZStack {
                    SpaceBackground(stars: false)
                    if let lead = selectedAgents.first {
                        RadialGradient(colors: [Theme.agentTint(for: lead).opacity(0.11), .clear], center: .top, startRadius: 16, endRadius: 360).ignoresSafeArea()
                    }
                }
            }
            .navigationTitle(isRacing ? "Parallel Race" : "New Race")
            .inlineNavigationTitle()
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(isRacing ? "Close" : "Cancel") {
                        if isRacing && anyRunning { showCloseConfirm = true } else { dismiss() }
                    }
                }
                if isRacing && anyRunning {
                    ToolbarItem(placement: .topBarTrailing) {
                        Button { Haptics.impact(.medium); stopAll() } label: {
                            Label("Stop All", systemImage: "stop.fill").font(.caption.weight(.semibold)).foregroundStyle(Theme.danger)
                        }
                    }
                }
            }
            .confirmationDialog("Race still in progress", isPresented: $showCloseConfirm, titleVisibility: .visible) {
                Button("Stop All & Close", role: .destructive) { stopAll(); dismiss() }
                Button("Keep Running in Background") { dismiss() }
                Button("Cancel", role: .cancel) {}
            } message: {
                Text("Active agents are still streaming responses.")
            }
        }
        .interactiveDismissDisabled(isRacing && anyRunning)
        .onDisappear { cleanupNonAdoptedLanes() }
        .onAppear {
            guard !isRacing, selectedAgents.isEmpty else { return }
            selectedAgents = Array(readyAgents.prefix(3).map(\.id))
            if let initialWorkspace, !initialWorkspace.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                workspace = normalizeWorkspace(initialWorkspace, agent: selectedAgents.first ?? "agy")
            } else if let firstRecent = recentWorkspaces.first { workspace = firstRecent }
        }
        .onChange(of: model.agents.map(\.state)) { _, _ in
            if !isRacing && selectedAgents.isEmpty { selectedAgents = Array(readyAgents.prefix(3).map(\.id)) }
        }
    }

    // MARK: - Setup Stage

    private var setupView: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                racersSection; workspaceSection; promptSection
            }
            .padding(.horizontal, 18).padding(.top, 12).padding(.bottom, 20)
        }
        .scrollDismissesKeyboard(.interactively)
        .safeAreaInset(edge: .bottom, spacing: 0) { setupLaunchBar }
    }

    private var racersSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("Racers (Up to 3)").sectionLabelStyle()
                Spacer()
                if readyAgents.count >= 2 && selectedAgents.count < min(3, readyAgents.count) {
                    Button("Select All") {
                        Haptics.selection()
                        withAnimation(.spring(duration: 0.26, bounce: 0.28)) { selectedAgents = Array(readyAgents.prefix(3).map(\.id)) }
                    }.font(.caption.weight(.semibold)).foregroundStyle(Theme.accent)
                }
            }
            VStack(spacing: 8) {
                ForEach(availableAgents) { agent in
                    IOSRaceAgentPill(agent: agent, ready: model.isReady(agent.id), selected: selectedAgents.contains(agent.id)) { toggleAgent(agent.id) }
                }
            }
            if readyAgents.isEmpty {
                Label("No agents are ready right now. Connect your Bridge first.", systemImage: "bolt.horizontal.circle")
                    .font(.footnote).foregroundStyle(Theme.attention).padding(12).frame(maxWidth: .infinity, alignment: .leading)
                    .background(Theme.attention.opacity(0.12), in: RoundedRectangle(cornerRadius: Theme.Radius.row, style: .continuous))
            }
        }
    }

    private var workspaceSection: some View {
        let shape = RoundedRectangle(cornerRadius: Theme.Radius.row, style: .continuous)
        return VStack(alignment: .leading, spacing: 8) {
            Text("Workspace").sectionLabelStyle()
            Menu {
                Button { Haptics.selection(); workspace = "~" } label: { Label("Home (~)", systemImage: workspace == "~" ? "checkmark" : "house") }
                if !recentWorkspaces.isEmpty {
                    Divider()
                    ForEach(recentWorkspaces, id: \.self) { folder in
                        Button { Haptics.selection(); workspace = folder } label: { Label(folder, systemImage: workspace == folder ? "checkmark" : "folder") }
                    }
                }
            } label: {
                HStack(spacing: 10) {
                    Image(systemName: workspace == "~" ? "house.fill" : "folder.fill").font(.subheadline.weight(.semibold)).foregroundStyle(Theme.accent)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(verbatim: workspaceTitle).font(.subheadline.weight(.medium)).foregroundStyle(Theme.textPrimary).lineLimit(1)
                        Text(verbatim: workspace).font(.caption.monospaced()).foregroundStyle(Theme.textTertiary).lineLimit(1).truncationMode(.middle)
                    }
                    Spacer(minLength: 8)
                    Image(systemName: "chevron.up.chevron.down").font(.caption.weight(.semibold)).foregroundStyle(Theme.textTertiary)
                }
                .padding(.horizontal, 12).padding(.vertical, 10)
                .background(Theme.bgRaised, in: shape).overlay { shape.strokeBorder(Theme.hairline, lineWidth: 1) }.contentShape(shape)
            }.customLabelMenu()
        }
    }

    private var promptSection: some View {
        let shape = RoundedRectangle(cornerRadius: Theme.Radius.card, style: .continuous)
        return VStack(alignment: .leading, spacing: 8) {
            Text("Prompt").sectionLabelStyle()
            TextField("Ask a hard question, propose an architecture, or compare fixes…", text: $prompt, axis: .vertical)
                .font(.body).lineLimit(4...8).focused($promptFocused).padding(12)
                .background(Theme.bgSunken, in: shape)
                .overlay { shape.strokeBorder(promptFocused ? Theme.accent.opacity(0.6) : Theme.hairline, lineWidth: promptFocused ? 1.5 : 1) }
                .animation(Motion.quick, value: promptFocused)
        }
    }

    private var setupLaunchBar: some View {
        VStack(spacing: 6) {
            Divider().overlay(Theme.hairline)
            Button(action: startRace) {
                HStack(spacing: 8) {
                    Image(systemName: "flag.checkered").font(.subheadline.weight(.semibold))
                    Text("Start Race").font(.subheadline.weight(.semibold))
                    if selectedAgents.count >= 2 {
                        Text(verbatim: "· \(selectedAgents.count) Brains").font(.caption.weight(.bold))
                            .padding(.horizontal, 7).padding(.vertical, 2)
                            .background((canStartRace ? Color.white.opacity(0.18) : Theme.hairline), in: Capsule())
                    }
                }
                .foregroundStyle(canStartRace ? .white : Theme.textSecondary)
                .frame(maxWidth: .infinity, minHeight: 50)
                .background {
                    if canStartRace { Capsule().fill(launchGradient) }
                    else { Capsule().fill(Theme.bgRaised).overlay(Capsule().strokeBorder(Theme.hairline, lineWidth: 1)) }
                }
                .contentShape(Capsule())
            }
            .buttonStyle(.pressable(scale: 0.98)).disabled(!canStartRace)
            .padding(.horizontal, 18).padding(.top, 10).padding(.bottom, 14)
        }.background(.ultraThinMaterial)
    }

    // MARK: - Live Racing Stage

    private var racingView: some View {
        VStack(spacing: 0) {
            HStack(spacing: 8) {
                if anyRunning { ActivitySpinner(size: 14, color: Theme.running) }
                else { Image(systemName: "flag.checkered.circle.fill").font(.subheadline).foregroundStyle(Theme.success) }
                Text(verbatim: raceStatusText).font(.caption.weight(.semibold))
                    .foregroundStyle(anyRunning ? Theme.running : Theme.success)
                    .padding(.horizontal, 8).padding(.vertical, 3)
                    .background((anyRunning ? Theme.running : Theme.success).opacity(0.13), in: Capsule())
                    .contentTransition(.numericText())
                let compactPrompt = prompt.trimmingCharacters(in: .whitespacesAndNewlines).replacingOccurrences(of: "\n", with: " ")
                Text(verbatim: "\(workspaceTitle) · \(compactPrompt)")
                    .font(.caption).foregroundStyle(Theme.textSecondary).lineLimit(1)
                Spacer(minLength: 4)
            }
            .padding(.horizontal, 16).padding(.vertical, 8)
            Divider().overlay(Theme.hairline)
            IOSRaceArenaView(lanes: lanes, selectedLaneId: $selectedLaneId, onFinish: markLaneFinished, onFail: markLaneFailed, onAdopt: adoptSession)
        }
    }

    // MARK: - Actions & Workspace Resolution

    private enum ResolvedWorkspace { case mapped(String), failed(String) }

    private func toggleAgent(_ id: String) {
        guard model.isReady(id) else { return }
        Haptics.selection()
        withAnimation(.spring(duration: 0.26, bounce: 0.30)) {
            if let idx = selectedAgents.firstIndex(of: id) { selectedAgents.remove(at: idx) }
            else if selectedAgents.count < 3 { selectedAgents.append(id) }
        }
    }

    private func startRace() {
        let trimmed = prompt.trimmingCharacters(in: .whitespacesAndNewlines)
        let activeAgents = selectedAgents.filter { model.isReady($0) }
        guard !trimmed.isEmpty, !activeAgents.isEmpty else { return }
        promptFocused = false; Haptics.impact(.heavy)
        let now = Date(); nextRank = 1
        lanes = activeAgents.map { IOSRaceLane(id: $0, agentId: $0, label: model.agentLabel($0), startedAt: now) }
        selectedLaneId = activeAgents[0]
        withAnimation(Motion.layout) { isRacing = true }

        let targetWorkspace = workspace
        launchTask?.cancel()
        launchTask = Task { @MainActor in
            await withTaskGroup(of: Void.self) { group in
                for agentId in activeAgents {
                    group.addTask { @MainActor in await launchLane(agentId: agentId, workspace: targetWorkspace, promptText: trimmed) }
                }
            }
        }
    }

    @MainActor private func launchLane(agentId: String, workspace: String, promptText: String) async {
        guard !Task.isCancelled else { return }
        switch resolveWorkspace(workspace, for: agentId) {
        case .failed(let message): markLaneFailed(agentId, message: message)
        case .mapped(let cwd):
            do {
                let sid = try await model.newSession(cwd: cwd, agent: agentId)
                let store = model.store(for: sid)
                guard !Task.isCancelled else { model.detach(store); return }
                if !store.attached { await model.attach(store) }
                guard !Task.isCancelled else { model.detach(store); return }
                if let idx = lanes.firstIndex(where: { $0.id == agentId }) {
                    lanes[idx].sessionId = sid; lanes[idx].status = .running; lanes[idx].startedAt = Date()
                }
                model.hold(transcriptHold, transcriptHold.sessionIds.union([sid]))
                model.send(store, text: promptText, images: [])
            } catch {
                guard !Task.isCancelled else { return }
                markLaneFailed(agentId, message: error.localizedDescription)
            }
        }
    }

    private func markLaneFinished(_ id: String, cancelled: Bool) {
        guard let idx = lanes.firstIndex(where: { $0.id == id }), lanes[idx].isRunningState else { return }
        var wonFirst = false
        withAnimation(reduceMotion ? .easeOut(duration: 0.16) : .spring(duration: 0.36, bounce: 0.24)) {
            lanes[idx].status = cancelled ? .stopped : .finished; lanes[idx].finishedAt = Date()
            if !cancelled && lanes[idx].finishRank == nil {
                lanes[idx].finishRank = nextRank; if nextRank == 1 { wonFirst = true }; nextRank += 1
            }
        }
        if wonFirst { Haptics.success() }
    }

    private func markLaneFailed(_ id: String, message: String) {
        guard let idx = lanes.firstIndex(where: { $0.id == id }) else { return }
        withAnimation(Motion.quick) { lanes[idx].status = .failed(message); lanes[idx].finishedAt = Date() }
    }

    private func stopAll() {
        for lane in lanes { if let sid = lane.sessionId, let store = model.existingStore(sid), store.running { model.cancel(store) } }
    }

    private func adoptSession(_ sessionId: String) {
        adoptedSessionId = sessionId
        Haptics.success(); onAdopt(sessionId)
    }

    private func cleanupNonAdoptedLanes() {
        launchTask?.cancel()
        launchTask = nil
        model.release(transcriptHold)
        for lane in lanes {
            guard let sid = lane.sessionId, sid != adoptedSessionId, let store = model.existingStore(sid) else { continue }
            model.detach(store)
        }
    }

    private func normalizeWorkspace(_ raw: String, agent: String) -> String {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, trimmed != "~" else { return "~" }
        let short = model.shortPath(trimmed, agent: agent)
        return short.isEmpty ? "~" : short
    }

    private func resolveWorkspace(_ shortPath: String, for agentId: String) -> ResolvedWorkspace {
        let targetHome = model.home(for: agentId)?.trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: "/+$", with: "", options: .regularExpression)
        let isContainerCC = targetHome == "/config"
        if shortPath == "~" { return .mapped(targetHome ?? "~") }
        if shortPath.hasPrefix("~/") {
            let rel = String(shortPath.dropFirst(2))
            if isContainerCC {
                let mounted = rel == "workspace" || rel.hasPrefix("workspace/") || rel == "Downloads" || rel.hasPrefix("Downloads/")
                guard mounted else { return .failed(String(localized: "Folder \(shortPath) is not mounted inside \(model.agentLabel(agentId)).")) }
            }
            if let targetHome, !targetHome.isEmpty { return .mapped("\(targetHome)/\(rel)") }
            return .mapped(shortPath)
        }
        return isContainerCC ? .failed(String(localized: "Folder \(shortPath) is not mounted inside \(model.agentLabel(agentId)).")) : .mapped(shortPath)
    }
}

#endif
