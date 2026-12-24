#if os(iOS)
import SwiftUI
import UIKit

@MainActor
final class IOSTranscriptCoordinator: NSObject, UITableViewDataSource, UITableViewDelegate {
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

    /// Shared across navigation pushes/pops so reopening a recent conversation restores heights and scroll in <1ms.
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

    static var conversationCache: [AnyHashable: ConversationSnapshot] = [:]

    static func trimSnapshots() {
        if conversationCache.count > 4 {
            let keep = conversationCache.sorted { $0.value.stamp > $1.value.stamp }.prefix(4)
            conversationCache = Dictionary(uniqueKeysWithValues: keep.map { ($0.key, $0.value) })
        }
    }

    weak var controller: IOSTranscriptViewController?
    var tableView: UITableView? { controller?.tableView }

    var ids: [AnyHashable] = []
    var indexOf: [AnyHashable: Int] = [:]
    var heights: [AnyHashable: CGFloat] = [:]
    var estimated: [AnyHashable: CGFloat] = [:]
    var estimate: CGFloat = 110
    var measuredWidth: CGFloat = 0
    var lastViewportHeight: CGFloat = 0
    var viewport: TranscriptScrollGeometry.Viewport?
    var targetInsets = UIEdgeInsets.zero

    let sizer: UIHostingController<AnyView> = {
        let h = UIHostingController(rootView: AnyView(EmptyView()))
        h.sizingOptions = []
        h.safeAreaRegions = []
        return h
    }()

    var pinned = true
    var positioned = false
    var loaded = false
    var hasWarmHeights = false
    var pendingRestoredScrollY: CGFloat?
    var pendingHeights: [AnyHashable: CGFloat] = [:]
    var refined: [AnyHashable: CGFloat] = [:]
    var heightFlushScheduled = false
    var refineScheduled = false
    var remeasureScheduled = false
    var settlesUntil = Date.distantPast
    var userInteracting = false
    var lastUserScroll = Date.distantPast
    var conversation: AnyHashable?
    var conversationSet = false

    static let repinDistance: CGFloat = 32

    var follower: CADisplayLink?
    var followY: CGFloat = 0
    var followVelocity: CGFloat = 0
    var followLastStamp: CFTimeInterval = 0
    /// Critically damped spring stiffness (rad/s): settles cleanly in ~0.22s with zero overshoot at 120Hz.
    static let followOmega: CGFloat = 20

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

    func saveSnapshot() {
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

    var width: CGFloat { tableView?.bounds.width ?? 0 }

    func rowView(_ index: Int, reporting: Bool) -> AnyView {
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

    func measure(_ index: Int) -> CGFloat {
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
        let nextSet = Set(next)
        let anchor = (loaded && positioned && !pinned && !old.isEmpty && !next.isEmpty) ? captureAnchor(old: old, nextSet: nextSet) : nil
        ids = next
        content = rows
        indexOf = Dictionary(next.enumerated().map { ($0.element, $0.offset) }, uniquingKeysWith: { _, latest in latest })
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

        for id in heights.keys where !nextSet.contains(id) { heights.removeValue(forKey: id) }
        for id in estimated.keys where !nextSet.contains(id) { estimated.removeValue(forKey: id) }
        for id in refined.keys where !nextSet.contains(id) { refined.removeValue(forKey: id) }
        for id in pendingHeights.keys where !nextSet.contains(id) { pendingHeights.removeValue(forKey: id) }

        // Pure end-append fast path: avoid rebuilding every visible cell on screen, but refresh the previous
        // last row (whose `live` state, `liveLine`, or `isLast` padding may have changed) and any active row
        // (e.g. the live ActivityRow header).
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
            var toRefresh: Set<Int> = []
            if !old.isEmpty { toRefresh.insert(old.count - 1) }
            for id in activeRowIDs {
                if let idx = indexOf[id], idx < old.count { toRefresh.insert(idx) }
            }
            refreshVisible(rows: toRefresh)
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
            if positioned && !pinned { restoreAnchor(anchor) }
        }
        if contentChanged { refreshVisible() }

        guard positioned else { return }
        if pinned { followChange() }
    }

    func refreshVisible() {
        guard let table = tableView, let visiblePaths = table.indexPathsForVisibleRows else { return }
        for ip in visiblePaths {
            guard ip.row < ids.count, let cell = table.cellForRow(at: ip) as? IOSTranscriptCell else { continue }
            cell.show(rowView(ip.row, reporting: true), rowID: ids[ip.row])
        }
    }

    func refreshVisible(rows targetRows: Set<Int>) {
        guard let table = tableView, !targetRows.isEmpty, let visiblePaths = table.indexPathsForVisibleRows else { return }
        for ip in visiblePaths where targetRows.contains(ip.row) {
            guard ip.row < ids.count, let cell = table.cellForRow(at: ip) as? IOSTranscriptCell else { continue }
            cell.show(rowView(ip.row, reporting: true), rowID: ids[ip.row])
        }
    }

    func load() {
        guard !loaded, width > 0, let table = tableView else { return }
        loaded = true
        lastViewportHeight = table.bounds.height
        applyResolvedInsetsImmediately()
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
    func prime(previous: [AnyHashable: CGFloat] = [:]) {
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

    func scheduleRefine(after delay: TimeInterval = 0.05) {
        guard !refineScheduled, !estimated.isEmpty else { return }
        refineScheduled = true
        DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self] in
            self?.refineStep()
        }
    }

    /// Bounded lookahead refinement: only pre-measures a small horizon of rows right above the current viewport
    /// (18 rows normally, 8 in Eco mode) instead of burning CPU measuring 200 offscreen rows the user never scrolls to.
    /// Stops completely with 0 idle wakeups once the nearby horizon is warm; resumes lazily if the user scrolls up.
    func refineStep() {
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

    func applyRefined() {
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

}
#endif
