import AppKit
import SwiftUI
import WebKit

/// The Mac transcript: an `NSTableView` whose rows host the shared SwiftUI row views (ChatView's `transcriptRow`).
///
/// Why not `ScrollView` + `LazyVStack` here: a lazy stack lays a row out at an estimated height and measures it a
/// pass later. Measured on the Mac (2026-12-09), a row appended at the end (the sent bubble, "Thinking…") first grew
/// the content by ~140 pt and then shrank it by ~80 pt, so the follow scroll stepped back mid-flight; a turn folding
/// its live rows left the scroll past the end, blank until touched. Here every row's height is measured before the
/// table uses it, a height change above the viewport is offset in the same pass, and following the end is a spring
/// stepped on the display link. On open only the rows near the end are measured; rows further up start at an estimate
/// and are measured between frames or when they come on screen, the view moving with any change above its top.
struct MacTranscriptList: NSViewRepresentable {
    /// One per row, in order; a row keeps its id while its content changes.
    var ids: [AnyHashable]
    /// The SwiftUI view for the row at an index of `ids`, padded and width-limited as it sits in the list.
    var content: (Int) -> AnyView
    /// Following the newest output. The list owns it (set from where the user scrolls) and reports it here; the host
    /// asks for the end with `scrollToEndTick`.
    @Binding var pinned: Bool
    /// Bumped by the host for an animated scroll to the end that also re-pins (send, the jump button).
    var scrollToEndTick: Int
    /// Bumped (or changed, e.g. text zoom step) when cached row heights must be re-measured at the current width.
    var layoutVersion: Int = 0
    /// When non-zero, only refreshes visible cells when this version changes (avoids rebuilding every visible SwiftUI
    /// cell when unrelated parent state like composer typing or popovers changes).
    var contentVersion: Int = 0
    /// Which conversation the rows belong to: a change starts the list over (at the end, fading in) instead of
    /// diffing one conversation's rows into another's (the Mac keeps one chat view across the sidebar selection).
    var conversation: AnyHashable? = nil
    /// Room under the title bar and above the composer bar: rows scroll beneath both.
    var insets: EdgeInsets

    func makeCoordinator() -> MacTranscriptCoordinator { MacTranscriptCoordinator() }

    func makeNSView(context: Context) -> TranscriptScrollView {
        context.coordinator.build()
    }

    func updateNSView(_ view: TranscriptScrollView, context: Context) {
        let c = context.coordinator
        let binding = $pinned
        c.publishPinned = { value in
            guard binding.wrappedValue != value else { return }
            DispatchQueue.main.async { binding.wrappedValue = value }
        }
        c.environment = context.environment
        c.currentLayoutVersion = layoutVersion
        c.show(conversation: conversation)
        // the rows before the insets: a changed inset scrolls the table, which builds the cells coming on screen
        c.update(ids: ids, content: content, contentVersion: contentVersion)
        c.apply(insets: insets)
        if let prev = c.lastLayoutVersion, prev != layoutVersion { c.invalidateHeights() }
        c.lastLayoutVersion = layoutVersion
        if let last = c.lastTick, last != scrollToEndTick { c.followEnd() }
        c.lastTick = scrollToEndTick
    }

    static func dismantleNSView(_ view: TranscriptScrollView, coordinator: MacTranscriptCoordinator) {
        coordinator.teardown()
    }
}

/// The scroll view, reporting what the coordinator needs to tell a person's scrolling from its own.
final class TranscriptScrollView: NSScrollView {
    var onWillUserScroll: (() -> Void)?
    var onDidUserScroll: (() -> Void)?
    var onLayout: (() -> Void)?
    var onEndLiveResize: (() -> Void)?

    override func scrollWheel(with event: NSEvent) {
        onWillUserScroll?()
        super.scrollWheel(with: event)
        onDidUserScroll?()
    }

    override func layout() {
        super.layout()
        onLayout?()
    }

    override func viewDidEndLiveResize() {
        super.viewDidEndLiveResize()
        onEndLiveResize?()
    }
}

/// The transcript's table. NSTableView may refuse first responder to views inside a cell other than its own controls
/// (validateProposedFirstResponder); rows are never selected here, so any view in a row may take focus. An answer's
/// text runs (MarkdownTextView) may need it to keep a selection and take Copy.
final class TranscriptTableView: NSTableView {
    override func validateProposedFirstResponder(_ responder: NSResponder, for event: NSEvent?) -> Bool { true }
}

/// A table cell hosting one row's SwiftUI view. A hosting controller rather than a bare hosting view: it can also
/// measure the row it shows, so the rows measured on open are built once and the table is handed those very cells.
final class TranscriptHostCell: NSView {
    let hosting = NSHostingController(rootView: AnyView(EmptyView()))

    init(identifier: NSUserInterfaceItemIdentifier) {
        super.init(frame: .zero)
        self.identifier = identifier
        // the table sets the cell's height from the measured row; the hosted view neither sizes the cell nor takes the
        // window's safe area (title bar, composer bar) as padding of its own
        hosting.sizingOptions = []
        hosting.safeAreaRegions = []
        let host = hosting.view
        host.autoresizingMask = [.width, .height]
        host.frame = bounds
        addSubview(host)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    func show(_ view: AnyView) { hosting.rootView = view }

    /// The shown row's height at `width`.
    func fittingHeight(width: CGFloat) -> CGFloat {
        max(1, ceil(hosting.sizeThatFits(in: CGSize(width: width, height: .greatestFiniteMagnitude)).height))
    }
}

/// A cell's row: as tall as the cell it is shown in, its content at the top (a height change shows before the table
/// catches up without the content jumping to the middle); asked for its size with no real height (the cell measuring
/// it), as tall as its content.
private struct TopFill: Layout {
    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        guard let content = subviews.first else { return .zero }
        let width = proposal.width.flatMap { $0.isFinite ? $0 : nil } ?? content.sizeThatFits(.unspecified).width
        if let h = proposal.height, h.isFinite, h < 100_000 { return CGSize(width: width, height: h) }
        return CGSize(width: width, height: content.sizeThatFits(ProposedViewSize(width: width, height: nil)).height)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        subviews.first?.place(at: bounds.origin, anchor: .topLeading, proposal: ProposedViewSize(width: bounds.width, height: nil))
    }
}

@MainActor
final class MacTranscriptCoordinator: NSObject, NSTableViewDataSource, NSTableViewDelegate {
    var environment = EnvironmentValues()
    var content: (Int) -> AnyView = { _ in AnyView(EmptyView()) }
    var publishPinned: (Bool) -> Void = { _ in }
    var lastTick: Int?
    var lastLayoutVersion: Int?
    var currentLayoutVersion: Int = 0
    private var lastContentVersion: Int?

    /// Cached per-conversation layout & scroll snapshot so switching back to a recently viewed conversation is < 1ms
    /// with zero re-measurement and exact scroll position restoration.
    private struct ConversationSnapshot {
        var heights: [AnyHashable: CGFloat]
        var estimated: [AnyHashable: CGFloat]
        var estimate: CGFloat
        var measuredWidth: CGFloat
        var layoutVersion: Int
        var pinned: Bool
        var scrollY: CGFloat
        var stamp: Date
    }
    private var conversationCache: [AnyHashable: ConversationSnapshot] = [:]
    private var pendingRestoredScrollY: CGFloat?
    private var hasWarmHeights = false

    private weak var scrollView: TranscriptScrollView?
    private weak var tableView: NSTableView?
    private static let cellID = NSUserInterfaceItemIdentifier("transcriptRow")

    private var ids: [AnyHashable] = []
    private var indexOf: [AnyHashable: Int] = [:]
    /// Measured heights at `measuredWidth`, by row id.
    private var heights: [AnyHashable: CGFloat] = [:]
    private var measuredWidth: CGFloat = 0
    private var lastClipHeight: CGFloat = 0
    private let sizer = NSHostingController(rootView: AnyView(EmptyView()))

    private(set) var pinned = true
    /// The first scroll to the end has happened (needs a laid-out, sized scroll view).
    private var positioned = false
    private var pendingHeights: [AnyHashable: CGFloat] = [:]
    /// Rows far from the end, placed at `estimate` until measured in idle batches (refineStep) or on screen
    /// (reportHeight): opening a long conversation measures only what is near its end.
    private var estimated: [AnyHashable: CGFloat] = [:]
    private var estimate: CGFloat = 120
    /// Background measurements of estimated rows, held until all are in (applyRefined).
    private var refined: [AnyHashable: CGFloat] = [:]
    private var refineScheduled = false
    private var lastUserScroll = Date.distantPast
    /// The rows fade in once placed at the end (a conversation opening or switched to).
    private var fadePending = false
    /// The table shows rows only once it has a width to measure them at: rows laid out before that at a placeholder
    /// height built cells at the top of the conversation that the jump to the end then threw away.
    private var loaded = false
    /// TEMP timing for the [scrolldbg] log: when this list was built.
    private var builtAt = Date()
    private var heightFlushScheduled = false
    private var remeasureScheduled = false
    /// Until then the list has just been placed at a conversation's end: what still changes there (the composer bar
    /// growing for this conversation, a row settling, a catch-up) is followed with a jump, under the fade-in, not
    /// with a glide that reads as the conversation drifting by itself.
    private var settlesUntil = Date.distantPast
    /// Cells built while measuring the rows near the end on open, handed to the table when it asks for those rows.
    private var prebuilt: [AnyHashable: TranscriptHostCell] = [:]

    /// Distance from the end within which a person's scroll re-pins (as the SwiftUI transcript does).
    private static let repinDistance: CGFloat = 32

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
        scroll.onDidUserScroll = { [weak self] in self?.userDidScroll() }
        scroll.onLayout = { [weak self] in self?.layoutChanged() }
        scroll.onEndLiveResize = { [weak self] in self?.remeasureAll() }
        installWheelRouting()

        scrollView = scroll
        tableView = table
        return scroll
    }

    private var conversation: AnyHashable?
    private var conversationSet = false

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
           abs(snap.measuredWidth - width) < 0.5,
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
    private func rowView(_ index: Int, reporting: Bool) -> AnyView {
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

    private var width: CGFloat { scrollView?.contentView.bounds.width ?? 0 }

    /// The single column as wide as the clip view, so cells are as wide as the sizer measured them.
    private func syncColumnWidth() {
        guard let column = tableView?.tableColumns.first, width > 0, abs(column.width - width) >= 0.5 else { return }
        column.width = width
    }

    private func measure(_ index: Int) -> CGFloat {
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
        let anchor = pinned ? nil : captureAnchor()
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
        // Pure end-append (sending a message, starting a turn): existing visible cells above didn't change,
        // so skip rebuilding every visible NSHostingController on screen (eliminates frame drops on send!).
        if !appendedAtEnd {
            refreshVisible()
        }
        guard positioned else { return }
        if pinned {
            followChange()
        } else {
            restoreAnchor(anchor)
        }
    }

    /// On-screen cells get the current row views (a row's content can change under the same id).
    private func refreshVisible() {
        guard let table = tableView, !ids.isEmpty else { return }
        let range = table.rows(in: table.visibleRect)
        guard range.length > 0 else { return }
        for r in range.location..<min(range.location + range.length, ids.count) {
            (table.view(atColumn: 0, row: r, makeIfNecessary: false) as? TranscriptHostCell)?.show(rowView(r, reporting: true))
        }
    }

    // MARK: heights

    /// A cell's content laid out at a height other than the one measured (streaming text, an image loaded, a row
    /// expanded): applied on the next main-queue turn, outside the layout pass that reported it.
    private func reportHeight(_ reported: CGFloat, for id: AnyHashable) {
        let h = max(1, ceil(reported))
        guard let known = heights[id] ?? estimated[id] else { return }
        guard abs(known - h) >= 0.5 else { pendingHeights[id] = nil; return }
        pendingHeights[id] = h
        guard !heightFlushScheduled else { return }
        heightFlushScheduled = true
        DispatchQueue.main.async { [weak self] in self?.flushHeights() }
    }

    private func flushHeights() {
        heightFlushScheduled = false
        guard !pendingHeights.isEmpty else { return }
        let updates = pendingHeights.compactMap { id, h in indexOf[id].map { ($0, h) } }
        pendingHeights.removeAll()
        applyHeights(updates)
        if positioned && pinned { followChange() }
    }

    /// New heights for rows. A row starting above the visible top moves the view by its change, so what is on screen
    /// stays put (a row scrolled into view from above, measured at last; one measured in the background). While
    /// pinned, only rows wholly above the viewport do that: the follower takes care of the end.
    private func applyHeights(_ updates: [(Int, CGFloat)]) {
        guard let table = tableView, let scroll = scrollView, !updates.isEmpty else { return }
        let top = scroll.contentView.bounds.minY + scroll.contentInsets.top
        var delta: CGFloat = 0
        var changed = IndexSet()
        for (i, h) in updates where i < ids.count {
            let old = table.rect(ofRow: i)
            if old.maxY <= top + 0.5 || (!pinned && old.minY < top) { delta += h - old.height }
            heights[ids[i]] = h
            estimated.removeValue(forKey: ids[i])
            changed.insert(i)
        }
        guard !changed.isEmpty else { return }
        // from where the view was before the table re-tiled: a shrinking table clamps the clip view on its own, and
        // adding the change to the clamped origin moved it twice (opened conversations landed short of the end)
        let originBefore = scroll.contentView.bounds.origin.y
        NSAnimationContext.runAnimationGroup { ctx in
            ctx.duration = 0
            table.noteHeightOfRows(withIndexesChanged: changed)
        }
        if positioned && abs(delta) >= 0.5 {
            setOrigin(originBefore + delta)
            followY += delta
        }
    }

    /// Measures the rows near the end now, at most a few screens' worth; the rest wait as estimates.
    /// Measures the rows near the end now, at most a few screens' worth; the rest wait as estimates: the height a row
    /// had before (a width change re-measuring, so the content barely moves) or the average of those just measured.
    /// `prebuild`: the table is about to build cells for these rows (a load, not a re-measure under existing cells), so
    /// they are measured in the cells it will be handed rather than built twice.
    private func primeHeights(prebuild: Bool = false) {
        let previous = heights.merging(estimated) { exact, _ in exact }
        heights.removeAll()
        pendingHeights.removeAll()
        estimated.removeAll()
        refined.removeAll()
        prebuilt.removeAll()
        guard width > 0, !ids.isEmpty else { return }
        let screen = max(scrollView?.contentView.bounds.height ?? 0, 600)
        var total: CGFloat = 0
        var i = ids.count - 1
        while i >= 0 && (total < screen * 1.5 || ids.count - 1 - i < 8) {
            let h: CGFloat
            if prebuild {
                let cell = (tableView?.makeView(withIdentifier: Self.cellID, owner: nil) as? TranscriptHostCell)
                    ?? TranscriptHostCell(identifier: Self.cellID)
                cell.show(rowView(i, reporting: true))
                h = cell.fittingHeight(width: width)
                prebuilt[ids[i]] = cell
            } else {
                h = measure(i)
            }
            heights[ids[i]] = h
            total += h
            i -= 1
        }
        estimate = max(24, total / CGFloat(ids.count - 1 - i))
        if i >= 0 { for j in 0...i { estimated[ids[j]] = previous[ids[j]] ?? estimate } }
    }

    private func scheduleRefine(after delay: TimeInterval = 0.05) {
        guard !refineScheduled, !estimated.isEmpty else { return }
        refineScheduled = true
        DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self] in self?.refineStep() }
    }

    /// Estimated rows measured, nearest the end first, a few ms at a time between frames and never under a person's
    /// scroll. Four rows a step every 30 ms kept the main thread busy for most of a second after opening a long
    /// conversation, and the switch's own updates (attach result, chat header) waited behind it.
    private func refineStep() {
        refineScheduled = false
        guard width > 0, !estimated.isEmpty, positioned else { return }
        let sinceScroll = Date().timeIntervalSince(lastUserScroll)
        if sinceScroll < 0.3 { scheduleRefine(after: 0.3 - sinceScroll); return }
        var measured = 0
        var i = ids.count - 1
        let started = Date()
        while i >= 0 && (measured == 0 || Date().timeIntervalSince(started) < 0.004) {
            let id = ids[i]
            if estimated[id] != nil && refined[id] == nil { refined[id] = measure(i); measured += 1 }
            i -= 1
        }
        if estimated.keys.contains(where: { refined[$0] == nil }) { scheduleRefine() } else { applyRefined() }
    }

    /// The heights measured in the background, applied together: one at a time, each step moved the scroller's knob
    /// (the table's height and the compensating offset), so it twitched for seconds after opening a long conversation.
    private func applyRefined() {
        let updates = refined.compactMap { id, h in estimated[id] != nil ? indexOf[id].map { ($0, h) } : nil }
        refined.removeAll()
        applyHeights(updates)
    }

    private func fadeInIfPending() {
        guard fadePending, let scroll = scrollView else { return }
        fadePending = false
        NSAnimationContext.runAnimationGroup { ctx in
            ctx.duration = 0.15
            ctx.timingFunction = CAMediaTimingFunction(name: .easeOut)
            scroll.animator().alphaValue = 1
        }
    }

    /// The first real size: rows that arrived before it are measured near the end, loaded, and placed at the end in
    /// one go, before the table builds any cells.
    private func initialLoad() {
        guard let table = tableView, width > 0 else { return }
        syncColumnWidth()
        measuredWidth = width
        primeHeights(prebuild: true)
        loaded = true
        table.reloadData()
        ScrollDebug.log("mac initial load rows=\(ids.count), \(Int(Date().timeIntervalSince(builtAt) * 1000)) ms after build")
        guard !ids.isEmpty else { return }
        setPinned(true)
        positioned = true
        settlesUntil = Date().addingTimeInterval(0.6)
        scrollToEnd(animated: false)
        fadeInIfPending()
        scheduleRefine(after: 0.5)   // after the switch has settled: its own updates come first
    }

    /// Re-measures all rows when content metrics change at the same width (e.g. text zoom).
    func invalidateHeights() {
        guard width > 0 else { return }
        remeasureAll()
    }

    /// Every row again at the current width (after a width change; once at the end of a live resize).
    private func remeasureAll() {
        remeasureScheduled = false
        guard loaded, let table = tableView, width > 0 else { return }
        let anchor = (pinned || !positioned) ? nil : captureAnchor()
        syncColumnWidth()
        measuredWidth = width
        primeHeights()
        if !ids.isEmpty {
            NSAnimationContext.runAnimationGroup { ctx in
                ctx.duration = 0
                table.noteHeightOfRows(withIndexesChanged: IndexSet(integersIn: 0..<ids.count))
            }
        }
        refreshVisible()
        if pinned || !positioned { scrollToEnd(animated: false) } else { restoreAnchor(anchor) }
        scheduleRefine()
    }

    private func layoutChanged() {
        guard let scroll = scrollView else { return }
        let w = width
        let clipHeight = scroll.contentView.bounds.height
        guard w > 0, clipHeight > 0 else { return }
        syncColumnWidth()
        if !loaded {
            initialLoad()
        } else if abs(w - measuredWidth) >= 0.5 {
            ScrollDebug.log("mac width \(Int(measuredWidth)) -> \(Int(w)) liveResize=\(scroll.inLiveResize)")
            if scroll.inLiveResize {
                // on-screen rows report their new heights themselves; the rest are measured when the resize ends
                if pinned { scrollToEnd(animated: false) }
            } else if !remeasureScheduled {
                remeasureScheduled = true
                DispatchQueue.main.async { [weak self] in self?.remeasureAll() }
            }
        }
        if !positioned && !ids.isEmpty {
            positioned = true
            scrollToEnd(animated: false)
            fadeInIfPending()
            scheduleRefine()
            ScrollDebug.log("mac positioned at end rows=\(ids.count), \(Int(Date().timeIntervalSince(builtAt) * 1000)) ms after build")
        } else if abs(clipHeight - lastClipHeight) >= 0.5 && pinned && positioned {
            scrollToEnd(animated: false)
        }
        if positioned { fadeInIfPending() }   // never left hidden
        lastClipHeight = clipHeight
    }

    func apply(insets: EdgeInsets) {
        guard let scroll = scrollView else { return }
        let old = scroll.contentInsets
        guard abs(old.top - insets.top) >= 0.5 || abs(old.bottom - insets.bottom) >= 0.5 else { return }
        scroll.contentInsets = NSEdgeInsets(top: insets.top, left: 0, bottom: insets.bottom, right: 0)
        // If already gliding on display link, the next frame reads the updated endY seamlessly without restarting.
        if positioned && pinned && follower == nil { followChange() }
    }

    // MARK: scrolling

    /// Bottom of the last row (0 with no rows); the table itself may be taller, filling the clip view.
    private var contentHeight: CGFloat {
        guard let table = tableView, !ids.isEmpty else { return 0 }
        return table.rect(ofRow: ids.count - 1).maxY
    }

    private var distanceToEnd: CGFloat {
        guard let scroll = scrollView else { return 0 }
        let clip = scroll.contentView.bounds
        let end = max(contentHeight + scroll.contentInsets.bottom, clip.height - scroll.contentInsets.top)
        return end - clip.maxY
    }

    /// The host asked for the end (send, the jump button): pinned again, one animated scroll.
    func followEnd() {
        setPinned(true)
        scrollToEnd(animated: true)
    }

    /// Where following the end puts the clip view's origin.
    private var endY: CGFloat {
        guard let scroll = scrollView else { return 0 }
        return max(-scroll.contentInsets.top, contentHeight + scroll.contentInsets.bottom - scroll.contentView.bounds.height)
    }

    /// Keeps the end in view after something changed there by itself (not a person asking for it).
    private func followChange() {
        scrollToEnd(animated: Date() >= settlesUntil)
    }

    /// Animated: the end follower takes over, or keeps going if it already is; otherwise a jump.
    private func scrollToEnd(animated: Bool) {
        guard let scroll = scrollView else { return }
        let clip = scroll.contentView
        let y = endY
        if animated && positioned && !Platform.reduceMotion {
            // already gliding: it reads the new end every frame, so the motion bends instead of restarting
            guard follower == nil, abs(clip.bounds.origin.y - y) >= 0.5 else { return }
            startFollowing()
        } else {
            stopFollowing()
            guard abs(clip.bounds.origin.y - y) >= 0.5 else { return }
            setOrigin(y)
        }
    }

    private func setOrigin(_ y: CGFloat) {
        guard let scroll = scrollView else { return }
        let clip = scroll.contentView
        clip.setBoundsOrigin(NSPoint(x: clip.bounds.origin.x, y: y))
        scroll.reflectScrolledClipView(clip)
    }

    // MARK: end follower

    // A critically damped spring pulling the clip view toward the end, stepped on the display link. The end is re-read
    // every frame, so a row arriving or growing mid-glide (the echo's live row right after a send, streamed text)
    // carries the motion on at its current speed. Chained NSAnimationContext scrolls each eased out to rest and
    // started again from zero: slide, stop, slide.
    private var follower: CADisplayLink?
    private var followY: CGFloat = 0
    private var followVelocity: CGFloat = 0
    private var followLastStamp: CFTimeInterval = 0
    /// Spring stiffness (rad/s): crisp critically damped glide (~0.24 s) without overshoot.
    private static let followOmega: CGFloat = 18

    private func startFollowing() {
        guard let scroll = scrollView else { return }
        followY = scroll.contentView.bounds.origin.y
        followVelocity = 0
        followLastStamp = 0
        let link = scroll.displayLink(target: self, selector: #selector(followStep(_:)))
        link.add(to: .main, forMode: .common)
        follower = link
    }

    private func stopFollowing() {
        follower?.invalidate()
        follower = nil
        followVelocity = 0
    }

    @objc private func followStep(_ link: CADisplayLink) {
        guard let scroll = scrollView, pinned else { stopFollowing(); return }
        // something else moved the clip view (a jump, a clamp after the content shrank): go on from there
        let current = scroll.contentView.bounds.origin.y
        if abs(current - followY) >= 1 { followY = current }
        let dt = CGFloat(followLastStamp == 0 ? 1.0 / 120 : min(max(link.timestamp - followLastStamp, 1.0 / 240), 1.0 / 30))
        followLastStamp = link.timestamp
        let target = endY
        let omega = Self.followOmega
        let before = target - followY
        followVelocity += (omega * omega * before - 2 * omega * followVelocity) * dt
        followY += followVelocity * dt
        let after = target - followY
        // arrived, or stepped past the end (the clip view would clamp there anyway)
        if (abs(after) < 0.5 && abs(followVelocity) < 8) || (before != 0 && (before > 0) != (after > 0)) {
            setOrigin(target)
            stopFollowing()
            return
        }
        setOrigin(followY)
    }

    /// The first row at the top of the visible area and how far its top sits from there.
    private func captureAnchor() -> (id: AnyHashable, offset: CGFloat)? {
        guard let table = tableView, let scroll = scrollView, !ids.isEmpty else { return nil }
        let top = scroll.contentView.bounds.minY + scroll.contentInsets.top
        let r = table.row(at: NSPoint(x: 1, y: max(top, 0)))
        guard r >= 0, r < ids.count else { return nil }
        return (ids[r], table.rect(ofRow: r).minY - top)
    }

    /// Puts the anchored row back where it was on screen after rows or heights above it changed.
    private func restoreAnchor(_ anchor: (id: AnyHashable, offset: CGFloat)?) {
        guard let anchor, let i = indexOf[anchor.id], let table = tableView, let scroll = scrollView else { return }
        let clip = scroll.contentView
        let y = table.rect(ofRow: i).minY - anchor.offset - scroll.contentInsets.top
        guard abs(clip.bounds.origin.y - y) >= 0.5 else { return }
        stopFollowing()
        clip.setBoundsOrigin(NSPoint(x: clip.bounds.origin.x, y: y))
        scroll.reflectScrolledClipView(clip)
    }

    private func setPinned(_ value: Bool) {
        guard pinned != value else { return }
        pinned = value
        publishPinned(value)
    }

    private func userWillScroll() {
        stopFollowing()
        if !refined.isEmpty { applyRefined() }   // scroll over the real heights already measured
    }

    private func userDidScroll() {
        lastUserScroll = Date()
        setPinned(distanceToEnd <= Self.repinDistance)
    }

    @objc private func liveScrolled(_ note: Notification) {
        lastUserScroll = Date()
        setPinned(distanceToEnd <= Self.repinDistance)
    }

    @objc private func boundsChanged(_ note: Notification) {
        // the follower or a jump of ours moving the clip view: nothing for pinning to learn (a person's scroll comes
        // through scrollWheel and live scrolling)
    }

    // MARK: wheel over rows that scroll sideways

    // A table or code block wider than the column scrolls sideways in a scroll view of its own, and AppKit hands that
    // view every wheel event under the pointer, the vertical ones too: with the pointer over it the conversation would
    // not scroll (even when it had nothing to scroll sideways). Vertical gestures over the transcript go to the
    // transcript instead, unless what is under the pointer really scrolls up and down itself (a view taller than its
    // frame, a web widget). Decided once per trackpad gesture, at its start, and kept through its momentum, so one
    // swipe never splits between two scrollers; a mouse wheel's clicks are decided one by one. Sideways gestures
    // (and shift-wheel) are left alone.
    private var wheelMonitor: Any?
    private var wheelToTranscript = false
    private static let legacyScroller = NSScroller.scrollerWidth(for: .regular, scrollerStyle: .legacy)

    private func installWheelRouting() {
        guard wheelMonitor == nil else { return }
        wheelMonitor = NSEvent.addLocalMonitorForEvents(matching: .scrollWheel) { [weak self] event in
            let took = MainActor.assumeIsolated { self?.routeWheel(event) ?? false }
            return took ? nil : event
        }
    }

    /// True when the event went to the transcript (and must not be dispatched on).
    private func routeWheel(_ event: NSEvent) -> Bool {
        let phase = event.phase
        let momentum = event.momentumPhase
        if phase.contains(.mayBegin) {
            wheelToTranscript = false   // fingers down, no direction yet: the gesture's first move decides
        } else if phase.contains(.began) || (phase.isEmpty && momentum.isEmpty) {
            wheelToTranscript = abs(event.scrollingDeltaY) >= abs(event.scrollingDeltaX) && wheelBelongsToTranscript(event)
        }
        guard wheelToTranscript, let scroll = scrollView else { return false }
        scroll.scrollWheel(with: event)
        return true
    }

    /// The pointer is over the transcript's rows and nothing under it between there scrolls vertically.
    private func wheelBelongsToTranscript(_ event: NSEvent) -> Bool {
        guard let scroll = scrollView, let window = scroll.window, event.window === window,
              let content = window.contentView else { return false }
        let point = content.superview?.convert(event.locationInWindow, from: nil) ?? event.locationInWindow
        guard var view = content.hitTest(point) else { return false }
        while view !== scroll {
            if view is WKWebView { return false }   // the embed decides itself (EmbedHostWebView)
            // taller than its clip by more than a sideways scroller ("Show scroll bars: Always" takes its height
            // out of the clip of a wide table)
            if let other = view as? NSScrollView, let doc = other.documentView,
               doc.frame.height > other.contentView.bounds.height + Self.legacyScroller + 1 { return false }
            guard let parent = view.superview else { return false }   // not inside the transcript (composer, sidebar)
            view = parent
        }
        return true
    }
}
