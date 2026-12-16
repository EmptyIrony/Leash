#if os(iOS)
import SwiftUI
import UIKit

extension IOSTranscriptCoordinator {
    // MARK: - Live dynamic row heights

    func reportHeight(_ raw: CGFloat, for id: AnyHashable) {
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

    func flushHeights() {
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

    func layoutChanged() {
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

    func scheduleRemeasure() {
        guard !remeasureScheduled else { return }
        remeasureScheduled = true
        DispatchQueue.main.async { [weak self] in
            self?.remeasureAll()
        }
    }

    func remeasureAll() {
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

    var minY: CGFloat { -(tableView?.contentInset.top ?? 0) }
    var endY: CGFloat {
        guard let table = tableView else { return 0 }
        return max(minY, table.contentSize.height + table.contentInset.bottom - table.bounds.height)
    }

    func clampedY(_ y: CGFloat) -> CGFloat {
        min(max(y, minY), endY)
    }

    func setOffsetY(_ y: CGFloat) {
        guard let table = tableView else { return }
        if abs(table.contentOffset.y - y) >= 0.25 {
            table.contentOffset = CGPoint(x: 0, y: y)
        }
    }

    func clampScrollIfPastEnd() {
        guard let table = tableView else { return }
        if table.contentOffset.y > endY + 1 {
            setOffsetY(endY)
        }
    }

    func followEnd() {
        setPinned(true)
        scrollToEnd(animated: true)
    }

    func followChange() {
        let animated = Date() >= settlesUntil
        scrollToEnd(animated: animated)
    }

    func scrollToEnd(animated: Bool) {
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


    func startFollowing() {
        guard let table = tableView else { return }
        followY = table.contentOffset.y
        followVelocity = 0
        followLastStamp = 0
        let link = CADisplayLink(target: self, selector: #selector(followStep(_:)))
        link.preferredFrameRateRange = IOSPowerPolicy.shared.springFrameRateRange
        link.add(to: .main, forMode: .common)
        follower = link
    }

    func stopFollowing() {
        follower?.invalidate()
        follower = nil
        followVelocity = 0
        followLastStamp = 0
    }

    @objc func followStep(_ link: CADisplayLink) {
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
        checkNearTop(scrollView)
    }

    func scrollViewDidEndDragging(_ scrollView: UIScrollView, willDecelerate decelerate: Bool) {
        if !decelerate {
            userInteracting = false
            lastUserScroll = Date()
            setPinned(scrollView.contentOffset.y >= endY - Self.repinDistance)
            checkNearTop(scrollView)
            if !estimated.isEmpty { scheduleRefine(after: 0.08) }
        }
    }

    func scrollViewDidEndDecelerating(_ scrollView: UIScrollView) {
        userInteracting = false
        lastUserScroll = Date()
        setPinned(scrollView.contentOffset.y >= endY - Self.repinDistance)
        checkNearTop(scrollView)
        if !estimated.isEmpty { scheduleRefine(after: 0.08) }
    }

    func scrollViewShouldScrollToTop(_ scrollView: UIScrollView) -> Bool {
        stopFollowing()
        setPinned(false)
        return true
    }

    func scrollViewDidScrollToTop(_ scrollView: UIScrollView) {
        setPinned(scrollView.contentOffset.y >= endY - Self.repinDistance)
        checkNearTop(scrollView)
    }

    func checkNearTop(_ scrollView: UIScrollView) {
        guard positioned, !pinned, !ids.isEmpty else { return }
        let topDistance = scrollView.contentOffset.y + scrollView.contentInset.top
        if topDistance <= 350 {
            onNearTop?()
        }
    }

    /// Captures the first visible non-loader row and its offset from the viewport top so prepending older history stays locked in place.
    func captureAnchor(old: [AnyHashable], nextSet: Set<AnyHashable>) -> (id: AnyHashable, offset: CGFloat)? {
        guard let table = tableView, let visible = table.indexPathsForVisibleRows?.sorted() else { return nil }
        let top = table.contentOffset.y + table.contentInset.top
        for ip in visible where ip.row < old.count {
            let id = old[ip.row]
            if id == loaderRowID || !nextSet.contains(id) { continue }
            return (id, table.rectForRow(at: ip).minY - top)
        }
        return nil
    }

    func restoreAnchor(_ anchor: (id: AnyHashable, offset: CGFloat)?) {
        guard let table = tableView else { return }
        guard let anchor, let row = indexOf[anchor.id] else {
            clampScrollIfPastEnd()
            return
        }
        let targetY = table.rectForRow(at: IndexPath(row: row, section: 0)).minY - anchor.offset - table.contentInset.top
        setOffsetY(clampedY(targetY))
    }

    func setPinned(_ value: Bool) {
        guard pinned != value else { return }
        pinned = value
        publishPinned(value)
    }
}

#endif
