import Foundation

/// What the sidebar lists, in the order it is read and walked with ↑ / ↓. Pure, so that the rules that matter (the agent
/// filter hides neither a request nor a running conversation, every row can be reached) are tested without a window.
struct MacSidebarOutline {
    /// A working folder: a parent row, with its conversations one level below.
    struct Folder: Identifiable {
        let id: String
        let title: String
        let isGeneral: Bool
        /// Where a new conversation in it starts.
        let agent: String
        let path: String
        /// Non-nil when this folder belongs to a connected desktop peer's local workspace.
        let workspace: SessionWorkspaceRef?
        fileprivate(set) var items: [SessionSummary]
        fileprivate(set) var isOpen = false
        /// The rows listed while it is open; `hidden` more wait behind "Show all".
        fileprivate(set) var shown: [SessionSummary] = []
        var hidden: Int { items.count - shown.count }
    }

    struct FolderName: Equatable {
        var id: String
        var title: String
        var isGeneral = false
    }

    /// A row that can be selected.
    enum Row: Hashable {
        case home, team, usage, projects
        case needsYou(String)
        case thread(String)
        case project(String)
        case working(String)
        case conversation(folder: String, id: String)
    }

    /// Conversations a folder lists before "Show all"; two more are shown rather than hidden behind a row.
    static let cap = 5

    /// Conversations that wait for an approval, then those at work: of every agent, whatever the filter says.
    private(set) var needsYou: [SessionSummary] = []
    private(set) var working: [SessionSummary] = []
    /// Everything else by folder, narrowed to the filter's agent.
    private(set) var folders: [Folder] = []
    /// The filter left no conversation, though there are some of other agents.
    private(set) var filterIsEmpty = false

    var isEmpty: Bool { needsYou.isEmpty && working.isEmpty && folders.isEmpty }

    init(
        sessions: [SessionSummary],
        query: String = "",
        agent: String? = nil,
        open: Set<String> = [],
        uncapped: Set<String> = [],
        isHidden: (SessionSummary) -> Bool = { _ in false },
        folder: (SessionSummary) -> FolderName
    ) {
        let q = query.trimmingCharacters(in: .whitespaces)
        var index: [String: Int] = [:]
        var filtered = 0
        for s in sessions where !isHidden(s) {
            if !q.isEmpty, !s.displayTitle.localizedCaseInsensitiveContains(q), !s.cwd.localizedCaseInsensitiveContains(q) { continue }
            if s.pendingCount > 0 {
                needsYou.append(s)
            } else if s.running {
                working.append(s)
            } else if let agent, s.agent != agent {
                filtered += 1
            } else {
                let name = folder(s)
                if let i = index[name.id] {
                    folders[i].items.append(s)
                } else {
                    index[name.id] = folders.count
                    folders.append(Folder(id: name.id, title: name.title, isGeneral: name.isGeneral, agent: s.agent, path: s.cwd, workspace: s.workspace, items: [s]))
                }
            }
        }
        for i in folders.indices {
            let f = folders[i]
            // a search opens every folder and lists every match
            let whole = !q.isEmpty || f.items.count <= Self.cap + 2 || uncapped.contains(f.id)
            folders[i].isOpen = !q.isEmpty || open.contains(f.id)
            folders[i].shown = whole ? f.items : Array(f.items.prefix(Self.cap))
        }
        filterIsEmpty = folders.isEmpty && filtered > 0
    }

    /// Every selectable row from top to bottom, as the sidebar draws them.
    func rows(threads: [String] = [], projects: [String] = []) -> [Row] {
        var rows: [Row] = [.home, .team, .usage]
        rows += needsYou.map { .needsYou($0.id) }
        rows += threads.map { .thread($0) }
        rows.append(.projects)
        rows += projects.map { .project($0) }
        rows += working.map { .working($0.id) }
        for f in folders where f.isOpen {
            rows += f.shown.map { .conversation(folder: f.id, id: $0.id) }
        }
        return rows
    }

    /// The row `step` away from the one that shows `selection`. It stops at the ends, and starts at the top when the
    /// selection is not listed (its folder was folded).
    @MainActor static func neighbour(of selection: String?, step: Int, in rows: [Row]) -> Row? {
        guard let i = rows.firstIndex(where: { $0.tag == selection }) else { return rows.first }
        return rows[min(max(i + step, 0), rows.count - 1)]
    }
}

extension MacSidebarOutline.Row {
    /// The navigation's selection that this row stands for (nil: Home).
    @MainActor var tag: String? {
        switch self {
        case .home: nil
        case .team: MacNavigation.teamTag
        case .usage: MacNavigation.usageTag
        case .projects: MacNavigation.projectsTag
        case .thread(let id): MacNavigation.threadTag(id)
        case .project(let id): MacNavigation.projectTag(id)
        case .needsYou(let id), .working(let id), .conversation(_, let id): id
        }
    }
}
