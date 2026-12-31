import AppKit
import QuartzCore
import SwiftUI
import WebKit

extension MacTranscriptCoordinator {
    // MARK: heights

    /// A cell's content laid out at a height other than the one measured (streaming text, an image loaded, a row
    /// expanded): applied on the next main-queue turn, outside the layout pass that reported it.
    func reportHeight(_ reported: CGFloat, for id: AnyHashable) {
        let h = max(1, ceil(reported))
        guard let known = heights[id] ?? estimated[id] else { return }
        guard abs(known - h) >= 0.5 else { pendingHeights[id] = nil; return }
        pendingHeights[id] = h
        guard !heightFlushScheduled else { return }
        heightFlushScheduled = true
        DispatchQueue.main.async { [weak self] in self?.flushHeights() }
    }

    func flushHeights() {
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
    func applyHeights(_ updates: [(Int, CGFloat)]) {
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
    func primeHeights(prebuild: Bool = false) {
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
        while i >= 0 && (total < screen * 1.05 || ids.count - 1 - i < 5) {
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

    func scheduleRefine(after delay: TimeInterval = 0.05) {
        guard !refineScheduled, !estimated.isEmpty else { return }
        refineScheduled = true
        DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self] in self?.refineStep() }
    }

    /// Estimated rows measured, nearest the end first, a few ms at a time between frames and never under a person's
    /// scroll. Four rows a step every 30 ms kept the main thread busy for most of a second after opening a long
    /// conversation, and the switch's own updates (attach result, chat header) waited behind it.
    func refineStep() {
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
    func applyRefined() {
        let updates = refined.compactMap { id, h in estimated[id] != nil ? indexOf[id].map { ($0, h) } : nil }
        refined.removeAll()
        applyHeights(updates)
    }

    func fadeInIfPending() {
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
    func initialLoad() {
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
    func remeasureAll() {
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

    func setLiveResizing(_ live: Bool) {
        let ended = liveResizing && !live
        liveResizing = live
        if ended, loaded, abs(effectiveWidth(width) - effectiveWidth(measuredWidth)) >= 0.5 {
            remeasureAll()
        }
    }

    func layoutChanged() {
        guard let scroll = scrollView else { return }
        let w = width
        let clipHeight = scroll.contentView.bounds.height
        guard w > 0, clipHeight > 0 else { return }
        syncColumnWidth()
        if !loaded {
            initialLoad()
        } else if abs(effectiveWidth(w) - effectiveWidth(measuredWidth)) >= 0.5 {
            ScrollDebug.log("mac width \(Int(measuredWidth)) -> \(Int(w)) liveResize=\(scroll.inLiveResize || liveResizing)")
            if scroll.inLiveResize || liveResizing {
                // on-screen rows report their new heights themselves; the rest are measured when the resize ends
                if pinned { scrollToEnd(animated: false) }
            } else if !remeasureScheduled {
                remeasureScheduled = true
                DispatchQueue.main.async { [weak self] in self?.remeasureAll() }
            }
        } else {
            measuredWidth = w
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
    var contentHeight: CGFloat {
        guard let table = tableView, !ids.isEmpty else { return 0 }
        return table.rect(ofRow: ids.count - 1).maxY
    }

    var distanceToEnd: CGFloat {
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
    var endY: CGFloat {
        guard let scroll = scrollView else { return 0 }
        return max(-scroll.contentInsets.top, contentHeight + scroll.contentInsets.bottom - scroll.contentView.bounds.height)
    }

    /// Keeps the end in view after something changed there by itself (not a person asking for it).
    func followChange() {
        scrollToEnd(animated: Date() >= settlesUntil)
    }

    /// Animated: the end follower takes over, or keeps going if it already is; otherwise a jump.
    func scrollToEnd(animated: Bool) {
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

    func setOrigin(_ y: CGFloat) {
        guard let scroll = scrollView else { return }
        let clip = scroll.contentView
        clip.setBoundsOrigin(NSPoint(x: clip.bounds.origin.x, y: y))
        scroll.reflectScrolledClipView(clip)
        lastLiveScrollY = clip.bounds.origin.y
    }

    // MARK: end follower

    // A critically damped spring pulling the clip view toward the end, stepped on the display link. The end is re-read
    // every frame, so a row arriving or growing mid-glide (the echo's live row right after a send, streamed text)
    // carries the motion on at its current speed. Chained NSAnimationContext scrolls each eased out to rest and
    // started again from zero: slide, stop, slide.

    func startFollowing() {
        guard let scroll = scrollView else { return }
        followY = scroll.contentView.bounds.origin.y
        followVelocity = 0
        followLastStamp = 0
        let link = scroll.displayLink(target: self, selector: #selector(followStep(_:)))
        let screenFPS = Float(scroll.window?.screen?.maximumFramesPerSecond ?? NSScreen.main?.maximumFramesPerSecond ?? 120)
        let maxFPS = max(screenFPS, 60)
        link.preferredFrameRateRange = CAFrameRateRange(minimum: min(80, maxFPS), maximum: maxFPS, preferred: maxFPS)
        link.add(to: .main, forMode: .common)
        follower = link
    }

    func stopFollowing() {
        follower?.invalidate()
        follower = nil
        followVelocity = 0
    }

    @objc func followStep(_ link: CADisplayLink) {
        guard let scroll = scrollView, pinned else { stopFollowing(); return }
        // something else moved the clip view (a jump, a clamp after the content shrank): go on from there
        let current = scroll.contentView.bounds.origin.y
        if abs(current - followY) >= 1 { followY = current }
        let fallbackStep = link.targetTimestamp > link.timestamp ? (link.targetTimestamp - link.timestamp) : (1.0 / 120.0)
        let rawDt = followLastStamp == 0 ? fallbackStep : (link.timestamp - followLastStamp)
        let dt = CGFloat(min(max(rawDt, 1.0 / 360.0), 1.0 / 30.0))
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

    /// The first non-loader row at the top of the visible area and how far its top sits from there.
    func captureAnchor() -> (id: AnyHashable, offset: CGFloat)? {
        guard let table = tableView, let scroll = scrollView, !ids.isEmpty else { return nil }
        let top = scroll.contentView.bounds.minY + scroll.contentInsets.top
        var r = table.row(at: NSPoint(x: 1, y: max(top, 0)))
        if r < 0 { r = 0 }
        while r < ids.count && ids[r] == loaderRowID { r += 1 }
        guard r >= 0, r < ids.count else { return nil }
        return (ids[r], table.rect(ofRow: r).minY - top)
    }

    /// Puts the anchored row back where it was on screen after rows or heights above it changed.
    func restoreAnchor(_ anchor: (id: AnyHashable, offset: CGFloat)?) {
        guard let anchor, let i = indexOf[anchor.id], let table = tableView, let scroll = scrollView else { return }
        let clip = scroll.contentView
        let rawY = table.rect(ofRow: i).minY - anchor.offset - scroll.contentInsets.top
        let minY = -scroll.contentInsets.top
        let y = min(max(rawY, minY), endY)
        guard abs(clip.bounds.origin.y - y) >= 0.5 else { return }
        stopFollowing()
        clip.setBoundsOrigin(NSPoint(x: clip.bounds.origin.x, y: y))
        scroll.reflectScrolledClipView(clip)
    }

    func setPinned(_ value: Bool) {
        guard pinned != value else { return }
        pinned = value
        publishPinned(value)
    }

    func userWillScroll() {
        stopFollowing()
        MainActor.assumeIsolated { threadProbe?.onUserScroll?() }
        if !refined.isEmpty { applyRefined() }   // scroll over the real heights already measured
    }

    func userDidScroll(_ event: NSEvent? = nil) {
        lastUserScroll = Date()
        setPinned(distanceToEnd <= Self.repinDistance)
        let scrollingUp = event.map { $0.scrollingDeltaY > 0 } ?? false
        checkNearTop(scrollingUp: scrollingUp)
    }

    @objc func liveScrolled(_ note: Notification) {
        lastUserScroll = Date()
        MainActor.assumeIsolated { threadProbe?.onUserScroll?() }
        setPinned(distanceToEnd <= Self.repinDistance)
        let currentY = scrollView?.contentView.bounds.minY ?? 0
        let movedUp = currentY < lastLiveScrollY - 0.5
        lastLiveScrollY = currentY
        checkNearTop(scrollingUp: movedUp)
    }

    func checkNearTop(scrollingUp: Bool = false) {
        guard positioned, !ids.isEmpty, let scroll = scrollView else { return }
        guard !pinned || scrollingUp else { return }
        let topDistance = scroll.contentView.bounds.minY + scroll.contentInsets.top
        if topDistance <= 300 {
            onNearTop?()
        }
    }

    @objc func boundsChanged(_ note: Notification) {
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

    func installWheelRouting() {
        guard wheelMonitor == nil else { return }
        wheelMonitor = NSEvent.addLocalMonitorForEvents(matching: .scrollWheel) { [weak self] event in
            let took = MainActor.assumeIsolated { self?.routeWheel(event) ?? false }
            return took ? nil : event
        }
    }

    /// True when the event went to the transcript (and must not be dispatched on).
    func routeWheel(_ event: NSEvent) -> Bool {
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
    func wheelBelongsToTranscript(_ event: NSEvent) -> Bool {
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
