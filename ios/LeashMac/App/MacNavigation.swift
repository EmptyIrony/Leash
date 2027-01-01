import Observation
import SwiftUI

/// Which tab the Team workspace shows.
enum TeamTab: String, Hashable, CaseIterable {
    case board, schedules, done
}

/// Where the Workspace Inspector / Split Deck docks: automatically Bottom on portrait screens and Right on landscape.
enum MacInspectorPlacement: String, CaseIterable, Hashable {
    case auto
    case bottom
    case trailing
}

enum MacSplitPane: String, Hashable {
    case primary
    case split
}

/// What the window shows, shared with the menu bar's commands, with browser-style Back / Forward history.
@Observable
@MainActor
final class MacNavigation {
    /// The sidebar selection: Projects (`projectsTag`), a project (`projectTag(id)`), Team (`teamTag`), a Team thread
    /// (`threadTag(id)`), a conversation (`sessionId`), or nil for the launchpad. A paired Mac opens on Projects.
    var selection: String? = AppModel.shared.isConfigured ? MacNavigation.projectsTag : nil {
        didSet {
            if !Self.isConversation(selection) { focusedPane = .primary }
            // what was pushed belongs to the page it was pushed on (the Team area stays one page)
            if selection != oldValue, !(Self.isTeamArea(oldValue) && Self.isTeamArea(selection)) { projects.path = NavigationPath() }
            projects.show(Self.projectID(from: selection))
            pruneInspectorTarget()
            guard !navigatingHistory, selection != oldValue else { return }
            if let oldValue {
                backStack.append(oldValue)
                if backStack.count > 40 { backStack.removeFirst() }
                forwardStack.removeAll()
            }
        }
    }
    /// What the main window's Projects pages show; its `path` is the detail column's, whatever is selected.
    let projects = MacProjectsState(isMain: true)
    /// The same for the separate Projects window.
    let projectsWindow = MacProjectsState(isMain: false)
    var showNew = false
    /// Spotlight-style Quick Switcher & Command Bar (⌘K).
    var showQuickSwitcher = false
    /// Global Quota & Capacity sheet (⌘⇧Q).
    var showQuota = false
    /// Holographic Daily Debrief Receipt sheet (⌘⇧D).
    var showDailyReceipt = false
    /// Multi-Brain Parallel Race sheet (⌘⇧E).
    var showParallelRace = false
    var parallelRacePrompt = ""
    var parallelRaceWorkspace = "~"
    /// Incremented to replay the cold-boot Orbit Ignition sequence.
    var ignitionReplayTick = 0
    /// Native macOS Workspace Inspector / Split Deck (⌘⌥I): closed by default for maximum reading space.
    var showInspector = false {
        didSet {
            if !showInspector { focusedPane = .primary }
            pruneInspectorTarget()
        }
    }
    var inspectorTab: MacInspectorTab = .changes {
        didSet { if inspectorTab != .split { focusedPane = .primary } }
    }
    var inspectorTarget: MacInspectorTarget?
    /// Preferred Inspector placement (Auto adapts live to portrait vs landscape window geometry).
    var inspectorPlacement: MacInspectorPlacement = {
        let raw = UserDefaults.standard.string(forKey: "macInspectorPlacement") ?? "auto"
        return MacInspectorPlacement(rawValue: raw) ?? .auto
    }() {
        didSet { UserDefaults.standard.set(inspectorPlacement.rawValue, forKey: "macInspectorPlacement") }
    }
    /// Live window dimensions reported by MacRootView to drive automatic portrait/landscape layout.
    var windowSize: CGSize = CGSize(width: 1100, height: 860)
    /// Height ratio of the Bottom Split Deck (persisted, default golden ~42%).
    var bottomSplitRatio: CGFloat = {
        let v = UserDefaults.standard.double(forKey: "macBottomSplitRatio")
        return v > 0.2 ? CGFloat(v) : 0.42
    }() {
        didSet { UserDefaults.standard.set(Double(bottomSplitRatio), forKey: "macBottomSplitRatio") }
    }
    /// Optional second conversation pinned inside the Split tab (nil = auto-pick second session).
    var splitSessionId: String? {
        didSet { pruneInspectorTarget() }
    }
    /// Which split pane currently owns sidebar conversation clicks when Dual Split is active.
    var focusedPane: MacSplitPane = .primary
    @ObservationIgnored private var updatingSplitPair = false

    /// True when two live conversations are currently displayed side-by-side / top-and-bottom.
    var isSplitActive: Bool {
        showInspector && inspectorTab == .split && Self.isConversation(selection)
    }

    /// True while `sessionId` is shown in this window (primary conversation, or the split conversation while the panel is open).
    func containsInWindow(_ sessionId: String) -> Bool {
        guard Self.isConversation(selection) else { return false }
        if selection == sessionId { return true }
        if showInspector, splitSessionId == sessionId { return true }
        return false
    }

    /// Returns `inspectorTarget` only while its conversation is shown in this window (primary, or split while the panel is open).
    func activeInspectorTarget(primary primarySessionId: String) -> MacInspectorTarget? {
        guard let target = inspectorTarget else { return nil }
        guard target.sessionId == primarySessionId || (showInspector && splitSessionId == target.sessionId) else {
            return nil
        }
        return target
    }

    private func pruneInspectorTarget() {
        guard !updatingSplitPair, let target = inspectorTarget else { return }
        if !containsInWindow(target.sessionId) {
            inspectorTarget = nil
        }
    }

    /// Swaps the primary conversation and the split conversation (「对调」), preserving any inspected target
    /// that belongs to either conversation.
    func swapSplit(with nextPrimary: String? = nil, selectPrimary: ((String) -> Void)? = nil) {
        guard Self.isConversation(selection), let oldPrimary = selection else { return }
        guard let next = nextPrimary ?? splitSessionId, next != oldPrimary else { return }
        updatingSplitPair = true
        splitSessionId = oldPrimary
        if let selectPrimary {
            selectPrimary(next)
        } else {
            selection = next
        }
        updatingSplitPair = false
        pruneInspectorTarget()
    }

    func focusPane(_ pane: MacSplitPane) {
        let resolved: MacSplitPane = isSplitActive ? pane : .primary
        if focusedPane != resolved { focusedPane = resolved }
    }

    /// Open a conversation into whichever split pane is currently focused (swapping cleanly if already in the other pane).
    func openConversation(_ sessionId: String, fallbackSplitId: String? = nil) {
        guard isSplitActive else {
            focusedPane = .primary
            selection = sessionId
            return
        }
        let currentSplit = splitSessionId ?? fallbackSplitId
        if focusedPane == .split {
            if sessionId == selection {
                if let prevSplit = currentSplit, prevSplit != sessionId {
                    swapSplit(with: prevSplit)
                } else {
                    focusedPane = .primary
                }
            } else {
                splitSessionId = sessionId
            }
        } else {
            if sessionId == currentSplit, let prevPrimary = selection, prevPrimary != sessionId {
                swapSplit(with: sessionId)
            } else {
                selection = sessionId
            }
        }
    }
    /// Incremented by ⌘⇧M to toggle live Voice Input in whichever composer is currently visible.
    var voiceToggleTick = 0
    /// File > New Thread… / New Schedule…: the Team view opens that sheet.
    var teamNew: TeamNewRequest?
    /// Active tab inside Team workspace.
    var teamTab: TeamTab = .board

    /// True when the window is tall/portrait or narrow enough that a top/bottom vertical split reads dramatically better.
    var isPortraitLayout: Bool {
        windowSize.height > windowSize.width * 1.02 || windowSize.width < 1020
    }

    /// Resolved placement honoring user preference or adapting automatically to portrait vs landscape.
    var effectiveInspectorPlacement: MacInspectorPlacement {
        switch inspectorPlacement {
        case .auto: return isPortraitLayout ? .bottom : .trailing
        case .bottom: return .bottom
        case .trailing: return .trailing
        }
    }

    func toggleInspectorDockPosition() {
        let next: MacInspectorPlacement = (effectiveInspectorPlacement == .bottom) ? .trailing : .bottom
        withAnimation(Motion.layout) {
            inspectorPlacement = next
            showInspector = true
        }
    }

    func openSplitView(sessionId: String? = nil) {
        if let sessionId { splitSessionId = sessionId }
        withAnimation(Motion.layout) {
            inspectorTab = .split
            showInspector = true
            focusedPane = .split
        }
    }

    private var backStack: [String] = []
    private var forwardStack: [String] = []
    @ObservationIgnored private var navigatingHistory = false

    static let teamTag = "leash.team"
    static let usageTag = "leash.usage"
    static let threadTagPrefix = "leash.thread:"
    static let projectsTag = "leash.projects"
    static let projectTagPrefix = "leash.project:"

    static func isTeam(_ selection: String?) -> Bool { selection == teamTag }
    static func isUsage(_ selection: String?) -> Bool { selection == usageTag }
    static func threadTag(_ id: String) -> String { threadTagPrefix + id }
    static func threadID(from selection: String?) -> String? {
        guard let s = selection, s.hasPrefix(threadTagPrefix) else { return nil }
        return String(s.dropFirst(threadTagPrefix.count))
    }
    static func isTeamArea(_ selection: String?) -> Bool { isTeam(selection) || threadID(from: selection) != nil }

    static func isProjects(_ selection: String?) -> Bool { selection == projectsTag }
    static func projectTag(_ id: String) -> String { projectTagPrefix + id }
    static func projectID(from selection: String?) -> String? {
        guard let s = selection, s.hasPrefix(projectTagPrefix) else { return nil }
        return String(s.dropFirst(projectTagPrefix.count))
    }
    static func isProjectsArea(_ selection: String?) -> Bool { isProjects(selection) || projectID(from: selection) != nil }
    /// A conversation is selected, not one of the pages.
    static func isConversation(_ selection: String?) -> Bool {
        selection != nil && !isTeamArea(selection) && !isUsage(selection) && !isProjectsArea(selection)
    }

    var selectedThreadID: String? { Self.threadID(from: selection) }
    var canGoBack: Bool { !projects.path.isEmpty || !backStack.isEmpty }
    var canGoForward: Bool { !forwardStack.isEmpty }

    func select(_ target: String?) {
        selection = target
    }

    /// ⌘[: out of a pushed page (a report, a subagent) first, then to what was selected before.
    func goBack() {
        if !projects.path.isEmpty {
            projects.path.removeLast()
            return
        }
        guard let prev = backStack.popLast() else { return }
        if let cur = selection { forwardStack.append(cur) }
        navigatingHistory = true
        selection = prev
        navigatingHistory = false
    }

    func goForward() {
        guard let next = forwardStack.popLast() else { return }
        if let cur = selection { backStack.append(cur) }
        navigatingHistory = true
        selection = next
        navigatingHistory = false
    }

    func openTeam(tab: TeamTab = .board) {
        teamTab = tab
        if !Self.isTeamArea(selection) || tab != .board {
            selection = Self.teamTag
        }
    }

    func openUsage() {
        selection = Self.usageTag
    }

    func openProjects() {
        selection = Self.projectsTag
    }

    func openProject(_ id: String, task: String? = nil) {
        selection = Self.projectTag(id)
        if let task { projects.openTask(task) }
    }

    /// The open project is gone: all projects instead, and Back does not lead to it any more.
    func closeProject(_ id: String) {
        let tag = Self.projectTag(id)
        backStack.removeAll { $0 == tag }
        forwardStack.removeAll { $0 == tag }
        if backStack.last == Self.projectsTag { backStack.removeLast() }
        guard selection == tag else { return }
        navigatingHistory = true
        selection = Self.projectsTag
        navigatingHistory = false
    }

    /// The project (at the task) this conversation belongs to, else the conversation itself.
    func openOwner(ofSession sid: String) {
        if let owner = ProjectsModel.shared.owner(ofSession: sid) {
            openProject(owner.project.id, task: owner.task?.id)
            if owner.task == nil { projects.openCoordinator() }
        } else {
            selection = sid
        }
    }

    func openThread(_ id: String) {
        if teamTab == .schedules { teamTab = .board }
        selection = Self.threadTag(id)
    }

    func closeThread() {
        if Self.threadID(from: selection) != nil {
            selection = Self.teamTag
        }
    }

    func inspectFile(_ path: String, sessionId: String) {
        inspectorTarget = .file(path, sessionId: sessionId)
        if inspectorTab == .split { inspectorTab = .files }
        withAnimation(Motion.layout) { showInspector = true }
    }

    func inspectChanges(_ changes: TurnChanges, sessionId: String) {
        inspectorTarget = .changes(changes, sessionId: sessionId)
        inspectorTab = .changes
        withAnimation(Motion.layout) { showInspector = true }
    }

    func clearInspectorTarget() {
        inspectorTarget = nil
    }

    @ObservationIgnored private var lastJump: String?

    /// ⇧⌘U walks everything that waits on the user, one press each: what projects wait for (the longest first), other
    /// conversations' requests, and Team's approvals.
    func jumpToNextPending(in model: AppModel) {
        let waits = ProjectsModel.shared.waiting
        let covered = Set(waits.compactMap { $0.request?.key })
        var stops: [(id: String, go: () -> Void)] = waits.map { item in
            (item.id, { [self] in
                openProject(item.project.id, task: item.task?.id)
                if item.task == nil { projects.openCoordinator() }
            })
        }
        for r in model.pending.values.sorted(by: { $0.key < $1.key }) where !covered.contains(r.key) {
            if let sid = r.sessionId { stops.append((r.key, { [self] in selection = sid })) }
        }
        for t in TeamModel.shared.board.open where t.approval != nil {
            stops.append((t.id, { [self] in openThread(t.id) }))
        }
        guard !stops.isEmpty else {
            MacToastCenter.shared.show(String(localized: "All caught up — no pending approvals"), systemImage: "checkmark.circle.fill", tint: Theme.success)
            return
        }
        let last = stops.firstIndex { $0.id == lastJump }
        let next = stops[last.map { ($0 + 1) % stops.count } ?? 0]
        lastJump = next.id
        next.go()
    }
}

enum TeamNewRequest: Hashable { case thread, schedule }
