import SwiftUI

/// A project's name, colour, folder, and whether task news reaches its coordinator on its own.
struct ProjectSettingsForm: View {
    let project: Project
    let done: () -> Void

    @State private var name: String
    @State private var tint: ProjectTint
    @State private var folder: String
    @State private var wakes: Bool
    @State private var browsing = false
    #if os(macOS)
    @State private var broadAsk: MacBroadFolderAsk?
    #endif

    private var projects: ProjectsModel { .shared }
    private var card: String { project.id + ".settings" }
    /// The computer the project works on, when it would refuse the folder in the field.
    private var refusingPeer: WorkspacePeerSummary? {
        guard let id = project.workspace?.peerId, let peer = projects.app.workspacePeers.first(where: { $0.peerId == id && $0.online }) else { return nil }
        #if os(macOS)
        if id == MacLocalWorkspaceController.shared.config.peerId { return nil }
        #endif
        return peer.permits(folder) ? nil : peer
    }
    private var changed: Bool {
        name.trimmed != project.name || tint != project.tint || folder != project.cwd || wakes != project.wakes.enabled
    }

    init(project: Project, done: @escaping () -> Void) {
        self.project = project
        self.done = done
        _name = State(initialValue: project.name)
        _tint = State(initialValue: project.tint)
        _folder = State(initialValue: project.cwd)
        _wakes = State(initialValue: project.wakes.enabled)
    }

    var body: some View {
        NewProjectSheet(title: "Project Settings", confirm: "Save", width: 480, height: 440, ready: changed && !name.trimmed.isEmpty && !projects.isStale,
                        busy: projects.busy.contains(card), cancel: done, action: { save() }) {
            form
        }
        #if os(macOS)
        .asksForBroadFolder($broadAsk)
        #endif
        .onDisappear { projects.cardErrors[card] = nil }
    }

    private var form: some View {
        Form {
            if projects.cardErrors[card] != nil { Section { ProjectCallError(card: card) } }
            Section {
                TextField("Name", text: $name, prompt: Text("e.g. Combat and balance"))
                LabeledContent("Color") { NewProjectTints(tint: $tint) }
            }
            Section {
                if let ws = project.workspace {
                    let online = projects.app.workspacePeers.contains { $0.peerId == ws.peerId && $0.online }
                    LabeledContent("workspace.location") {
                        HStack(spacing: 6) {
                            Circle().fill(online ? Theme.success : Theme.attention).frame(width: 7, height: 7)
                            Image(systemName: "desktopcomputer").font(.caption).foregroundStyle(Theme.accent)
                            Text(verbatim: ws.peerName ?? ws.peerId).foregroundStyle(Theme.textPrimary)
                        }
                    }
                    TextField("Folder", text: $folder)
                        .font(.system(.body, design: .monospaced))
                        #if os(iOS)
                        .textInputAutocapitalization(.never).autocorrectionDisabled()
                        #endif
                } else {
                    NewProjectFolderRow(agent: project.agent, folder: folder, fallback: "Agent's home folder", browsing: $browsing)
                }
            } footer: {
                VStack(alignment: .leading, spacing: 6) {
                    if let peer = refusingPeer {
                        Text(verbatim: peer.notPermittedHint).foregroundStyle(Theme.attention)
                    }
                    Text("Applies to tasks started from now on")
                }
            }
            Section {
                Toggle("Tell the coordinator when tasks change", isOn: $wakes)
            } footer: {
                Text("After \(project.wakes.limit) updates in a row it waits for you.")
            }
        }
        .formStyle(.grouped)
        #if os(macOS)
        .scrollContentBackground(.hidden)
        #endif
        .projectFolderBrowser($browsing, from: folder, agent: project.agent) { folder = $0 }
    }

    /// Only what was changed is sent, so a change from another device meanwhile stays.
    /// `agreed`: to agents in the home folder or on a whole volume of this Mac.
    private func save(agreed: Bool = false) {
        #if os(macOS)
        let local = MacLocalWorkspaceController.shared
        if folder != project.cwd, !folder.trimmed.isEmpty, project.workspace?.peerId == local.config.peerId {
            guard agreed || !local.needsConsent(folder) else {
                broadAsk = MacBroadFolderAsk(folder: folder.trimmed) { save(agreed: true) }
                return
            }
            local.rememberPicked(folder, agreed: agreed)
        }
        #endif
        Task {
            await projects.perform(card) {
                try await projects.update(project.id, name: name.trimmed == project.name ? nil : name, tint: tint == project.tint ? nil : tint,
                                          folder: folder == project.cwd ? nil : folder, wakes: wakes == project.wakes.enabled ? nil : wakes)
                done()
            }
        }
    }
}

/// Projects that were put away: rows for a ScrollView, newest first.
struct ArchivedProjectsList: View {
    private var projects: ProjectsModel { .shared }

    var body: some View {
        VStack(spacing: 8) {
            ForEach(projects.board.archived) { p in
                ArchivedProjectRow(project: p).transition(Motion.reveal)
            }
        }
        .animation(Motion.layout, value: projects.board.archived.map(\.id))
    }
}

private struct ArchivedProjectRow: View {
    let project: ArchivedProject

    private var projects: ProjectsModel { .shared }

    #if os(iOS)
    private static let title = Font.body.weight(.semibold)
    #else
    private static let title = Theme.MacFont.trayTitle
    #endif

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 12) {
                ProjectTintTile(tint: project.tint, name: project.name).saturation(0.4).opacity(0.7)
                VStack(alignment: .leading, spacing: 3) {
                    Text(verbatim: project.name).font(Self.title).foregroundStyle(Theme.textSecondary).lineLimit(2)
                    HStack(spacing: 5) {
                        AgentIcon(agent: project.agent, size: 12)
                        Text("\(project.tasks) tasks · archived \(Date(ms: project.archivedAt).formatted(date: .abbreviated, time: .omitted))").lineLimit(2)
                    }
                    .font(ProjectReportFont.caption)
                    .foregroundStyle(Theme.textTertiary)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .accessibilityElement(children: .combine)
                restore
            }
            ProjectCallError(card: project.id)
        }
        .projectCard()
    }

    @ViewBuilder private var restore: some View {
        if projects.busy.contains(project.id) {
            ActivitySpinner(size: 18)
        } else {
            Button("Restore") { Task { await projects.perform(project.id) { try await projects.restore(project.id) } } }
                .buttonStyle(.glass)
                #if os(macOS)
                .controlSize(.small)
                #endif
                .disabled(projects.isStale)
                .accessibilityLabel(Text("Restore \(project.name)"))
        }
    }
}
