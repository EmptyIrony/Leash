import AppKit
import OSLog
import SwiftUI

/// Files an agent mentions, in Finder. An agent in a container (Claude Code) names them by the container's paths: only
/// the folders it shares with this Mac exist here, under another name.
@MainActor
enum MacFinder {
    /// The container's folders and the folders of this Mac mounted there ("~" is the user's home).
    private static let mounts: [(container: String, mac: String)] = [
        ("/config/workspace", "~/workspace"),
        ("/config/Downloads", "~/Downloads"),
    ]

    private static let log = Logger(subsystem: "Leash", category: "Finder")

    /// The user's real home: the app is sandboxed, so NSHomeDirectory() and "~" are its own container.
    private static let home: String? = {
        guard let pw = getpwuid(getuid()), let dir = pw.pointee.pw_dir else { return nil }
        return String(cString: dir)
    }()

    /// Where a path the agent wrote is on this Mac, or nil when it can't be (a folder the container doesn't share, a
    /// relative path with no conversation folder known). "~" is the agent's home, a relative path is taken from the
    /// conversation's folder, and a ":42" line suffix is dropped. Whether the file exists is not checked: the sandbox
    /// keeps the app from looking.
    static func localPath(_ raw: String, agent: String? = nil, sessionId: String?) -> String? {
        guard let home else { return nil }
        let model = AppModel.shared
        let store = sessionId.flatMap { model.existingStore($0) }
        let summary = sessionId.flatMap { sid in model.sessions.first(where: { $0.id == sid }) }
        var agentHome = home
        if let id = agent ?? store?.agent ?? summary?.agent, let h = model.agent(id)?.home, !h.isEmpty { agentHome = h }

        var p = raw
        if let r = p.range(of: ":\\d+$", options: .regularExpression) { p = String(p[..<r.lowerBound]) }
        if p == "~" || p.hasPrefix("~/") {
            p = agentHome + p.dropFirst()
        } else if !p.hasPrefix("/") {
            guard let cwd = store?.cwd ?? summary?.cwd, !cwd.isEmpty else { return nil }
            p = (cwd as NSString).appendingPathComponent(p)
        }
        p = (p as NSString).standardizingPath

        // last, on the absolute path: the home and the conversation's folder are the container's too
        for m in mounts where isInside(p, m.container) {
            return home + m.mac.dropFirst() + p.dropFirst(m.container.count)
        }
        // the agent lives elsewhere: its /tmp is not this Mac's
        return isInside(agentHome, home) || isInside(p, home) ? p : nil
    }

    /// The file selected in a Finder window; a beep when it isn't there or Leash may not reach it.
    static func reveal(_ path: String) {
        if !NSWorkspace.shared.selectFile(path, inFileViewerRootedAtPath: "") {
            log.info("Finder could not show \(path, privacy: .private)")
            NSSound.beep()
        }
    }

    /// The folder itself or something in it (not "/config/workspace2" for "/config/workspace").
    private static func isInside(_ path: String, _ dir: String) -> Bool { path == dir || path.hasPrefix(dir + "/") }
}

/// Show in Finder, for the context menu of a file the agent mentions; nothing when the file can't be on this Mac.
struct ShowInFinderButton: View {
    let path: String
    let agent: String
    let sessionId: String?

    var body: some View {
        if let local = MacFinder.localPath(path, agent: agent, sessionId: sessionId) {
            Button { MacFinder.reveal(local) } label: { Label("Show in Finder", systemImage: "folder") }
        }
    }
}

/// The right-click menu of a path shown on its own (a diff's header, a file a tool read): see `fileMenu`.
struct MacFileMenu: ViewModifier {
    let path: String?
    @Environment(\.embedAgent) private var agent
    @Environment(\.transcriptSession) private var session

    func body(content: Content) -> some View {
        content.contextMenu {
            if let path {
                ShowInFinderButton(path: path, agent: agent, sessionId: session)
                Button { Platform.copy(path) } label: { Label("Copy Path", systemImage: "doc.on.doc") }
            }
        }
    }
}
