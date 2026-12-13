#if os(iOS)
import SwiftUI
import UIKit

/// High-performance native `UITableView` transcript engine for iOS.
///
/// Replaces SwiftUI `ScrollView` + `LazyVStack` + `ScrollViewReader` for iPhone chats:
/// - True `UITableViewCell` recycling with pooled `UIHostingController`s
/// - Exact height caching + static cross-navigation LRU snapshot cache (<1ms re-entry into recent chats)
/// - Bottom-out synchronous priming of only the bottom 1.5 viewports (zero initial flash, zero 80/400ms settle jumps)
/// - Idle RunLoop refinement of upper rows with scroll-offset compensation (zero jump while scrolling up)
/// - 120Hz ProMotion `CADisplayLink` critically-damped spring auto-follower that yields instantly to finger touch
/// - Pure end-append fast path on send/turn start (zero rebuild of existing visible cells)
/// - Interactive keyboard dismissal (`keyboardDismissMode = .interactive`) and status-bar scroll-to-top
struct IOSTranscriptList: UIViewControllerRepresentable {
    var ids: [AnyHashable]
    var content: (Int) -> AnyView
    @Binding var pinned: Bool
    var scrollToEndTick: Int
    var layoutVersion: Int = 0
    var contentVersion: Int = 0
    var conversation: AnyHashable? = nil
    var insets: EdgeInsets

    func makeCoordinator() -> IOSTranscriptCoordinator { IOSTranscriptCoordinator() }

    func makeUIViewController(context: Context) -> IOSTranscriptViewController {
        let vc = IOSTranscriptViewController()
        context.coordinator.attach(to: vc)
        return vc
    }

    func updateUIViewController(_ vc: IOSTranscriptViewController, context: Context) {
        let c = context.coordinator
        let binding = $pinned
        c.publishPinned = { value in
            guard binding.wrappedValue != value else { return }
            DispatchQueue.main.async { binding.wrappedValue = value }
        }
        c.environment = context.environment
        c.currentLayoutVersion = layoutVersion
        c.show(conversation: conversation)
        c.update(ids: ids, content: content, contentVersion: contentVersion)
        c.apply(insets: insets)
        if let prev = c.lastLayoutVersion, prev != layoutVersion { c.invalidateHeights() }
        c.lastLayoutVersion = layoutVersion
        if let last = c.lastTick, last != scrollToEndTick { c.followEnd() }
        c.lastTick = scrollToEndTick
    }

    static func dismantleUIViewController(_ vc: IOSTranscriptViewController, coordinator: IOSTranscriptCoordinator) {
        coordinator.teardown()
    }
}

/// Hosts the `UITableView` inside the UIKit view controller hierarchy so SwiftUI `NavigationLink`, `.sheet`,
/// QuickLook, and `.contextMenu` inside recycled cell `UIHostingController`s work natively.
final class IOSTranscriptViewController: UIViewController {
    let tableView = UITableView(frame: .zero, style: .plain)
    var onLayout: (() -> Void)?

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .clear
        tableView.backgroundColor = .clear
        tableView.separatorStyle = .none
        tableView.allowsSelection = false
        tableView.showsVerticalScrollIndicator = true
        tableView.showsHorizontalScrollIndicator = false
        tableView.contentInsetAdjustmentBehavior = .never
        tableView.automaticallyAdjustsScrollIndicatorInsets = false
        tableView.keyboardDismissMode = .interactive
        tableView.scrollsToTop = true
        tableView.alwaysBounceVertical = true
        tableView.estimatedRowHeight = 0
        tableView.estimatedSectionHeaderHeight = 0
        tableView.estimatedSectionFooterHeight = 0
        tableView.sectionHeaderTopPadding = 0
        tableView.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        tableView.frame = view.bounds
        view.addSubview(tableView)
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        if tableView.frame != view.bounds {
            tableView.frame = view.bounds
        }
        onLayout?()
    }
}

/// Reusable `UITableViewCell` hosting one SwiftUI transcript row.
final class IOSTranscriptCell: UITableViewCell {
    static let reuseID = "iosTranscriptRow"
    let hosting = UIHostingController(rootView: AnyView(EmptyView()))
    private var mounted = false
    private(set) var currentRowID: AnyHashable?

    override init(style: UITableViewCell.CellStyle, reuseIdentifier: String?) {
        super.init(style: style, reuseIdentifier: reuseIdentifier)
        backgroundColor = .clear
        contentView.backgroundColor = .clear
        selectionStyle = .none
        hosting.sizingOptions = []
        hosting.safeAreaRegions = []
        hosting.view.backgroundColor = .clear
        hosting.view.isOpaque = false
        hosting.view.autoresizingMask = [.flexibleWidth, .flexibleHeight]
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    func mountIfNeeded(in parent: UIViewController) {
        guard !mounted else { return }
        mounted = true
        parent.addChild(hosting)
        hosting.view.frame = contentView.bounds
        contentView.addSubview(hosting.view)
        hosting.didMove(toParent: parent)
    }

    func show(_ view: AnyView, rowID: AnyHashable) {
        currentRowID = rowID
        hosting.rootView = view
    }

    func fittingHeight(width: CGFloat) -> CGFloat {
        let size = hosting.sizeThatFits(in: CGSize(width: width, height: .greatestFiniteMagnitude))
        return max(1, ceil(size.height))
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        if hosting.view.frame != contentView.bounds {
            hosting.view.frame = contentView.bounds
        }
    }
}

/// Locks a hosted SwiftUI row to the top edge of its cell while still reporting its intrinsic height during measurement.
private struct IOSTopFill: Layout {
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
final class IOSTranscriptCoordinator: NSObject, UITableViewDataSource, UITableViewDelegate {
    var environment = EnvironmentValues()
    var content: (Int) -> AnyView = { _ in AnyView(EmptyView()) }
    var publishPinned: (Bool) -> Void = { _ in }
    var lastTick: Int?
    var lastLayoutVersion: Int?
    var currentLayoutVersion: Int = 0
    private var lastContentVersion: Int?

    /// Shared across navigation pushes/pops so reopening a recent conversation restores heights and scroll in <1ms.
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

    private static var conversationCache: [AnyHashable: ConversationSnapshot] = [:]

    static func trimSnapshots() {
        if conversationCache.count > 4 {
            let keep = conversationCache.sorted { $0.value.stamp > $1.value.stamp }.prefix(4)
            conversationCache = Dictionary(uniqueKeysWithValues: keep.map { ($0.key, $0.value) })
        }
    }

    private weak var controller: IOSTranscriptViewController?
    private var tableView: UITableView? { controller?.tableView }

    private var ids: [AnyHashable] = []
    private var indexOf: [AnyHashable: Int] = [:]
    private var heights: [AnyHashable: CGFloat] = [:]
    private var estimated: [AnyHashable: CGFloat] = [:]
    private var estimate: CGFloat = 110
    private var measuredWidth: CGFloat = 0
    private var lastViewportHeight: CGFloat = 0

    private let sizer: UIHostingController<AnyView> = {
        let h = UIHostingController(rootView: AnyView(EmptyView()))
        h.sizingOptions = []
        h.safeAreaRegions = []
        return h
    }()

    private(set) var pinned = true
    private var positioned = false
    private var loaded = false
    private var hasWarmHeights = false
    private var pendingRestoredScrollY: CGFloat?
    private var pendingHeights: [AnyHashable: CGFloat] = [:]
    private var refined: [AnyHashable: CGFloat] = [:]
    private var heightFlushScheduled = false
    private var refineScheduled = false
    private var remeasureScheduled = false
    private var settlesUntil = Date.distantPast
    private var userInteracting = false
    private var lastUserScroll = Date.distantPast
    private var conversation: AnyHashable?
    private var conversationSet = false

    private static let repinDistance: CGFloat = 32

    // MARK: - Lifecycle

    func attach(to vc: IOSTranscriptViewController) {
        controller = vc
        let table = vc.tableView
        table.register(IOSTranscriptCell.self, forCellReuseIdentifier: IOSTranscriptCell.reuseID)
        table.dataSource = self
        table.delegate = self
        vc.onLayout = { [weak self] in self?.layoutChanged() }
    }

    func show(conversation next: AnyHashable?) {
        defer { conversation = next; conversationSet = true }
        guard !conversationSet || next != conversation else { return }
        if conversationSet { saveSnapshot() }
        stopFollowing()
        ids = []
        indexOf = [:]
        refined = [:]
        pendingHeights = [:]
        lastContentVersion = nil
        positioned = false
        pendingRestoredScrollY = nil
        hasWarmHeights = false

        if let next, let snap = Self.conversationCache[next],
           snap.layoutVersion == currentLayoutVersion,
           !snap.heights.isEmpty,
           (width <= 0 || abs(snap.measuredWidth - width) < 0.5) {
            heights = snap.heights
            estimated = snap.estimated
            estimate = snap.estimate
            measuredWidth = snap.measuredWidth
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
        saveSnapshot()
        stopFollowing()
        controller?.onLayout = nil
        tableView?.dataSource = nil
        tableView?.delegate = nil
        if let vc = controller {
            for child in vc.children {
                child.willMove(toParent: nil)
                child.view.removeFromSuperview()
                child.removeFromParent()
            }
        }
    }

    private func saveSnapshot() {
        guard let prev = conversation, !ids.isEmpty, measuredWidth > 0, let table = tableView else { return }
        Self.conversationCache[prev] = ConversationSnapshot(
            heights: heights,
            estimated: estimated,
            estimate: estimate,
            measuredWidth: measuredWidth,
            layoutVersion: currentLayoutVersion,
            pinned: pinned,
            scrollY: table.contentOffset.y,
            stamp: Date()
        )
        if Self.conversationCache.count > 16 {
            if let oldest = Self.conversationCache.min(by: { $0.value.stamp < $1.value.stamp })?.key {
                Self.conversationCache.removeValue(forKey: oldest)
            }
        }
    }

    // MARK: - Data source & delegate

    private var width: CGFloat { tableView?.bounds.width ?? 0 }

    private func rowView(_ index: Int, reporting: Bool) -> AnyView {
        let id = ids[index]
        let base = content(index)
            .fixedSize(horizontal: false, vertical: true)
            .id(id)
        if reporting {
            return AnyView(
                IOSTopFill {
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

    private func measure(_ index: Int) -> CGFloat {
        guard width > 0 else { return 44 }
        sizer.rootView = rowView(index, reporting: false)
        let size = sizer.sizeThatFits(in: CGSize(width: width, height: .greatestFiniteMagnitude))
        return max(1, ceil(size.height))
    }

    func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int {
        loaded ? ids.count : 0
    }

    func tableView(_ tableView: UITableView, heightForRowAt indexPath: IndexPath) -> CGFloat {
        let row = indexPath.row
        guard row < ids.count else { return 1 }
        let id = ids[row]
        if let h = heights[id] { return h }
        if let e = estimated[id] { return e }
        guard width > 0 else { return 44 }
        let h = measure(row)
        heights[id] = h
        return h
    }

    func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
        let cell = tableView.dequeueReusableCell(withIdentifier: IOSTranscriptCell.reuseID, for: indexPath) as! IOSTranscriptCell
        if let vc = controller { cell.mountIfNeeded(in: vc) }
        let row = indexPath.row
        if row < ids.count {
            cell.show(rowView(row, reporting: true), rowID: ids[row])
        }
        return cell
    }

    // MARK: - Updates

    func update(ids next: [AnyHashable], content rows: @escaping (Int) -> AnyView, contentVersion: Int = 0) {
        let old = ids
        ids = next
        content = rows
        indexOf = Dictionary(uniqueKeysWithValues: next.enumerated().map { ($0.element, $0.offset) })
        let contentChanged = contentVersion == 0 || lastContentVersion == nil || lastContentVersion != contentVersion
        lastContentVersion = contentVersion

        guard let table = tableView else { return }

        if !loaded {
            guard width > 0 else { return }
            load()
            return
        }

        if old == next {
            if contentChanged { refreshVisible() }
            return
        }

        if old.isEmpty && !next.isEmpty {
            let canReuseWarm = hasWarmHeights && abs(measuredWidth - width) < 0.5 && !heights.isEmpty
            hasWarmHeights = false
            if canReuseWarm {
                for i in next.indices where heights[next[i]] == nil && estimated[next[i]] == nil {
                    heights[next[i]] = measure(i)
                }
            } else {
                prime()
            }
            UIView.performWithoutAnimation {
                table.reloadData()
                table.layoutIfNeeded()
            }
            if let restoreY = pendingRestoredScrollY {
                pendingRestoredScrollY = nil
                positioned = true
                settlesUntil = Date().addingTimeInterval(0.15)
                setOffsetY(clampedY(restoreY))
            } else if pinned {
                positioned = true
                settlesUntil = Date().addingTimeInterval(0.35)
                scrollToEnd(animated: false)
            }
            scheduleRefine()
            return
        }

        if next.isEmpty {
            stopFollowing()
            heights.removeAll()
            estimated.removeAll()
            refined.removeAll()
            pendingHeights.removeAll()
            UIView.performWithoutAnimation { table.reloadData() }
            return
        }

        let nextSet = Set(next)
        for id in heights.keys where !nextSet.contains(id) { heights.removeValue(forKey: id) }
        for id in estimated.keys where !nextSet.contains(id) { estimated.removeValue(forKey: id) }
        for id in refined.keys where !nextSet.contains(id) { refined.removeValue(forKey: id) }
        for id in pendingHeights.keys where !nextSet.contains(id) { pendingHeights.removeValue(forKey: id) }

        // Pure end-append fast path: sending a message or starting a turn does NOT touch existing visible cells!
        let appendedAtEnd = next.count > old.count && zip(old, next).allSatisfy(==)
        if appendedAtEnd {
            let insertedPaths = (old.count..<next.count).map { IndexPath(row: $0, section: 0) }
            if width > 0 {
                for i in old.count..<next.count where heights[next[i]] == nil {
                    heights[next[i]] = measure(i)
                }
            }
            UIView.performWithoutAnimation {
                table.insertRows(at: insertedPaths, with: .none)
            }
            if positioned && pinned { followChange() }
            return
        }

        // General diff (e.g. turn folding its live segments into a finished summary)
        let diff = next.difference(from: old)
        var removed: [IndexPath] = []
        var inserted: [IndexPath] = []
        for change in diff {
            switch change {
            case .remove(let offset, _, _): removed.append(IndexPath(row: offset, section: 0))
            case .insert(let offset, _, _): inserted.append(IndexPath(row: offset, section: 0))
            }
        }
        if width > 0 {
            for ip in inserted where heights[next[ip.row]] == nil {
                heights[next[ip.row]] = measure(ip.row)
            }
        }
        UIView.performWithoutAnimation {
            table.beginUpdates()
            if !removed.isEmpty { table.deleteRows(at: removed, with: .none) }
            if !inserted.isEmpty { table.insertRows(at: inserted, with: .none) }
            table.endUpdates()
        }
        if contentChanged { refreshVisible() }

        guard positioned else { return }
        if pinned {
            followChange()
        } else {
            clampScrollIfPastEnd()
        }
    }

    private func refreshVisible() {
        guard let table = tableView, let visiblePaths = table.indexPathsForVisibleRows else { return }
        for ip in visiblePaths {
            guard ip.row < ids.count, let cell = table.cellForRow(at: ip) as? IOSTranscriptCell else { continue }
            cell.show(rowView(ip.row, reporting: true), rowID: ids[ip.row])
        }
    }

    private func load() {
        guard !loaded, width > 0, let table = tableView else { return }
        loaded = true
        let canReuseWarm = hasWarmHeights && abs(measuredWidth - width) < 0.5 && !heights.isEmpty
        hasWarmHeights = false
        measuredWidth = width
        if !ids.isEmpty {
            if canReuseWarm {
                for i in ids.indices where heights[ids[i]] == nil && estimated[ids[i]] == nil {
                    heights[ids[i]] = measure(i)
                }
            } else {
                prime()
            }
        }
        UIView.performWithoutAnimation {
            table.reloadData()
            table.layoutIfNeeded()
        }
        if !ids.isEmpty {
            if let restoreY = pendingRestoredScrollY {
                pendingRestoredScrollY = nil
                positioned = true
                settlesUntil = Date().addingTimeInterval(0.15)
                setOffsetY(clampedY(restoreY))
            } else if pinned {
                positioned = true
                settlesUntil = Date().addingTimeInterval(0.35)
                scrollToEnd(animated: false)
            }
            scheduleRefine()
        }
    }

    /// Measures only the bottom ~1.5 viewports synchronously so opening even a 200-turn conversation lands
    /// at the exact bottom in a single frame with zero blank flash.
    private func prime(previous: [AnyHashable: CGFloat] = [:]) {
        heights.removeAll(keepingCapacity: true)
        estimated.removeAll(keepingCapacity: true)
        refined.removeAll(keepingCapacity: true)
        guard width > 0, !ids.isEmpty else { return }
        measuredWidth = width
        let screen = max(tableView?.bounds.height ?? 0, 700)
        var total: CGFloat = 0
        var i = ids.count - 1
        while i >= 0 && (total < screen * 1.5 || ids.count - 1 - i < 8) {
            let h = measure(i)
            heights[ids[i]] = h
            total += h
            i -= 1
        }
        let count = max(1, ids.count - 1 - i)
        estimate = max(24, total / CGFloat(count))
        if i >= 0 {
            for j in 0...i {
                estimated[ids[j]] = previous[ids[j]] ?? estimate
            }
        }
    }

    private func scheduleRefine(after delay: TimeInterval = 0.05) {
        guard !refineScheduled, !estimated.isEmpty else { return }
        refineScheduled = true
        DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self] in
            self?.refineStep()
        }
    }

    /// Bounded lookahead refinement: only pre-measures a small horizon of rows right above the current viewport
    /// (18 rows normally, 8 in Eco mode) instead of burning CPU measuring 200 offscreen rows the user never scrolls to.
    /// Stops completely with 0 idle wakeups once the nearby horizon is warm; resumes lazily if the user scrolls up.
    private func refineStep() {
        refineScheduled = false
        guard !estimated.isEmpty, width > 0, let table = tableView else { return }
        let power = IOSPowerPolicy.shared
        guard power.isActive else { return }
        // Don't compete with active touch scrolling or display-link glide
        if userInteracting || follower != nil || Date().timeIntervalSince(lastUserScroll) < 0.25 {
            scheduleRefine(after: 0.25)
            return
        }
        let topVisible = table.indexPathsForVisibleRows?.map(\.row).min() ?? max(0, ids.count - 1)
        let horizonFloor = max(0, topVisible - power.refineLookaheadRows)
        let budget = Date().addingTimeInterval(power.isEcoMode ? 0.0025 : 0.004)
        var measuredAny = false
        var remainingInHorizon = false
        var i = min(ids.count - 1, topVisible)
        while i >= horizonFloor {
            let id = ids[i]
            if estimated[id] != nil && refined[id] == nil {
                if Date() >= budget {
                    remainingInHorizon = true
                    break
                }
                refined[id] = measure(i)
                measuredAny = true
            }
            i -= 1
        }
        if !remainingInHorizon {
            if !refined.isEmpty { applyRefined() }
            // Done for current horizon: 0 idle wakeups until user scrolls higher!
        } else {
            if measuredAny && refined.count >= 6 { applyRefined() }
            scheduleRefine(after: power.refineSliceDelay)
        }
    }

    private func applyRefined() {
        guard let table = tableView else { return }
        let currentTop = table.contentOffset.y + table.contentInset.top
        var aboveDelta: CGFloat = 0
        var changed = false
        for (id, h) in refined {
            guard let old = estimated.removeValue(forKey: id) else { continue }
            heights[id] = h
            if abs(h - old) >= 0.5 {
                changed = true
                if !pinned, let row = indexOf[id] {
                    let rect = table.rectForRow(at: IndexPath(row: row, section: 0))
                    if rect.maxY <= currentTop + 0.5 {
                        aboveDelta += (h - old)
                    }
                }
            }
        }
        refined.removeAll(keepingCapacity: true)
        guard changed else { return }
        UIView.performWithoutAnimation {
            table.beginUpdates()
            table.endUpdates()
            if pinned {
                setOffsetY(endY)
            } else if abs(aboveDelta) >= 0.5 {
                setOffsetY(clampedY(table.contentOffset.y + aboveDelta))
            }
        }
    }

    // MARK: - Live dynamic row heights

    private func reportHeight(_ raw: CGFloat, for id: AnyHashable) {
        let h = max(1, ceil(raw))
        let prev = heights[id] ?? estimated[id]
        if let prev, abs(prev - h) < 0.5 { return }
        pendingHeights[id] = h
        guard !heightFlushScheduled else { return }
        heightFlushScheduled = true
        DispatchQueue.main.async { [weak self] in
            self?.flushHeights()
        }
    }

    private func flushHeights() {
        heightFlushScheduled = false
        guard !pendingHeights.isEmpty, let table = tableView else { return }
        let updates = pendingHeights
        pendingHeights.removeAll(keepingCapacity: true)

        let currentTop = table.contentOffset.y + table.contentInset.top
        var aboveDelta: CGFloat = 0
        var changed = false

        for (id, h) in updates {
            guard let row = indexOf[id] else { continue }
            let old = heights[id] ?? estimated[id] ?? estimate
            estimated.removeValue(forKey: id)
            refined.removeValue(forKey: id)
            guard abs(old - h) >= 0.5 else {
                heights[id] = h
                continue
            }
            heights[id] = h
            changed = true
            if !pinned {
                let rect = table.rectForRow(at: IndexPath(row: row, section: 0))
                if rect.maxY <= currentTop + 0.5 {
                    aboveDelta += (h - old)
                }
            }
        }

        guard changed else { return }
        UIView.performWithoutAnimation {
            table.beginUpdates()
            table.endUpdates()
            if !pinned && abs(aboveDelta) >= 0.5 {
                setOffsetY(clampedY(table.contentOffset.y + aboveDelta))
            }
        }
        if positioned && pinned && !userInteracting {
            followChange()
        } else if !userInteracting {
            clampScrollIfPastEnd()
        }
    }

    // MARK: - Insets & geometry

    func apply(insets: EdgeInsets) {
        guard let table = tableView else { return }
        let next = UIEdgeInsets(top: insets.top, left: 0, bottom: insets.bottom, right: 0)
        let old = table.contentInset
        guard abs(old.top - next.top) >= 0.5 || abs(old.bottom - next.bottom) >= 0.5 else { return }
        let wasPinned = pinned
        let prevY = table.contentOffset.y
        table.contentInset = next
        table.verticalScrollIndicatorInsets = UIEdgeInsets(top: insets.top, left: 0, bottom: insets.bottom, right: 0)
        if positioned && wasPinned && !userInteracting {
            if follower == nil {
                if Date() < settlesUntil {
                    setOffsetY(endY)
                } else {
                    followChange()
                }
            }
        } else if !positioned && !ids.isEmpty {
            // Keep top aligned until first load finishes
            setOffsetY(clampedY(prevY))
        }
    }

    private func layoutChanged() {
        guard let table = tableView else { return }
        let w = table.bounds.width
        let h = table.bounds.height
        guard w > 0, h > 0 else { return }
        if !loaded {
            load()
            return
        }
        if abs(w - measuredWidth) >= 0.5 {
            measuredWidth = w
            scheduleRemeasure()
        }
        if abs(h - lastViewportHeight) >= 0.5 {
            lastViewportHeight = h
            if positioned && pinned && !userInteracting && follower == nil {
                setOffsetY(endY)
            }
        }
    }

    func invalidateHeights() {
        scheduleRemeasure()
    }

    private func scheduleRemeasure() {
        guard !remeasureScheduled else { return }
        remeasureScheduled = true
        DispatchQueue.main.async { [weak self] in
            self?.remeasureAll()
        }
    }

    private func remeasureAll() {
        remeasureScheduled = false
        guard let table = tableView, width > 0, !ids.isEmpty else { return }
        let prev = heights
        prime(previous: prev)
        UIView.performWithoutAnimation {
            table.reloadData()
            table.layoutIfNeeded()
            if pinned { setOffsetY(endY) }
        }
        scheduleRefine()
    }

    // MARK: - 120Hz critically-damped spring scrolling

    private var minY: CGFloat { -(tableView?.contentInset.top ?? 0) }
    private var endY: CGFloat {
        guard let table = tableView else { return 0 }
        return max(minY, table.contentSize.height + table.contentInset.bottom - table.bounds.height)
    }

    private func clampedY(_ y: CGFloat) -> CGFloat {
        min(max(y, minY), endY)
    }

    private func setOffsetY(_ y: CGFloat) {
        guard let table = tableView else { return }
        if abs(table.contentOffset.y - y) >= 0.25 {
            table.contentOffset = CGPoint(x: 0, y: y)
        }
    }

    private func clampScrollIfPastEnd() {
        guard let table = tableView else { return }
        if table.contentOffset.y > endY + 1 {
            setOffsetY(endY)
        }
    }

    func followEnd() {
        setPinned(true)
        scrollToEnd(animated: true)
    }

    private func followChange() {
        let animated = Date() >= settlesUntil
        scrollToEnd(animated: animated)
    }

    private func scrollToEnd(animated: Bool) {
        guard let table = tableView else { return }
        let target = endY
        if animated && positioned && !Platform.reduceMotion {
            guard follower == nil, abs(table.contentOffset.y - target) >= 0.5 else { return }
            startFollowing()
        } else {
            stopFollowing()
            guard abs(table.contentOffset.y - target) >= 0.5 else { return }
            setOffsetY(target)
        }
    }

    private var follower: CADisplayLink?
    private var followY: CGFloat = 0
    private var followVelocity: CGFloat = 0
    private var followLastStamp: CFTimeInterval = 0
    /// Critically damped spring stiffness (rad/s): settles cleanly in ~0.22s with zero overshoot at 120Hz.
    private static let followOmega: CGFloat = 20

    private func startFollowing() {
        guard let table = tableView else { return }
        followY = table.contentOffset.y
        followVelocity = 0
        followLastStamp = 0
        let link = CADisplayLink(target: self, selector: #selector(followStep(_:)))
        link.preferredFrameRateRange = IOSPowerPolicy.shared.springFrameRateRange
        link.add(to: .main, forMode: .common)
        follower = link
    }

    private func stopFollowing() {
        follower?.invalidate()
        follower = nil
        followVelocity = 0
        followLastStamp = 0
    }

    @objc private func followStep(_ link: CADisplayLink) {
        guard tableView != nil, pinned, !userInteracting else {
            stopFollowing()
            return
        }
        let target = endY
        let dt: CGFloat
        if followLastStamp == 0 {
            dt = 1.0 / 120.0
        } else {
            dt = CGFloat(min(max(link.timestamp - followLastStamp, 1.0 / 240.0), 1.0 / 20.0))
        }
        followLastStamp = link.timestamp

        let x = followY - target
        if abs(x) < 0.5 && abs(followVelocity) < 8 {
            setOffsetY(target)
            stopFollowing()
            return
        }
        let w = Self.followOmega
        let expTerm = exp(-w * dt)
        let nextX = (x + (followVelocity + w * x) * dt) * expTerm
        followVelocity = (followVelocity - (followVelocity + w * x) * w * dt) * expTerm
        followY = target + nextX
        setOffsetY(clampedY(followY))
    }

    // MARK: - UIScrollViewDelegate (finger touch yields immediately)

    func scrollViewWillBeginDragging(_ scrollView: UIScrollView) {
        userInteracting = true
        lastUserScroll = Date()
        stopFollowing()
    }

    func scrollViewDidScroll(_ scrollView: UIScrollView) {
        guard positioned else { return }
        let atEnd = scrollView.contentOffset.y >= endY - Self.repinDistance
        if userInteracting {
            lastUserScroll = Date()
            if pinned != atEnd { setPinned(atEnd) }
        } else if !pinned && atEnd && follower == nil {
            setPinned(true)
        }
    }

    func scrollViewDidEndDragging(_ scrollView: UIScrollView, willDecelerate decelerate: Bool) {
        if !decelerate {
            userInteracting = false
            lastUserScroll = Date()
            setPinned(scrollView.contentOffset.y >= endY - Self.repinDistance)
            if !estimated.isEmpty { scheduleRefine(after: 0.08) }
        }
    }

    func scrollViewDidEndDecelerating(_ scrollView: UIScrollView) {
        userInteracting = false
        lastUserScroll = Date()
        setPinned(scrollView.contentOffset.y >= endY - Self.repinDistance)
        if !estimated.isEmpty { scheduleRefine(after: 0.08) }
    }

    func scrollViewShouldScrollToTop(_ scrollView: UIScrollView) -> Bool {
        stopFollowing()
        setPinned(false)
        return true
    }

    func scrollViewDidScrollToTop(_ scrollView: UIScrollView) {
        setPinned(scrollView.contentOffset.y >= endY - Self.repinDistance)
    }

    private func setPinned(_ value: Bool) {
        guard pinned != value else { return }
        pinned = value
        publishPinned(value)
    }
}
#endif
