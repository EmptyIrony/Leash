import AppKit
import SwiftUI

// The Mac's New Conversation sheet, in New Thread's grammar: agent pods with live state, an optional Location switcher
// (connected desktop peer vs Cloud/Bridge), a folder field that takes a typed or pasted path (~ is the host's home),
// and a well of recent folders. One click picks a folder, a double click (or Return) starts there; ↑ / ↓ walk the list
// and ⌘1…⌘9 pick an agent, so ⌘N then Return starts a conversation in the most recent folder.

struct MacNewSessionSheet: View {
    var onCreated: (String) -> Void
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @Environment(\.openSettings) private var openSettings
    @AppStorage("lastNewAgent") private var agent = "agy"
    /// `nil` = Cloud (bridge host); non-nil = desktop workspace peerId.
    @State private var selectedPeerId: String?
    @State private var lastPeer: WorkspacePeerSummary?
    @State private var selectedMcpIds: Set<String> = []
    @State private var selectedSkillNames: Set<String> = []
    /// What the field shows and you edit: a short path (~/…) or a full one.
    @State private var folderPath = ""
    /// The full path of the folder last picked from the list or the browser.
    @State private var selectedFolder: String?
    /// The folder a conversation is being started in.
    @State private var creating: String?
    @State private var error: String?
    @State private var browsing = false
    @State private var broadAsk: MacBroadFolderAsk?
    @State private var fieldHovered = false
    @FocusState private var focus: Field?

    private enum Field: Hashable { case folder, list }

    private var localController: MacLocalWorkspaceController { MacLocalWorkspaceController.shared }
    private var location: WorkspacePick.MacLocation {
        WorkspacePick.macLocation(
            selectedPeerId: selectedPeerId,
            peers: model.workspacePeers,
            lastPeer: lastPeer,
            localPeerId: localController.config.peerId,
            hostContext: MacAttachmentMapper.context(for: agent, in: model)
        )
    }
    private var pick: WorkspacePick { location.pick }
    private var peerChoices: [WorkspacePeerSummary] { location.choices }
    private var activePeer: WorkspacePeerSummary? { location.activePeer }
    private var isLocalPeerThisMac: Bool { activePeer?.peerId == localController.config.peerId }
    private var usesNativeFolderPicker: Bool { location.usesNativeFolderPicker(localPeerId: localController.config.peerId) }
    private var agentIds: [String] { model.agents.isEmpty ? ["agy"] : model.agents.map(\.id) }
    private var recent: [String] {
        if let peer = activePeer {
            var list = model.recentLocalFolders(peerId: peer.peerId)
            for root in peer.roots where !list.contains(root) { list.append(root) }
            return list
        }
        return model.recentFolders(agent: agent)
    }
    private var ready: Bool { model.isReady(agent) }
    private var canBrowse: Bool {
        if usesNativeFolderPicker { return creating == nil }
        if activePeer != nil { return false }
        return model.isConnected && ready && creating == nil
    }
    private var canStart: Bool { !resolvedPath.isEmpty && ready && creating == nil && !pick.isOffline }

    /// The computer that would refuse the folder in the field: it is none of those its user allowed there.
    private var refusingPeer: WorkspacePeerSummary? {
        guard let peer = activePeer, !pick.isOffline, !isLocalPeerThisMac, !peer.permits(resolvedPath) else { return nil }
        return peer
    }

    private func displayPath(_ cwd: String) -> String {
        if let peer = activePeer { return model.shortLocalPath(cwd, home: peer.home) }
        return model.shortPath(cwd, agent: agent)
    }

    /// The folder Start uses: the picked one while the field still shows it, else the field with ~ expanded.
    private var resolvedPath: String {
        if let s = selectedFolder, folderPath == displayPath(s) { return s }
        return expand(folderPath)
    }

    /// The well keeps one height across agents (switching never resizes the sheet); short only when no agent has any.
    private var wellHeight: CGFloat {
        (agentIds.contains { !model.recentFolders(agent: $0).isEmpty } || !recent.isEmpty) ? 216 : 140
    }

    var body: some View {
        VStack(spacing: 0) {
            MacSheetHeader("New Conversation", subtitle: "Pick an agent and a working folder to start a standalone session") { dismiss() }
            VStack(alignment: .leading, spacing: 14) {
                if agentIds.count > 1 || !ready { agentSection }
                if location.showsPicker {
                    MacNewSessionWorkspacePicker(
                        peers: peerChoices,
                        localPeerId: localController.config.peerId,
                        bridgeHostname: model.bridgeHostname,
                        bridgeIsThisMac: location.bridgeIsThisMac,
                        selectedPeerId: Binding(
                            get: { location.effectivePeerId },
                            set: { if $0 != location.effectivePeerId { selectedPeerId = $0 } }
                        ),
                        selectedMcpIds: $selectedMcpIds,
                        selectedSkillNames: $selectedSkillNames,
                        onOpenLocalSettings: { openSettings() }
                    )
                    if pick.isOffline, let peer = activePeer {
                        MacSheetBanner(text: Text("\(peer.name) is offline"), systemImage: "wifi.slash", tint: Theme.attention)
                    }
                }
                folderSection
                recentSection
                if let error { MacSheetBanner.error(error) }
            }
            .padding(.horizontal, 20)
            .padding(.bottom, 16)
            .disabled(creating != nil)
            MacSheetFooter {
                if creating != nil {
                    HStack(spacing: 6) {
                        ProgressView().controlSize(.small)
                        Text("Starting…").foregroundStyle(Theme.textSecondary)
                    }
                } else {
                    Text("Double-click a folder or press Return")
                }
            } actions: {
                Button("Cancel", role: .cancel) { dismiss() }
                    .keyboardShortcut(.cancelAction)
                    .buttonStyle(.glass)
                    .controlSize(.large)
                Button("Start Conversation") { start() }
                    .keyboardShortcut(.defaultAction)
                    .buttonStyle(.glassProminent)
                    .controlSize(.large)
                    .disabled(!canStart)
            }
        }
        .frame(width: 564)
        .fixedSize(horizontal: false, vertical: true)
        .background(Theme.bgBase)
        .background { agentShortcuts }
        .asksForBroadFolder($broadAsk)
        .animation(Motion.quick, value: agent)
        .animation(Motion.quick, value: location.effectivePeerId)
        .animation(Motion.quick, value: location.bridgeIsThisMac)
        .animation(Motion.layout, value: pick.isOffline)
        .animation(Motion.layout, value: refusingPeer?.peerId)
        .animation(Motion.layout, value: ready)
        .animation(Motion.layout, value: error)
        .animation(Motion.quick, value: creating)
        .sheet(isPresented: $browsing) {
            MacFolderBrowserSheet(initialPath: resolvedPath.isEmpty ? nil : resolvedPath, agent: agent) { path in
                choose(path)
            }
            .environment(model)
        }
        .onAppear(perform: prepare)
        // a sheet takes focus once it is on screen
        .task { focus = recent.isEmpty ? .folder : .list }
        .onChange(of: agent) { _, _ in
            if activePeer == nil { resetFolder() }
            error = nil
            focus = recent.isEmpty ? .folder : .list
        }
        .onChange(of: activePeer, initial: true) { _, peer in
            if let peer, peer.online { lastPeer = peer }
        }
        .onChange(of: location.effectivePeerId) { _, _ in
            syncCapabilitiesForActivePeer()
            resetFolder()
            error = nil
        }
    }

    // MARK: Agent

    private var agentSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            MacSheetSectionLabel("Agent")
            agentPods
            if !ready {
                MacSheetBanner(text: Text("\(model.agentLabel(agent)) is not running"), systemImage: "bolt.horizontal.circle", tint: Theme.attention)
            }
        }
    }

    /// Side by side up to three; a grid beyond that.
    @ViewBuilder private var agentPods: some View {
        if agentIds.count <= 3 {
            HStack(spacing: 10) {
                ForEach(agentIds, id: \.self) { id in pod(id) }
            }
        } else {
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 155), spacing: 10)], spacing: 10) {
                ForEach(agentIds, id: \.self) { id in pod(id) }
            }
        }
    }

    private func pod(_ id: String) -> some View {
        let team = TeamModel.shared
        let remote = !team.isSample && team.board.members.first { $0.id == id }?.isRemote == true
        return MacNewSessionAgentPod(id: id, name: model.agentLabel(id), liveness: podState(id), remote: remote, selected: id == agent) {
            if id != agent { agent = id }
        }
    }

    private func podState(_ id: String) -> MacNewSessionAgentPod.Liveness {
        if model.isReady(id) { return .ready }
        if model.isConnected, let s = model.agent(id)?.state, s == "starting" || s == "connecting" { return .starting }
        return .offline
    }

    /// ⌘1…⌘9 pick the agent in that position.
    private var agentShortcuts: some View {
        ZStack {
            ForEach(Array(agentIds.prefix(9).enumerated()), id: \.element) { i, id in
                MacSheetShortcut(KeyboardShortcut(KeyEquivalent(Character(String(i + 1))), modifiers: .command)) {
                    if id != agent { agent = id }
                }
            }
        }
        .disabled(creating != nil)
    }

    // MARK: Folder

    private var folderSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                MacSheetSectionLabel("Folder")
                Spacer(minLength: 0)
                browseButton("Browse…")
            }
            HStack(spacing: 8) {
                Image(systemName: "folder")
                    .font(.system(size: 13))
                    .foregroundStyle(Theme.textSecondary)
                    .frame(width: 16)
                TextField("Folder", text: $folderPath, prompt: Text(verbatim: "~/…"))
                    .labelsHidden()
                    .textFieldStyle(.plain)
                    .font(.system(size: 13))
                    .focused($focus, equals: .folder)
                    .onSubmit { start() }
                    .onKeyPress(.downArrow) { move(1) ? .handled : .ignored }
                    .onKeyPress(.upArrow) { move(-1) ? .handled : .ignored }
                if !folderPath.isEmpty && (focus == .folder || fieldHovered) {
                    Button {
                        folderPath = ""
                        selectedFolder = nil
                        focus = .folder
                    } label: {
                        Image(systemName: "xmark.circle.fill")
                            .font(.system(size: 13))
                            .foregroundStyle(Theme.textTertiary)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.pressable)
                    .help(Text("Clear"))
                    .accessibilityLabel(Text("Clear"))
                    .transition(.opacity)
                }
            }
            .padding(.leading, 10)
            .padding(.trailing, 8)
            .frame(height: 34)
            .macSheetSunken(stroke: focus == .folder ? Theme.accent.opacity(0.65) : Theme.hairline)
            .onHover { fieldHovered = $0 }
            .animation(Motion.quick, value: focus)
            if let peer = refusingPeer {
                MacSheetBanner(text: Text(verbatim: peer.notPermittedHint), systemImage: "exclamationmark.triangle", tint: Theme.attention)
            }
        }
    }

    private func browseButton(_ title: LocalizedStringKey) -> some View {
        Button {
            if usesNativeFolderPicker {
                pickLocalMacFolder()
            } else {
                browsing = true
            }
        } label: {
            Label(title, systemImage: "folder.badge.plus")
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(Theme.accent)
                .padding(.horizontal, 6)
                .padding(.vertical, 3)
                .contentShape(Rectangle())
        }
        .buttonStyle(.pressable)
        .macHover(cornerRadius: 6)
        .disabled(!canBrowse)
        .opacity(canBrowse ? 1 : 0.45)
        .help(Text("Browse for a folder"))
    }

    // MARK: Recent folders

    private var recentSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            MacSheetSectionLabel("Recent folders")
            Group {
                if recent.isEmpty { emptyRecent } else { recentList }
            }
            .frame(maxWidth: .infinity)
            .frame(height: wellHeight)
            .macSheetSunken()
        }
    }

    private var recentList: some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(spacing: 2) {
                    ForEach(recent, id: \.self) { cwd in
                        MacRecentFolderRow(
                            name: WorkspacePath.name(cwd),
                            path: displayPath(cwd),
                            selected: isSelected(cwd),
                            busy: creating == cwd,
                            onSelect: {
                                choose(cwd)
                                focus = .list
                            },
                            onConfirm: { start(cwd) }
                        )
                        .id(cwd)
                    }
                }
                .padding(4)
            }
            .scrollBounceBehavior(.basedOnSize)
            // ↑ / ↓ once the list has focus (it takes focus when the sheet opens, and on a click)
            .focusable()
            .focused($focus, equals: .list)
            .focusEffectDisabled()
            .onKeyPress(.upArrow) { move(-1) ? .handled : .ignored }
            .onKeyPress(.downArrow) { move(1) ? .handled : .ignored }
            .onChange(of: selectedFolder) { _, f in
                guard let f, recent.contains(f) else { return }
                withAnimation(Motion.quick) { proxy.scrollTo(f) }
            }
        }
    }

    private var emptyRecent: some View {
        VStack(spacing: 6) {
            Image(systemName: "folder.badge.questionmark")
                .font(.title2)
                .foregroundStyle(Theme.textTertiary)
            Text("No recent folders")
                .font(.system(size: 13, weight: .medium))
                .foregroundStyle(Theme.textSecondary)
            Text(activePeer != nil
                 ? "Type a folder path above or choose a folder on \(activePeer!.name)."
                 : "Type a path above or browse folders on \(model.agentLabel(agent)).")
                .font(.system(size: 12))
                .foregroundStyle(Theme.textTertiary)
                .multilineTextAlignment(.center)
            if canBrowse {
                browseButton("Browse Folders…")
                    .padding(.top, 2)
            }
        }
        .padding(16)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func isSelected(_ cwd: String) -> Bool {
        selectedFolder == cwd && folderPath == displayPath(cwd)
    }

    // MARK: Actions

    private func prepare() {
        if !agentIds.contains(agent) { agent = agentIds.first ?? "agy" }
        if localController.config.enabled, model.workspacePeers.contains(where: { $0.peerId == localController.config.peerId && $0.online }) {
            selectedPeerId = localController.config.peerId
        } else {
            selectedPeerId = nil
        }
        syncCapabilitiesForActivePeer()
        resetFolder()
    }

    private func syncCapabilitiesForActivePeer() {
        guard let peer = activePeer else {
            selectedMcpIds = []
            selectedSkillNames = []
            return
        }
        selectedMcpIds = Set(peer.mcpServers.filter { $0.error == nil }.map(\.id))
        selectedSkillNames = Set(peer.skills.map(\.name))
    }

    private func pickLocalMacFolder() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = false
        panel.prompt = String(localized: "Choose Folder")
        if !resolvedPath.isEmpty {
            panel.directoryURL = URL(fileURLWithPath: MacLocalWorkspaceConfig.expandTilde(resolvedPath))
        }
        if panel.runModal() == .OK, let url = panel.url {
            choose(url.path)
        }
    }

    /// The active host's most recent folder. Without one, the agent's home on the bridge's computer and nothing on a
    /// desktop: which folder agents get there is the user's choice.
    private func resetFolder() {
        if let first = isLocalPeerThisMac ? localController.proposal(recent) : recent.first {
            choose(first)
        } else if activePeer != nil {
            selectedFolder = nil
            folderPath = ""
        } else {
            selectedFolder = nil
            folderPath = model.home(for: agent).map { model.shortPath($0, agent: agent) } ?? ""
        }
    }

    private func choose(_ cwd: String) {
        selectedFolder = cwd
        folderPath = displayPath(cwd)
        error = nil
    }

    /// Moves the pick through the recent folders; false when there is nothing to move through.
    private func move(_ delta: Int) -> Bool {
        let list = recent
        guard !list.isEmpty, creating == nil else { return false }
        let at = list.firstIndex { isSelected($0) }
        let next = at.map { min(max($0 + delta, 0), list.count - 1) } ?? (delta > 0 ? 0 : list.count - 1)
        choose(list[next])
        return true
    }

    /// "~", "~/…" and "~\\…" expand against the selected peer's home (or the cloud agent's home).
    private func expand(_ raw: String) -> String {
        WorkspacePath.expandHome(raw, home: activePeer?.home ?? model.home(for: agent))
    }

    /// Starts in the given folder (a double-clicked row) or the resolved one. Return can reach here twice (the field's
    /// submit and the default button), so it checks `creating` before anything else.
    private func start(_ folder: String? = nil, agreed: Bool = false) {
        guard creating == nil, ready, !pick.isOffline else { return }
        if let folder { choose(folder) }
        let cwd = folder ?? resolvedPath
        guard !cwd.isEmpty else { return }
        if isLocalPeerThisMac {
            guard agreed || !localController.needsConsent(cwd) else {
                broadAsk = MacBroadFolderAsk(folder: cwd) { start(cwd, agreed: true) }
                return
            }
            localController.rememberPicked(cwd, agreed: agreed)
        }
        let a = agent
        let wsRef: SessionWorkspaceRef? = activePeer.map { peer in
            SessionWorkspaceRef(
                peerId: peer.peerId,
                peerName: peer.name,
                root: cwd,
                mcpServers: Array(selectedMcpIds).sorted(),
                skills: Array(selectedSkillNames).sorted()
            )
        }
        creating = cwd
        error = nil
        Task {
            do {
                let id = try await model.newSession(cwd: cwd, agent: a, workspace: wsRef)
                creating = nil
                onCreated(id)
            } catch {
                self.error = error.localizedDescription
                creating = nil
            }
        }
    }
}

