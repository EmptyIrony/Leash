import AppKit
import Observation
import QuartzCore
import SwiftUI

/// Broadcasts live bridge events (new task ids in a live `projects` push; live `ProjectNoteKind.events` arrivals in a
/// coordinator conversation) to open Mac project workspaces. Never fires on initial load, reconnect, restore, or scroll.
@MainActor
final class MacProjectThreadEvents {
    static let shared = MacProjectThreadEvents()

    private struct WeakListener {
        weak var coordinator: MacProjectThreadCoordinator?
    }

    private var listeners: [WeakListener] = []
    var activeCoordinators: [MacProjectThreadCoordinator] { listeners.compactMap(\.coordinator) }

    func register(_ coordinator: MacProjectThreadCoordinator) {
        listeners.removeAll { $0.coordinator == nil || $0.coordinator === coordinator }
        listeners.append(WeakListener(coordinator: coordinator))
    }

    func unregister(_ coordinator: MacProjectThreadCoordinator) {
        listeners.removeAll { $0.coordinator == nil || $0.coordinator === coordinator }
    }

    func emitBoardAdded(projectId: String, taskIds: [String], project: Project) {
        guard !taskIds.isEmpty else { return }
        prune()
        for box in listeners {
            box.coordinator?.handleLiveBoardTasks(projectId: projectId, taskIds: taskIds, project: project)
        }
    }

    func emitReturn(sessionId: String, messageId: UUID, events: [ProjectEvent]) {
        guard !events.isEmpty else { return }
        prune()
        for box in listeners {
            box.coordinator?.handleLiveReturn(sessionId: sessionId, messageId: messageId, events: events)
        }
    }

    private func prune() {
        listeners.removeAll { $0.coordinator == nil }
    }
}

/// Bridge from `MacTranscriptList` (`NSTableView`) into `MacProjectThreadCoordinator` for exact `rect(ofRow:)`
/// coordinates and user-scroll interruption. Zero overhead outside Mac project pages.
@MainActor
final class MacTranscriptThreadProbe {
    weak var transcript: MacTranscriptCoordinator?
    var onRowsUpdated: (() -> Void)?
    var onUserScroll: (() -> Void)?

    /// Settled landing edge of a `ProjectNoteRow` (`任务动态` card) in `hostView`'s flipped coordinate space.
    /// Accounts for an in-flight display-link end-follow glide so the thread targets where the card lands.
    func cardLandingPoint(for messageId: UUID, in hostView: NSView, portrait: Bool, sideMargin: CGFloat) -> CGPoint? {
        guard let c = transcript,
              let table = c.tableView,
              let scroll = c.scrollView,
              let row = c.indexOf[AnyHashable(ChatView.TranscriptRow.ID.item(messageId))],
              row < c.ids.count else { return nil }
        let rowRect = table.rect(ofRow: row)
        guard rowRect.height > 1, rowRect.width > 1 else { return nil }

        let clip = scroll.contentView.bounds
        let settledOriginY = c.pinned ? c.endY : clip.origin.y
        let scrollShiftY = settledOriginY - clip.origin.y
        let settledVisibleTop = settledOriginY + scroll.contentInsets.top
        let settledVisibleBottom = settledOriginY + clip.height - scroll.contentInsets.bottom
        guard rowRect.maxY > settledVisibleTop, rowRect.minY < settledVisibleBottom else { return nil }

        let colW = min(rowRect.width, Theme.readingWidth)
        let colMinX = rowRect.minX + (rowRect.width - colW) * 0.5 + sideMargin
        let colMaxX = colMinX + colW - sideMargin * 2
        let isFirst = (row == 0) || (row == 1 && c.ids.first == c.loaderRowID)
        let cardTop = rowRect.minY + (isFirst ? 0 : 12)

        let rawPoint = portrait
            ? NSPoint(x: colMinX + 20, y: cardTop + 1)
            : NSPoint(x: colMaxX + 1, y: cardTop + 21)
        let settledInTable = NSPoint(x: rawPoint.x, y: rawPoint.y - scrollShiftY)
        let converted = hostView.convert(settledInTable, from: table)
        guard hostView.bounds.insetBy(dx: -8, dy: -8).contains(converted) else { return nil }
        return converted
    }

    /// Fallback outgoing origin when the live telemetry capsule is absent: the live 「思考中」 / activity row.
    func thinkingOrigin(in hostView: NSView, portrait: Bool, sideMargin: CGFloat, liveRowIDs: Set<AnyHashable>) -> CGPoint? {
        guard let c = transcript,
              let table = c.tableView,
              let scroll = c.scrollView else { return nil }
        guard let row = c.ids.lastIndex(where: { liveRowIDs.contains($0) }) else { return nil }
        let rowRect = table.rect(ofRow: row)
        guard rowRect.height > 1, rowRect.intersects(table.visibleRect) else { return nil }
        let clip = scroll.contentView.bounds
        let visibleTop = clip.origin.y + scroll.contentInsets.top
        let visibleBottom = clip.origin.y + clip.height - scroll.contentInsets.bottom
        guard rowRect.maxY > visibleTop, rowRect.minY < visibleBottom else { return nil }

        let colW = min(rowRect.width, Theme.readingWidth)
        let colMinX = rowRect.minX + (rowRect.width - colW) * 0.5 + sideMargin
        let ptInTable = portrait
            ? NSPoint(x: colMinX + 54, y: rowRect.minY + 4)
            : NSPoint(x: colMinX + 92, y: rowRect.midY)
        let converted = hostView.convert(ptInTable, from: table)
        guard hostView.bounds.insetBy(dx: -8, dy: -8).contains(converted) else { return nil }
        return converted
    }
}

/// Coordinates Variant A thread flights and row/card entrance staging for one open `MacProjectWorkspace`.
/// All geometry caches and active layer references are `@ObservationIgnored` so rest, scrolling, and streaming incur
/// zero SwiftUI view invalidations. Launch and Reduce Motion helpers live in `MacProjectThreadCoordinator+Flights.swift`.
@Observable
@MainActor
final class MacProjectThreadCoordinator {
    struct Context: Equatable {
        var projectId: String = ""
        var coordinatorSessionId: String? = nil
        var isOpen: Bool = false
        var isWindowVisible: Bool = true
        var layoutKind: MacProjectLayout.Kind = .side
        var paneMode: MacProjectsState.PaneMode = .split
        var tab: MacProjectsState.Tab = .tasks
        var taskId: String? = nil
        var transcriptPinned: Bool = true
        var reduceMotion: Bool = false
        var stageSize: CGSize = .zero
        var isDraggingDivider: Bool = false
        var sideMargin: CGFloat = 24
        var liveRowIDs: Set<AnyHashable> = []

        var isPortrait: Bool { layoutKind == .stacked }

        var canPlay: Bool {
            isOpen
                && isWindowVisible
                && (layoutKind == .side || (layoutKind == .stacked && paneMode == .split))
                && tab == .tasks
                && taskId == nil
                && transcriptPinned
                && !isDraggingDivider
        }
    }

    struct RowGeometry: Equatable {
        var slotFrame: CGRect
        var naturalHeight: CGFloat
        var iconOffset: CGPoint
    }

    struct TaskEntrance: Equatable {
        var gapOpen: Bool
        var landed: Bool
        var reduceMotion: Bool
        var agent: String
    }

    struct CardEntrance: Equatable {
        var landed: Bool
        var portrait: Bool
        var reduceMotion: Bool
    }

    struct TaskDeparture: Equatable {
        let id: UUID
        let agent: String
        let reduceMotion: Bool
    }

    struct CapsuleTintPulse: Equatable {
        let id: UUID
        let agent: String
    }

    struct PendingOutgoing {
        let items: [(id: String, agent: String)]
        let portrait: Bool
        let createdAt: CFTimeInterval
    }

    struct PendingReturn {
        let messageId: UUID
        let items: [(taskId: String, event: ProjectEvent, task: ProjectTask?, origin: CGPoint)]
        let portrait: Bool
        let createdAt: CFTimeInterval
    }

    // Observable only while a flight/entrance is in progress (empty at rest).
    var stagedTasks: [String: TaskEntrance] = [:]
    var stagedCards: [UUID: CardEntrance] = [:]
    var departingTasks: [String: TaskDeparture] = [:]
    var capsuleTint: CapsuleTintPulse?

    // Non-observable caches & handles (zero SwiftUI work on geometry/scroll updates).
    @ObservationIgnored private(set) var context = Context()
    @ObservationIgnored weak var hostView: MacProjectThreadHostView?
    @ObservationIgnored var rowGeometries: [String: RowGeometry] = [:]
    @ObservationIgnored var capsuleFrames: [String: CGRect] = [:]
    @ObservationIgnored var paneViewport: CGRect = .zero
    @ObservationIgnored var currentProject: Project?
    @ObservationIgnored let transcriptProbe = MacTranscriptThreadProbe()

    @ObservationIgnored var pendingOutgoing: PendingOutgoing?
    @ObservationIgnored var pendingReturn: PendingReturn?
    @ObservationIgnored var scheduledTasks: [Task<Void, Never>] = []
    @ObservationIgnored var hardTimeoutSeconds: Double = MacProjectThreadSpec.Entrance.hardTimeout
    @ObservationIgnored var anchorWaitSeconds: Double = MacProjectThreadSpec.Entrance.anchorWaitLimit

    /// Test hook: fired whenever a flight launches on the host layer.
    @ObservationIgnored var onFlightLaunched: ((MacProjectThreadFlight, Color, CFTimeInterval) -> Void)?
    /// Test hook: intercepts scheduled callbacks onto a deterministic virtual clock for controlled-clock rendering.
    @ObservationIgnored var testScheduler: ((Double, @escaping @MainActor () -> Void) -> Void)?
    /// Test hook: provides current time in seconds for budget calculation during controlled-clock rendering.
    @ObservationIgnored var testClock: (() -> CFTimeInterval)?

    init() {
        transcriptProbe.onRowsUpdated = { [weak self] in
            self?.tryLaunchPendingReturn()
        }
        transcriptProbe.onUserScroll = { [weak self] in
            self?.interrupt()
        }
    }

    var isBusy: Bool {
        !stagedTasks.isEmpty || !stagedCards.isEmpty || !departingTasks.isEmpty
            || capsuleTint != nil || pendingOutgoing != nil || pendingReturn != nil
            || (hostView?.activeFlightCount ?? 0) > 0
    }

    func taskEntrance(for taskId: String) -> TaskEntrance? { stagedTasks[taskId] }
    func cardEntrance(for messageId: UUID) -> CardEntrance? { stagedCards[messageId] }
    func taskDeparture(for taskId: String) -> TaskDeparture? { departingTasks[taskId] }
    func isTaskStaged(_ taskId: String?) -> Bool { taskId.map { stagedTasks[$0] != nil } ?? false }

    func attach(hostView: MacProjectThreadHostView) {
        self.hostView = hostView
    }

    func startListening() {
        MacProjectThreadEvents.shared.register(self)
    }

    func stopListening() {
        MacProjectThreadEvents.shared.unregister(self)
        interrupt()
    }

    func updateProject(_ project: Project) {
        currentProject = project
    }

    func updateContext(_ next: Context) {
        let prev = context
        context = next
        let switchedProject = prev.projectId != next.projectId
        let switchedSession = prev.coordinatorSessionId != next.coordinatorSessionId
        let switchedLayout = prev.layoutKind != next.layoutKind
        let resized = prev.stageSize != .zero
            && next.stageSize != .zero
            && (abs(prev.stageSize.width - next.stageSize.width) > 2 || abs(prev.stageSize.height - next.stageSize.height) > 2)
        // Do NOT clear `capsuleFrames` (keyed by sessionId) or `rowGeometries` (keyed by taskId) here:
        // child views report their initial geometry before `MacProjectColumns.onAppear` calls `updateContext`,
        // and each view cleans up its own entry in `onDisappear`.
        if isBusy && (!next.canPlay || switchedProject || switchedSession || switchedLayout || resized) {
            interrupt()
        }
    }

    func reportPaneViewport(_ rect: CGRect) {
        paneViewport = rect
    }

    func reportCapsuleFrame(_ rect: CGRect?, for sessionId: String) {
        if let rect, rect.width > 1, rect.height > 1 {
            capsuleFrames[sessionId] = rect
        } else {
            capsuleFrames.removeValue(forKey: sessionId)
        }
    }

    func reportRowGeometry(_ geo: RowGeometry?, for taskId: String) {
        if let geo {
            rowGeometries[taskId] = geo
            if pendingOutgoing != nil {
                tryLaunchPendingOutgoing()
            }
        } else {
            rowGeometries.removeValue(forKey: taskId)
        }
    }

    /// Immediately stops every active flight, removes all `CAShapeLayer`s, and reveals any staged rows/cards at once.
    func interrupt() {
        for t in scheduledTasks { t.cancel() }
        scheduledTasks.removeAll()
        pendingOutgoing = nil
        pendingReturn = nil
        hostView?.cancelAll()
        if !stagedTasks.isEmpty { stagedTasks.removeAll() }
        if !stagedCards.isEmpty { stagedCards.removeAll() }
        if !departingTasks.isEmpty { departingTasks.removeAll() }
        if capsuleTint != nil { capsuleTint = nil }
    }
}

private struct MacProjectThreadsKey: EnvironmentKey {
    static let defaultValue: MacProjectThreadCoordinator? = nil
}

extension EnvironmentValues {
    var macProjectThreads: MacProjectThreadCoordinator? {
        get { self[MacProjectThreadsKey.self] }
        set { self[MacProjectThreadsKey.self] = newValue }
    }
}
