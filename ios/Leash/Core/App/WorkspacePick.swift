import Foundation

/// Where a form starts its conversation or project: on the bridge's computer (`id` nil) or in the local workspace of a
/// desktop. A desktop that goes offline while the form is open stays the choice and `isOffline` says so: starting on the
/// bridge's computer instead is up to the user.
struct WorkspacePick: Equatable {
    let id: String?
    let peer: WorkspacePeerSummary?

    /// `last` is what was known of the chosen computer before: one that left is no longer among `peers`.
    init(id: String?, peers: [WorkspacePeerSummary], last: WorkspacePeerSummary?) {
        self.id = id
        guard let id else { peer = nil; return }
        if let listed = peers.first(where: { $0.peerId == id }) {
            peer = listed
        } else if let last, last.peerId == id {
            peer = last.offline
        } else {
            peer = nil
        }
    }

    var isOffline: Bool { id != nil && peer?.online != true }

    /// The computers to offer: the ones online and, while it is away, the chosen one.
    func choices(from peers: [WorkspacePeerSummary]) -> [WorkspacePeerSummary] {
        var out = peers.filter { $0.online || $0.peerId == id }
        if let peer, !out.contains(where: { $0.peerId == peer.peerId }) { out.append(peer) }
        return out
    }
}

extension WorkspacePeerSummary {
    /// Whether agents may work in `folder` on this computer, as far as its announced folders tell: it lies in one of them.
    /// A task's worktree is left to that computer, which knows the repository it belongs to; so is an empty field.
    func permits(_ folder: String) -> Bool {
        let path = WorkspacePath.expandHome(folder, home: home)
        return path.isEmpty || SessionSummary.isTaskWorktreePath(path) || roots.contains { WorkspacePath.contains(path, in: $0) }
    }

    /// What a form says about a folder this computer does not permit, and where to change that.
    var notPermittedHint: String {
        String(localized: "Agents may not use this folder on \(name) yet. On that computer, start a conversation or project in it once, or add it in Settings › Local › Allowed Folders.")
    }
}

private extension WorkspacePeerSummary {
    var offline: WorkspacePeerSummary {
        WorkspacePeerSummary(peerId: peerId, name: name, platform: platform, home: home, roots: roots,
                             mcpServers: mcpServers, skills: skills, online: false)
    }
}

extension AppModel {
    /// The desktop folder a conversation works in; nil when it runs on the bridge's computer.
    func workspace(of sessionId: String?) -> SessionWorkspaceRef? {
        guard let sessionId else { return nil }
        if let session = sessions.first(where: { $0.id == sessionId }) { return session.workspace }
        return projectsBoard?.projects.first { $0.coordinator.sessionId == sessionId }?.workspace
    }

    /// A conversation's folder as the screens show it: `~` stands for the home folder of the computer it is on.
    func folderShown(_ session: SessionSummary) -> String { folderShown(session.cwd, agent: session.agent, workspace: session.workspace) }

    /// The same for an open conversation; nil while its folder is not known.
    func folderShown(_ store: ChatStore) -> String? {
        let workspace = workspace(of: store.sessionId)
        return (workspace?.root ?? store.cwd).map { folderShown($0, agent: store.agent, workspace: workspace) }
    }

    func folderShown(_ folder: String, agent: String, workspace: SessionWorkspaceRef?) -> String {
        guard let workspace else { return shortPath(folder, agent: agent) }
        // a computer that is not connected does not say where its home is, but the usual places tell
        return shortLocalPath(folder, home: workspacePeer(workspace.peerId)?.home ?? WorkspacePath.usualHome(of: folder))
    }

    func folderTitle(_ s: SessionSummary) -> (title: String, isGeneral: Bool) { folderTitle(s.cwd, agent: s.agent, onDesktop: s.isLocalWorkspace) }

    /// Section title for a working folder; the agent's home directory is "General". `onDesktop`: the folder is on another
    /// computer than the agent, whose home says nothing there.
    func folderTitle(_ folder: String, agent: String, onDesktop: Bool) -> (title: String, isGeneral: Bool) {
        let isGeneral = folder.isEmpty || (!onDesktop && folder == home(for: agent))
        return (isGeneral ? String(localized: "General") : WorkspacePath.name(folder), isGeneral)
    }

    /// The conversation to read `path` through: `sessionId` when the file lies in its desktop folder, so that the bridge
    /// asks that desktop. Nil reads on the bridge's computer, where agents keep files of their own (a widget's page, say).
    func fileSession(for path: String, in sessionId: String?) -> String? {
        guard let folder = workspace(of: sessionId)?.root, WorkspacePath.contains(path, in: folder) else { return nil }
        return sessionId
    }
}
