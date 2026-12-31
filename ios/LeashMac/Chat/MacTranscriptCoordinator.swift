import AppKit
import QuartzCore
import SwiftUI

final class MacTranscriptCoordinator: NSObject, NSTableViewDataSource, NSTableViewDelegate {
    var environment = EnvironmentValues()
    var content: (Int) -> AnyView = { _ in AnyView(EmptyView()) }
    var publishPinned: (Bool) -> Void = { _ in }
    var lastTick: Int?
    var lastLayoutVersion: Int?
    var currentLayoutVersion: Int = 0
    var lastContentVersion: Int?
    var activeRowIDs: Set<AnyHashable> = []
    var loaderRowID: AnyHashable?
    var onNearTop: (() -> Void)?
    weak var threadProbe: MacTranscriptThreadProbe?

    /// Cached per-conversation layout & scroll snapshot so switching back to a recently viewed conversation is < 1ms
    /// with zero re-measurement and exact scroll position restoration.
    struct ConversationSnapshot {
        var heights: [AnyHashable: CGFloat]
        var estimated: [AnyHashable: CGFloat]
        var estimate: CGFloat
        var measuredWidth: CGFloat
        var layoutVersion: Int
        var pinned: Bool
        var scrollY: CGFloat
        var stamp: Date
    }
    var conversationCache: [AnyHashable: ConversationSnapshot] = [:]
    var pendingRestoredScrollY: CGFloat?
    var hasWarmHeights = false

    weak var scrollView: TranscriptScrollView?
    weak var tableView: NSTableView?
    static let cellID = NSUserInterfaceItemIdentifier("transcriptRow")

    var ids: [AnyHashable] = []
    var indexOf: [AnyHashable: Int] = [:]
    /// Measured heights at `measuredWidth`, by row id.
    var heights: [AnyHashable: CGFloat] = [:]
    var measuredWidth: CGFloat = 0
    /// Row content max width: container resizes above this cap only move the centered column without changing heights.
    var maxRowWidth: CGFloat = Theme.readingWidth
    var liveResizing = false
    var lastClipHeight: CGFloat = 0

    func effectiveWidth(_ containerWidth: CGFloat) -> CGFloat { min(containerWidth, maxRowWidth) }
    let sizer = NSHostingController(rootView: AnyView(EmptyView()))

    var pinned = true
    /// The first scroll to the end has happened (needs a laid-out, sized scroll view).
    var positioned = false
    var pendingHeights: [AnyHashable: CGFloat] = [:]
    /// Rows far from the end, placed at `estimate` until measured in idle batches (refineStep) or on screen
    /// (reportHeight): opening a long conversation measures only what is near its end.
    var estimated: [AnyHashable: CGFloat] = [:]
    var estimate: CGFloat = 120
    /// Background measurements of estimated rows, held until all are in (applyRefined).
    var refined: [AnyHashable: CGFloat] = [:]
    var refineScheduled = false
    var lastUserScroll = Date.distantPast
    var lastLiveScrollY: CGFloat = 0
    /// The rows fade in once placed at the end (a conversation opening or switched to).
    var fadePending = false
    /// The table shows rows only once it has a width to measure them at: rows laid out before that at a placeholder
    /// height built cells at the top of the conversation that the jump to the end then threw away.
    var loaded = false
    /// TEMP timing for the [scrolldbg] log: when this list was built.
    var builtAt = Date()
    var heightFlushScheduled = false
    var remeasureScheduled = false
    /// Until then the list has just been placed at a conversation's end: what still changes there (the composer bar
    /// growing for this conversation, a row settling, a catch-up) is followed with a jump, under the fade-in, not
    /// with a glide that reads as the conversation drifting by itself.
    var settlesUntil = Date.distantPast
    /// Cells built while measuring the rows near the end on open, handed to the table when it asks for those rows.
    var prebuilt: [AnyHashable: TranscriptHostCell] = [:]

    /// Distance from the end within which a person's scroll re-pins (as the SwiftUI transcript does).
    static let repinDistance: CGFloat = 32

    var follower: CADisplayLink?
    var followY: CGFloat = 0
    var followVelocity: CGFloat = 0
    var followLastStamp: CFTimeInterval = 0
    /// Spring stiffness (rad/s): crisp critically damped glide (~0.24 s) without overshoot.
    static let followOmega: CGFloat = 18

    var wheelMonitor: Any?
    var wheelToTranscript = false
    static let legacyScroller = NSScroller.scrollerWidth(for: .regular, scrollerStyle: .legacy)

    // MARK: building

    func build() -> TranscriptScrollView {
        builtAt = Date()
        ScrollDebug.log("mac list built")
        let scroll = TranscriptScrollView()
        scroll.drawsBackground = false
        scroll.contentView.drawsBackground = false
        scroll.hasVerticalScroller = true
        scroll.hasHorizontalScroller = false
        // a legacy scroller ("Show scroll bars: Always") appearing once the rows overflow narrowed the clip view and
        // re-measured every row a moment after opening; kept from the start, the width holds (overlay scrollers take
        // no width and still fade out on their own)
        scroll.autohidesScrollers = false
        scroll.horizontalScrollElasticity = .none
        scroll.automaticallyAdjustsContentInsets = false

        let table = TranscriptTableView()
        table.style = .plain
        table.headerView = nil
        table.backgroundColor = .clear
        table.gridStyleMask = []
        table.intercellSpacing = .zero
        table.selectionHighlightStyle = .none
        table.allowsColumnResizing = false
        table.allowsColumnReordering = false
        table.allowsEmptySelection = true
        table.usesAutomaticRowHeights = false
        table.rowSizeStyle = .custom
        table.focusRingType = .none
        table.refusesFirstResponder = true
        table.columnAutoresizingStyle = .uniformColumnAutoresizingStyle
        let column = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("row"))
        column.resizingMask = .autoresizingMask
        table.addTableColumn(column)
        table.dataSource = self
        table.delegate = self
        scroll.documentView = table

        scroll.contentView.postsBoundsChangedNotifications = true
        NotificationCenter.default.addObserver(self, selector: #selector(boundsChanged(_:)),
                                               name: NSView.boundsDidChangeNotification, object: scroll.contentView)
        NotificationCenter.default.addObserver(self, selector: #selector(liveScrolled(_:)),
                                               name: NSScrollView.didLiveScrollNotification, object: scroll)
        scroll.onWillUserScroll = { [weak self] in self?.userWillScroll() }
        scroll.onDidUserScroll = { [weak self] event in self?.userDidScroll(event) }
        scroll.onLayout = { [weak self] in self?.layoutChanged() }
        scroll.onEndLiveResize = { [weak self] in
            guard let self else { return }
            if abs(self.effectiveWidth(self.width) - self.effectiveWidth(self.measuredWidth)) >= 0.5 {
                self.remeasureAll()
            }
        }
        installWheelRouting()

        scrollView = scroll
        tableView = table
        return scroll
    }

    var conversation: AnyHashable?
    var conversationSet = false

    /// Another conversation: saves current layout & scroll snapshot, and restores cached heights + scroll offset
    /// instantaneously if this conversation was recently visited at the same width and text zoom.
    func show(conversation next: AnyHashable?) {
        defer { conversation = next; conversationSet = true }
        guard conversationSet, next != conversation else { return }
        if let prev = conversation, !ids.isEmpty, width > 0 {
            let currentY = scrollView?.contentView.bounds.origin.y ?? 0
            conversationCache[prev] = ConversationSnapshot(
                heights: heights,
                estimated: estimated,
                estimate: estimate,
                measuredWidth: measuredWidth,
                layoutVersion: currentLayoutVersion,
                pinned: pinned,
                scrollY: currentY,
                stamp: Date()
            )
            if conversationCache.count > 24 {
                if let oldest = conversationCache.min(by: { $0.value.stamp < $1.value.stamp })?.key {
                    conversationCache.removeValue(forKey: oldest)
                }
            }
        }
        stopFollowing()
        ids = []
        indexOf = [:]
        refined = [:]
        pendingHeights = [:]
        prebuilt = [:]
        lastContentVersion = nil
        positioned = false
        fadePending = false
        pendingRestoredScrollY = nil
        hasWarmHeights = false
        if let next, let snap = conversationCache[next],
           abs(effectiveWidth(snap.measuredWidth) - effectiveWidth(width)) < 0.5,
           snap.layoutVersion == currentLayoutVersion,
           !snap.heights.isEmpty {
            heights = snap.heights
            estimated = snap.estimated
            estimate = snap.estimate
            pinned = snap.pinned
            pendingRestoredScrollY = snap.pinned ? nil : snap.scrollY
            hasWarmHeights = true
            publishPinned(snap.pinned)
        } else {
            heights = [:]
            estimated = [:]
            pinned = true
            publishPinned(true)
        }
        if loaded { tableView?.reloadData() }
    }

    func teardown() {
        stopFollowing()   // the display link holds this coordinator
        if let wheelMonitor { NSEvent.removeMonitor(wheelMonitor) }
        wheelMonitor = nil
        NotificationCenter.default.removeObserver(self)
        scrollView?.onWillUserScroll = nil
        scrollView?.onDidUserScroll = nil
        scrollView?.onLayout = nil
        scrollView?.onEndLiveResize = nil
    }

    // MARK: rows

    /// The row view as a cell shows it (`reporting`: its height changes come back here) or as the sizer measures it.
    func rowView(_ index: Int, reporting: Bool) -> AnyView {
        let id = ids[index]
        let base = content(index)
            .fixedSize(horizontal: false, vertical: true)
            .id(id)   // a reused cell must not carry one row's @State into another
        if reporting {
            return AnyView(
                TopFill {
                    base
                        .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { [weak self] h in
                            self?.reportHeight(h, for: id)
                        }
                        .frame(maxWidth: .infinity, alignment: .top)
                }
                .environment(\.self, environment)
            )
        }
        return AnyView(base.frame(maxWidth: .infinity, alignment: .top).environment(\.self, environment))
    }

    var width: CGFloat { scrollView?.contentView.bounds.width ?? 0 }

    /// The single column as wide as the clip view, so cells are as wide as the sizer measured them.
    func syncColumnWidth() {
        guard let column = tableView?.tableColumns.first, width > 0, abs(column.width - width) >= 0.5 else { return }
        column.width = width
    }

    func measure(_ index: Int) -> CGFloat {
        sizer.rootView = rowView(index, reporting: false)
        let size = sizer.sizeThatFits(in: CGSize(width: width, height: .greatestFiniteMagnitude))
        return max(1, ceil(size.height))
    }

    func numberOfRows(in tableView: NSTableView) -> Int { loaded ? ids.count : 0 }

    func tableView(_ tableView: NSTableView, heightOfRow row: Int) -> CGFloat {
        guard row < ids.count else { return 1 }
        let id = ids[row]
        if let h = heights[id] { return h }
        if let e = estimated[id] { return e }
        // not sized yet: a placeholder, measured for real once the first layout gives a width (layoutChanged)
        guard width > 0 else { return 44 }
        let h = measure(row)
        heights[id] = h
        return h
    }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        guard row < ids.count else { return nil }
        // built a moment ago while measuring (same main-queue turn): its row is current
        if let cell = prebuilt.removeValue(forKey: ids[row]) { return cell }
        let cell = (tableView.makeView(withIdentifier: Self.cellID, owner: nil) as? TranscriptHostCell)
            ?? TranscriptHostCell(identifier: Self.cellID)
        cell.show(rowView(row, reporting: true))
        return cell
    }

    func tableView(_ tableView: NSTableView, shouldSelectRow row: Int) -> Bool { false }

    /// New ids from the host: inserts and removes rows in place, then refreshes what is on screen.
    ///
    /// `rows` indexes the host's rows for these very ids, so it is taken in the same step as them: a newer closure
    /// with the old ids (one row fewer after a turn folds its live rows) had the table, asked for a cell in between
    /// (an inset change scrolling it), index past the end of the host's rows.
    func update(ids new: [AnyHashable], content rows: @escaping (Int) -> AnyView, contentVersion: Int = 0) {
        guard let table = tableView else { ids = new; content = rows; return }
        if contentVersion != 0 && lastContentVersion == contentVersion && new.count == ids.count && new.last == ids.last {
            content = rows
            return
        }
        if new == ids {
            content = rows
            if contentVersion == 0 || lastContentVersion != contentVersion {
                lastContentVersion = contentVersion
                refreshVisible()
            }
            return
        }
        lastContentVersion = contentVersion
        prebuilt.removeAll()
        let old = ids
        let firstOldContentID = old.first { $0 != loaderRowID }
        let anchor = (positioned && !old.isEmpty) ? captureAnchor() : nil
        ids = new
        content = rows
        indexOf = [:]
        indexOf.reserveCapacity(new.count)
        for (i, id) in new.enumerated() { indexOf[id] = i }
        let live = Set(new)
        heights = heights.filter { live.contains($0.key) }
        estimated = estimated.filter { live.contains($0.key) }
        refined = refined.filter { live.contains($0.key) }

        var removed = IndexSet(), inserted = IndexSet()
        for change in new.difference(from: old) {
            switch change {
            case .remove(let offset, _, _): removed.insert(offset)
            case .insert(let offset, _, _): inserted.insert(offset)
            }
        }
        let appendedAtEnd = removed.isEmpty && inserted.first == old.count
        let prependedAbove: Bool = {
            guard let id = firstOldContentID, let newIdx = indexOf[id] else { return false }
            return inserted.contains { $0 < newIdx && new[$0] != loaderRowID }
        }()
        // the first rows, or another conversation in the same view: start over at its end
        let fresh = old.isEmpty || live.isDisjoint(with: old)
        guard loaded else {
            // no width yet: the first layout measures and places them (initialLoad)
            if old.isEmpty, !new.isEmpty, !hasWarmHeights, let scroll = scrollView { scroll.alphaValue = 0; fadePending = true }
            return
        }
        if fresh {
            let first = old.isEmpty
            // Warm cache hit: if most recent tail rows already have cached heights, only measure missing tail rows
            // and skip fade-blanking for an instantaneous <1ms switch.
            let tailCount = min(new.count, 8)
            let tailStart = new.count - tailCount
            let cachedTailCount = new.suffix(tailCount).reduce(0) { $0 + (heights[$1] != nil ? 1 : 0) }
            let warmHit = hasWarmHeights && !new.isEmpty && cachedTailCount >= max(1, tailCount / 2)
            hasWarmHeights = false
            if warmHit {
                for i in tailStart..<new.count where heights[new[i]] == nil {
                    heights[new[i]] = measure(i)
                }
                for id in new where heights[id] == nil && estimated[id] == nil {
                    estimated[id] = estimate
                }
                table.reloadData()
                if let scroll = scrollView, width > 0, scroll.contentView.bounds.height > 0 {
                    syncColumnWidth()
                    positioned = true
                    settlesUntil = Date().addingTimeInterval(0.35)
                    if let savedY = pendingRestoredScrollY, !pinned {
                        let minY = -scroll.contentInsets.top
                        let maxY = endY
                        setOrigin(min(max(savedY, minY), maxY))
                    } else {
                        setPinned(true)
                        scrollToEnd(animated: false)
                    }
                    pendingRestoredScrollY = nil
                    scroll.alphaValue = 1
                    fadePending = false
                    scheduleRefine()
                }
                return
            }
            if first, let scroll = scrollView, !new.isEmpty { scroll.alphaValue = 0; fadePending = true }
            primeHeights(prebuild: true)
            table.reloadData()
            refreshVisible()
            guard first || pinned else { return }
            setPinned(true)
            if let scroll = scrollView, width > 0, scroll.contentView.bounds.height > 0 {
                // rows usually arrive after the first layout (attach is async): don't wait for another one to place them
                syncColumnWidth()
                positioned = true
                settlesUntil = Date().addingTimeInterval(0.6)
                scrollToEnd(animated: false)
                fadeInIfPending()
                scheduleRefine()
            }
            return
        } else {
            // Prebuild small insertions (e.g. a newly sent long prompt or live row) ONCE in a reused cell so
            // heightOfRow and viewFor don't mount and measure the same long SwiftUI view twice on frame 0.
            if !inserted.isEmpty && inserted.count <= 4 && width > 0 {
                for r in inserted where r < new.count {
                    let id = new[r]
                    if heights[id] == nil {
                        let cell = (table.makeView(withIdentifier: Self.cellID, owner: nil) as? TranscriptHostCell)
                            ?? TranscriptHostCell(identifier: Self.cellID)
                        cell.show(rowView(r, reporting: true))
                        heights[id] = cell.fittingHeight(width: width)
                        prebuilt[id] = cell
                    }
                }
            }
            NSAnimationContext.runAnimationGroup { ctx in
                ctx.duration = 0
                table.beginUpdates()
                if !removed.isEmpty { table.removeRows(at: removed, withAnimation: []) }
                if !inserted.isEmpty { table.insertRows(at: inserted, withAnimation: []) }
                table.endUpdates()
            }
        }
        // Pure end-append (sending a message, starting a turn, or appending a tool/thought/answer during a live turn):
        // avoid rebuilding every visible cell on screen, but refresh the previous last row (whose `live` state,
        // `liveLine`, or `before:` spacing may have changed) and any active row (e.g. the live ActivityRow header).
        if appendedAtEnd {
            var toRefresh: Set<Int> = []
            if !old.isEmpty { toRefresh.insert(old.count - 1) }
            for id in activeRowIDs {
                if let idx = indexOf[id], idx < old.count { toRefresh.insert(idx) }
            }
            refreshVisible(rows: toRefresh)
        } else {
            refreshVisible()
        }
        guard positioned else { return }
        if prependedAbove {
            if anchor != nil {
                restoreAnchor(anchor)
                setPinned(distanceToEnd <= Self.repinDistance)
            } else if pinned {
                followChange()
            }
        } else if pinned {
            followChange()
        } else {
            restoreAnchor(anchor)
        }
        if !inserted.isEmpty {
            MainActor.assumeIsolated { threadProbe?.onRowsUpdated?() }
        }
    }

    /// On-screen cells get the current row views (a row's content can change under the same id).
    func refreshVisible() {
        guard let table = tableView, !ids.isEmpty else { return }
        let range = table.rows(in: table.visibleRect)
        guard range.length > 0 else { return }
        for r in range.location..<min(range.location + range.length, ids.count) {
            (table.view(atColumn: 0, row: r, makeIfNecessary: false) as? TranscriptHostCell)?.show(rowView(r, reporting: true))
        }
    }

    /// Refreshes only the specified row indices if they are currently visible.
    func refreshVisible(rows targetRows: Set<Int>) {
        guard let table = tableView, !ids.isEmpty, !targetRows.isEmpty else { return }
        let range = table.rows(in: table.visibleRect)
        guard range.length > 0 else { return }
        let upper = min(range.location + range.length, ids.count)
        for r in targetRows where r >= range.location && r < upper {
            (table.view(atColumn: 0, row: r, makeIfNecessary: false) as? TranscriptHostCell)?.show(rowView(r, reporting: true))
        }
    }
}
