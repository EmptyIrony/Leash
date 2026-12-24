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

    func apply(viewport nextViewport: TranscriptScrollGeometry.Viewport) {
        viewport = nextViewport
        reconcileInsets()
    }

    func applyResolvedInsetsImmediately() {
        guard let table = tableView, let viewport else { return }
        let resolved = TranscriptScrollGeometry.effectiveInsets(for: viewport, tableHeight: table.bounds.height)
        let next = UIEdgeInsets(top: resolved.top, left: 0, bottom: resolved.bottom, right: 0)
        targetInsets = next
        applyLiveInsets(next, on: table)
    }

    func applyLiveInsets(_ insets: UIEdgeInsets, on table: UITableView) {
        if abs(table.contentInset.top - insets.top) >= 0.25 || abs(table.contentInset.bottom - insets.bottom) >= 0.25 {
            table.contentInset = insets
            table.verticalScrollIndicatorInsets = insets
        }
    }

    func commitTargetInsets(on table: UITableView) {
        guard viewport != nil else { return }
        applyLiveInsets(targetInsets, on: table)
    }

    func reconcileInsets() {
        guard let table = tableView, let viewport else { return }
        let resolved = TranscriptScrollGeometry.effectiveInsets(for: viewport, tableHeight: table.bounds.height)
        let next = UIEdgeInsets(top: resolved.top, left: 0, bottom: resolved.bottom, right: 0)
        let targetChanged = abs(targetInsets.top - next.top) >= 0.5 || abs(targetInsets.bottom - next.bottom) >= 0.5
        let liveChanged = abs(table.contentInset.top - next.top) >= 0.5 || abs(table.contentInset.bottom - next.bottom) >= 0.5
        guard targetChanged || (follower == nil && liveChanged) else { return }

        let wasPinned = pinned
        let prevY = table.contentOffset.y
        targetInsets = next

        let targetEnd = endY
        let canAnimate = positioned && !ids.isEmpty && !userInteracting && Date() >= settlesUntil && !Platform.reduceMotion

        if canAnimate && prevY > targetEnd + 0.5 {
            // Bottom inset shrank (e.g. keyboard closing, tray dismissing, composer shrinking) or top inset grew on a
            // short chat: hold enough temporary bottom inset so UIScrollView does not snap contentOffset ahead of the
            // 120Hz spring glide down to targetEnd.
            if !wasPinned { setPinned(true) }
            let holdBottom = TranscriptScrollGeometry.glideBottomInset(
                offsetY: prevY,
                contentHeight: table.contentSize.height,
                tableHeight: table.bounds.height,
                targetBottomInset: next.bottom
            )
            applyLiveInsets(UIEdgeInsets(top: next.top, left: 0, bottom: holdBottom, right: 0), on: table)
            if follower == nil { startFollowing() }
            return
        }

        if follower == nil || next.bottom >= table.contentInset.bottom {
            applyLiveInsets(next, on: table)
        } else {
            let holdBottom = TranscriptScrollGeometry.glideBottomInset(
                offsetY: prevY,
                contentHeight: table.contentSize.height,
                tableHeight: table.bounds.height,
                targetBottomInset: next.bottom
            )
            applyLiveInsets(UIEdgeInsets(top: next.top, left: 0, bottom: holdBottom, right: 0), on: table)
        }

        if positioned && wasPinned && !userInteracting {
            if follower == nil {
                if Date() < settlesUntil || Platform.reduceMotion {
                    setOffsetY(targetEnd)
                } else {
                    followChange()
                }
            }
        } else if positioned && !userInteracting {
            clampScrollIfPastEnd()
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
            reconcileInsets()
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
        stopFollowing()
        applyResolvedInsetsImmediately()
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

    var activeInsets: TranscriptScrollGeometry.VerticalInsets {
        if viewport != nil {
            return TranscriptScrollGeometry.VerticalInsets(top: targetInsets.top, bottom: targetInsets.bottom)
        }
        let current = tableView?.contentInset ?? .zero
        return TranscriptScrollGeometry.VerticalInsets(top: current.top, bottom: current.bottom)
    }

    var minY: CGFloat { TranscriptScrollGeometry.minY(topInset: activeInsets.top) }
    var endY: CGFloat {
        guard let table = tableView else { return 0 }
        return TranscriptScrollGeometry.endY(contentHeight: table.contentSize.height, tableHeight: table.bounds.height, insets: activeInsets)
    }

    func clampedY(_ y: CGFloat) -> CGFloat {
        guard let table = tableView else { return y }
        return TranscriptScrollGeometry.clampedY(y, contentHeight: table.contentSize.height, tableHeight: table.bounds.height, insets: activeInsets)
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
        let wasFollowing = follower != nil
        follower?.invalidate()
        follower = nil
        followVelocity = 0
        followLastStamp = 0
        if wasFollowing, let table = tableView {
            commitTargetInsets(on: table)
        }
    }

    @objc func followStep(_ link: CADisplayLink) {
        guard let table = tableView, pinned, !userInteracting else {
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
            commitTargetInsets(on: table)
            stopFollowing()
            return
        }
        let w = Self.followOmega
        let expTerm = exp(-w * dt)
        let nextX = (x + (followVelocity + w * x) * dt) * expTerm
        followVelocity = (followVelocity - (followVelocity + w * x) * w * dt) * expTerm
        followY = target + nextX

        let nextY = max(minY, followY)
        if nextY > target + 0.25 {
            let stepBottom = TranscriptScrollGeometry.glideBottomInset(
                offsetY: nextY,
                contentHeight: table.contentSize.height,
                tableHeight: table.bounds.height,
                targetBottomInset: targetInsets.bottom
            )
            let stepInsets = UIEdgeInsets(top: targetInsets.top, left: 0, bottom: stepBottom, right: 0)
            if stepBottom > table.contentInset.bottom {
                applyLiveInsets(stepInsets, on: table)
                setOffsetY(nextY)
            } else {
                setOffsetY(nextY)
                applyLiveInsets(stepInsets, on: table)
            }
        } else {
            commitTargetInsets(on: table)
            setOffsetY(clampedY(nextY))
        }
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
