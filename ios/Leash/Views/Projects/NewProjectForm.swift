#if os(macOS)
import AppKit
#endif
import SwiftUI

/// A new project: a name and an agent are enough; the rest has a default or can be said later.
struct NewProjectForm: View {
    let created: (String) -> Void
    let cancel: () -> Void

    @State private var name = ""
    @State private var agent = ""
    @State private var folder: String?
    /// `nil` = Cloud (bridge host); non-nil = desktop workspace peerId.
    @State private var selectedPeerId: String?
    @State private var lastPeer: WorkspacePeerSummary?
    @State private var localFolder = ""
    @State private var selectedMcpIds: Set<String> = []
    @State private var selectedSkillNames: Set<String> = []
    @State private var capabilitiesOpen = false
    @State private var tint: ProjectTint = .indigo
    @State private var goal = ""
    @State private var notes = ""
    @State private var notesOpen = false
    @State private var browsing = false
    #if os(macOS)
    @State private var broadAsk: MacBroadFolderAsk?
    #endif
    @FocusState private var nameFocused: Bool
    @AppStorage("lastNewAgent") private var lastAgent = "agy"

    private static let card = "project.new"

    private var projects: ProjectsModel { .shared }
    private var busy: Bool { projects.busy.contains(Self.card) }
    private var agents: [String] { projects.isSample ? ["claude", "codex", "agy"] : projects.app.agents.map(\.id) }
    private var peers: [WorkspacePeerSummary] { projects.isSample ? [] : projects.app.workspacePeers }
    #if os(macOS)
    private var macLocation: WorkspacePick.MacLocation {
        WorkspacePick.macLocation(
            selectedPeerId: selectedPeerId,
            peers: peers,
            lastPeer: lastPeer,
            localPeerId: MacLocalWorkspaceController.shared.config.peerId,
            hostContext: MacAttachmentMapper.context(for: agent, in: projects.app)
        )
    }
    private var pick: WorkspacePick { macLocation.pick }
    private var peerChoices: [WorkspacePeerSummary] { macLocation.choices }
    private var bridgeIsThisMac: Bool { macLocation.bridgeIsThisMac }
    #else
    private var pick: WorkspacePick { WorkspacePick(id: selectedPeerId, peers: peers, last: lastPeer) }
    private var peerChoices: [WorkspacePeerSummary] { pick.choices(from: peers) }
    private var bridgeIsThisMac: Bool { false }
    #endif
    private var activePeer: WorkspacePeerSummary? { pick.peer }
    /// The computer that would refuse the folder in the field: it is none of those its user allowed there.
    private var refusingPeer: WorkspacePeerSummary? {
        guard let peer = activePeer, !pick.isOffline, !peer.permits(localFolder) else { return nil }
        #if os(macOS)
        if isThisMac(peer) { return nil }
        #endif
        return peer
    }
    private var canCreate: Bool {
        let hasFolder = activePeer == nil || !localFolder.trimmed.isEmpty
        return !name.trimmed.isEmpty && ready(agent) && hasFolder && !pick.isOffline && !projects.isStale
    }

    private func ready(_ id: String) -> Bool { projects.isSample ? !id.isEmpty : projects.app.isReady(id) }

    var body: some View {
        NewProjectSheet(title: "New Project", confirm: "Create", ready: canCreate, busy: busy, cancel: cancel, action: { create() }) {
            form
        }
        #if os(macOS)
        .asksForBroadFolder($broadAsk)
        #endif
        .onAppear(perform: prepare)
        .task { @MainActor in nameFocused = true }
        .onChange(of: agent) { _, _ in if activePeer == nil { folder = nil } }   // another agent may be on another computer
        .onChange(of: activePeer, initial: true) { _, peer in if let peer, peer.online { lastPeer = peer } }
        .onChange(of: pick.id) { _, _ in syncPeerDefaults() }
        .onDisappear { projects.cardErrors[Self.card] = nil }
    }

    private var form: some View {
        Form {
            if projects.cardErrors[Self.card] != nil { Section { ProjectCallError(card: Self.card) } }
            Section {
                TextField("Name", text: $name, prompt: Text("e.g. Combat and balance"))
                    .focused($nameFocused)
                    .submitLabel(.done)
                LabeledContent("Color") { NewProjectTints(tint: $tint) }
            }
            Section("Agent") {
                if agents.isEmpty { Text("Start an agent first").foregroundStyle(Theme.textSecondary) }
                ForEach(agents, id: \.self) { id in agentRow(id) }
            }
            if !peerChoices.isEmpty {
                locationSection
            }
            if let peer = activePeer {
                localFolderSection(peer)
            } else {
                Section {
                    #if os(macOS)
                    NewProjectFolderRow(
                        agent: agent,
                        folder: folder,
                        fallback: "Agent's home folder",
                        browsing: $browsing,
                        clear: { folder = nil },
                        onPick: bridgeIsThisMac ? { pickMacFolderForBridge() } : nil
                    )
                    #else
                    NewProjectFolderRow(agent: agent, folder: folder, fallback: "Agent's home folder", browsing: $browsing, clear: { folder = nil })
                    #endif
                }
            }
            Section("First Message") {
                TextField("First Message", text: $goal, prompt: Text("What should the coordinator start on?"), axis: .vertical)
                    .lineLimit(3...8)
                    .formFieldLabelHidden()
            }
            Section {
                DisclosureGroup(isExpanded: $notesOpen) {
                    TextField("Notes", text: $notes, prompt: Text("Goals, house rules, anything every task should know"), axis: .vertical)
                        .lineLimit(4...14)
                        .formFieldLabelHidden()
                } label: {
                    Text("Notes")
                }
            }
        }
        .formStyle(.grouped)
        #if os(macOS)
        .scrollContentBackground(.hidden)
        #else
        .scrollDismissesKeyboard(.interactively)
        #endif
        .projectFolderBrowser($browsing, from: folder, agent: agent) { folder = $0 }
    }

    private var locationSection: some View {
        Section {
            ForEach(peerChoices, id: \.peerId) { peer in
                Button { selectPeer(peer.peerId); Haptics.selection() } label: {
                    HStack(spacing: 10) {
                        Image(systemName: peer.platform == .macos ? "laptopcomputer" : "desktopcomputer")
                            .foregroundStyle(pick.id == peer.peerId ? Theme.accent : Theme.textSecondary)
                            .frame(width: 18)
                        VStack(alignment: .leading, spacing: 1) {
                            Text(verbatim: peerTitle(peer)).foregroundStyle(Theme.textPrimary)
                            if peer.online {
                                Text(verbatim: peer.name).font(.caption).foregroundStyle(Theme.textTertiary)
                            } else {
                                Text("Offline").font(.caption).foregroundStyle(Theme.attention)
                            }
                        }
                        Spacer(minLength: 8)
                        if pick.id == peer.peerId {
                            Image(systemName: "checkmark").fontWeight(.semibold).foregroundStyle(Theme.accent)
                        }
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
            Button { selectPeer(nil); Haptics.selection() } label: {
                HStack(spacing: 10) {
                    Image(systemName: bridgeIsThisMac ? "laptopcomputer" : "cloud")
                        .foregroundStyle(pick.id == nil ? Theme.accent : Theme.textSecondary)
                        .frame(width: 18)
                    VStack(alignment: .leading, spacing: 1) {
                        Text(verbatim: bridgeIsThisMac ? String(localized: "This Computer") : String(localized: "Cloud"))
                            .foregroundStyle(Theme.textPrimary)
                        Text(verbatim: projects.app.bridgeHostname ?? String(localized: "Bridge"))
                            .font(.caption).foregroundStyle(Theme.textTertiary)
                    }
                    Spacer(minLength: 8)
                    if pick.id == nil {
                        Image(systemName: "checkmark").fontWeight(.semibold).foregroundStyle(Theme.accent)
                    }
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
        } header: {
            Text("workspace.location")
        } footer: {
            if pick.isOffline, let peer = activePeer {
                Text("\(peer.name) is offline").foregroundStyle(Theme.attention)
            }
        }
    }

    private func selectPeer(_ id: String?) {
        if id != pick.id { selectedPeerId = id }
    }

    private func localFolderSection(_ peer: WorkspacePeerSummary) -> some View {
        let readyMcps = peer.mcpServers.filter { $0.error == nil }
        let recents = projects.app.recentLocalFolders(peerId: peer.peerId) + peer.roots.filter { !projects.app.recentLocalFolders(peerId: peer.peerId).contains($0) }
        return Section {
            HStack(spacing: 8) {
                TextField("Folder", text: $localFolder, prompt: Text(verbatim: "~/…"))
                    .font(.system(.body, design: .monospaced))
                    #if os(iOS)
                    .textInputAutocapitalization(.never).autocorrectionDisabled()
                    #endif
                #if os(macOS)
                if isThisMac(peer) {
                    Button("Choose…") { pickMacFolder() }
                        .controlSize(.small)
                }
                #endif
            }
            if !recents.isEmpty {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 6) {
                        ForEach(recents.prefix(6), id: \.self) { path in
                            Button { localFolder = path } label: {
                                Text(verbatim: projects.app.shortLocalPath(path, home: peer.home))
                                    .font(.caption)
                                    .foregroundStyle(localFolder == path ? Theme.accent : Theme.textSecondary)
                                    .padding(.horizontal, 8)
                                    .padding(.vertical, 3)
                                    .background((localFolder == path ? Theme.accent.opacity(0.14) : Theme.bgSunken), in: Capsule())
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }
            }
            if !readyMcps.isEmpty || !peer.skills.isEmpty {
                DisclosureGroup(isExpanded: $capabilitiesOpen) {
                    ForEach(readyMcps, id: \.id) { srv in
                        Toggle(srv.name, isOn: Binding(
                            get: { selectedMcpIds.contains(srv.id) },
                            set: { if $0 { selectedMcpIds.insert(srv.id) } else { selectedMcpIds.remove(srv.id) } }
                        ))
                    }
                    ForEach(peer.skills, id: \.name) { sk in
                        Toggle(sk.name, isOn: Binding(
                            get: { selectedSkillNames.contains(sk.name) },
                            set: { if $0 { selectedSkillNames.insert(sk.name) } else { selectedSkillNames.remove(sk.name) } }
                        ))
                    }
                } label: {
                    let mcpN = readyMcps.filter { selectedMcpIds.contains($0.id) }.count
                    let skN = peer.skills.filter { selectedSkillNames.contains($0.name) }.count
                    Text("\(mcpN) MCP · \(skN) Skills")
                        .foregroundStyle(Theme.textSecondary)
                }
            }
        } header: {
            Text("Folder")
        } footer: {
            VStack(alignment: .leading, spacing: 6) {
                if let peer = refusingPeer {
                    Text(verbatim: peer.notPermittedHint).foregroundStyle(Theme.attention)
                }
                Text("Tasks and git worktrees run locally on \(peer.name).")
            }
        }
    }

    private func peerTitle(_ peer: WorkspacePeerSummary) -> String {
        #if os(macOS)
        if isThisMac(peer) { return String(localized: "This Computer") }
        #endif
        return peer.name
    }

    #if os(macOS)
    private func isThisMac(_ peer: WorkspacePeerSummary) -> Bool {
        peer.peerId == MacLocalWorkspaceController.shared.config.peerId
    }

    private func pickMacFolder() {
        if let path = chooseMacFolder(initial: localFolder) {
            localFolder = path
        }
    }

    private func pickMacFolderForBridge() {
        if let path = chooseMacFolder(initial: folder) {
            folder = path
        }
    }

    private func chooseMacFolder(initial: String?) -> String? {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = false
        panel.prompt = String(localized: "Choose Folder")
        if let current = initial?.trimmed, !current.isEmpty {
            panel.directoryURL = URL(fileURLWithPath: MacLocalWorkspaceConfig.expandTilde(current))
        }
        return panel.runModal() == .OK ? panel.url?.path : nil
    }
    #endif

    private func syncPeerDefaults() {
        guard let peer = activePeer else {
            selectedMcpIds = []
            selectedSkillNames = []
            return
        }
        selectedMcpIds = Set(peer.mcpServers.filter { $0.error == nil }.map(\.id))
        selectedSkillNames = Set(peer.skills.map(\.name))
        if localFolder.trimmed.isEmpty {
            let known = projects.app.recentLocalFolders(peerId: peer.peerId) + peer.roots
            #if os(macOS)
            localFolder = (isThisMac(peer) ? MacLocalWorkspaceController.shared.proposal(known) : known.first) ?? ""
            #else
            localFolder = known.first ?? ""
            #endif
        }
    }

    private func agentRow(_ id: String) -> some View {
        let up = ready(id)
        return Button { agent = id; Haptics.selection() } label: {
            HStack(spacing: 10) {
                AgentIcon(agent: id, size: 18)
                Text(verbatim: projects.agentLabel(id)).foregroundStyle(Theme.textPrimary)
                Spacer(minLength: 8)
                if !up {
                    Text("Not running").foregroundStyle(Theme.textTertiary)
                } else if id == agent {
                    Image(systemName: "checkmark").fontWeight(.semibold).foregroundStyle(Theme.accent)
                }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(!up)
        .opacity(up ? 1 : 0.55)
        .accessibilityAddTraits(id == agent ? .isSelected : [])
    }

    /// The agent used last when it is up, and a colour no project has yet.
    private func prepare() {
        guard agent.isEmpty else { return }
        agent = agents.contains(lastAgent) && ready(lastAgent) ? lastAgent : agents.first(where: ready) ?? ""
        let taken = Set(projects.projects.map(\.tint))
        tint = ProjectTint.allCases.first { !taken.contains($0) } ?? .indigo
        #if os(macOS)
        let localCfg = MacLocalWorkspaceController.shared.config
        if localCfg.enabled, peers.contains(where: { $0.peerId == localCfg.peerId && $0.online }) {
            selectedPeerId = localCfg.peerId
            syncPeerDefaults()
        }
        #endif
    }

    /// `agreed`: to agents in the home folder or on a whole volume of this Mac.
    private func create(agreed: Bool = false) {
        guard canCreate, !busy else { return }
        #if os(macOS)
        if let peer = activePeer, isThisMac(peer) {
            let (local, root) = (MacLocalWorkspaceController.shared, localFolder.trimmed)
            guard agreed || !local.needsConsent(root) else {
                broadAsk = MacBroadFolderAsk(folder: root) { create(agreed: true) }
                return
            }
            local.rememberPicked(root, agreed: agreed)
        }
        #endif
        let ws: SessionWorkspaceRef? = activePeer.map { peer in
            SessionWorkspaceRef(
                peerId: peer.peerId,
                peerName: peer.name,
                root: localFolder.trimmed,
                mcpServers: Array(selectedMcpIds).sorted(),
                skills: Array(selectedSkillNames).sorted()
            )
        }
        let targetFolder = ws?.root ?? folder
        Task {
            await projects.perform(Self.card) {
                let made = try await projects.create(name: name, agent: agent, folder: targetFolder, workspace: ws, tint: tint, notes: notes, goal: goal)
                created(made.id)
            }
        }
    }
}
