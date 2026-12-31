import SwiftUI

extension ChatView {
    // Pinning is geometry-based and scrolls directly to the last rendered `ForEach` row ID: short conversations sit
    // at the top, long ones open at the bottom without `.defaultScrollAnchor(.bottom, for: .initialOffset)` fighting
    // `LazyVStack` height estimation, and growth (streaming, a tray appearing, the keyboard) keeps the end in view
    // only while pinned. All programmatic scrolling is coalesced asynchronously outside `onScrollGeometryChange` and
    // layout mutations so `LazyVStack` height estimation never re-enters into a layout/scroll loop.
    @ViewBuilder var scrollArea: some View {
        #if os(macOS)
        if macNativeTranscript { macScrollArea } else { swiftUIScrollArea }
        #else
        if iosNativeTranscript { iosScrollArea } else { swiftUIScrollArea }
        #endif
    }

    #if os(iOS)
    /// High-performance 120Hz native UITableView transcript for iPhone: cell recycling, cached heights,
    /// bottom-out priming, and critically-damped CADisplayLink follow without LazyVStack jitter.
    var iosScrollArea: some View {
        let rows = transcriptRows()
        let layoutVer = dynamicTypeSize.hashValue
        var hasher = Hasher()
        hasher.combine(store.structureVersion)
        hasher.combine(store.running)
        hasher.combine(store.loading)
        hasher.combine(store.hasMoreHistory)
        hasher.combine(store.loadingMoreHistory)
        hasher.combine(store.lastStopReason)
        hasher.combine(store.loadError)
        hasher.combine(store.lockedBy)
        hasher.combine(store.outgoing)
        hasher.combine(store.expandedGroups)
        hasher.combine(sendingSlow)
        hasher.combine(!permissionRequests.isEmpty)
        hasher.combine(model.isConnected)
        hasher.combine(store.isGemini)
        hasher.combine(ThoughtTranslator.shared.enabled)
        hasher.combine(ThoughtTranslator.shared.readinessVersion)
        hasher.combine(layoutVer)
        let rawHash = hasher.finalize()
        let contentVer = rawHash == 0 ? 1 : rawHash
        let lastIndex = rows.count - 1
        let activeRowIDs = Self.liveActiveRowIDs(in: rows, running: store.running)
        return GeometryReader { geo in
            IOSTranscriptList(
                ids: rows.map { AnyHashable($0.id) },
                content: { i in AnyView(iosRow(rows[i], isLast: i == lastIndex)) },
                pinned: $pinned,
                scrollToEndTick: iosScrollTick,
                layoutVersion: layoutVer,
                contentVersion: contentVer,
                conversation: AnyHashable(store.sessionId),
                activeRowIDs: activeRowIDs,
                loaderRowID: AnyHashable(TranscriptRow.ID.historyLoader),
                onNearTop: {
                    guard store.hasMoreHistory && !store.loadingMoreHistory else { return }
                    Task { await model.loadMoreHistory(store) }
                },
                viewport: TranscriptScrollGeometry.Viewport(
                    topSafeInset: geo.safeAreaInsets.top,
                    bottomSafeInset: geo.safeAreaInsets.bottom,
                    safeHeight: geo.size.height,
                    topPadding: 8,
                    bottomPadding: 6
                )
            )
            // Ignore both container bars and keyboard vertically so tableView spans the full height while
            // contentInset carries top/bottom safe areas + keyboard once (never double-counted).
            .ignoresSafeArea(.all, edges: .vertical)
        }
        .overlay {
            if rows.isEmpty {
                ScrollView {
                    VStack(alignment: .leading, spacing: 12) { transcriptPlaceholder }
                        .padding(.horizontal, 16)
                        .padding(.top, 8)
                }
                .scrollDismissesKeyboard(.interactively)
            }
        }
        .environment(\.embedAgent, store.agent)
        .environment(\.transcriptSession, store.sessionId)
        .overlay(alignment: .bottomTrailing) { jumpButton }
        .safeAreaBar(edge: .bottom, spacing: 0) { bottomControls }
    }

    func iosRow(_ row: TranscriptRow, isLast: Bool) -> some View {
        transcriptRow(row)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 16)
            .padding(.bottom, isLast ? 16 : 12)
    }
    #endif

    #if os(macOS)
    /// The transcript on the Mac: an NSTableView (MacTranscriptList) hosting the same row views, so every row has its
    /// measured height before it is placed and following the end is one animated scroll.
    var macScrollArea: some View {
        let rows = transcriptRows()
        let scaleStep = MacTextScale.shared.step
        let layoutVer = (scaleStep &* 100) &+ Int(sideMargin)
        var hasher = Hasher()
        hasher.combine(store.structureVersion)
        hasher.combine(store.running)
        hasher.combine(store.loading)
        hasher.combine(store.hasMoreHistory)
        hasher.combine(store.loadingMoreHistory)
        hasher.combine(store.lastStopReason)
        hasher.combine(store.loadError)
        hasher.combine(store.lockedBy)
        hasher.combine(store.outgoing)
        hasher.combine(store.expandedGroups)
        hasher.combine(sendingSlow)
        hasher.combine(!permissionRequests.isEmpty)
        hasher.combine(model.isConnected)
        hasher.combine(store.isGemini)
        hasher.combine(ThoughtTranslator.shared.enabled)
        hasher.combine(ThoughtTranslator.shared.readinessVersion)
        hasher.combine(layoutVer)
        let rawContentHash = hasher.finalize()
        let contentVer = rawContentHash == 0 ? 1 : rawContentHash
        let activeRowIDs = Self.liveActiveRowIDs(in: rows, running: store.running)
        return GeometryReader { geo in
            MacTranscriptList(
                ids: rows.map { AnyHashable($0.id) },
                content: { i in AnyView(macRow(rows[i], before: i + 1 < rows.count ? rows[i + 1] : nil)) },
                pinned: $pinned,
                scrollToEndTick: macScrollTick,
                layoutVersion: layoutVer,
                contentVersion: contentVer,
                conversation: AnyHashable(store.sessionId),
                activeRowIDs: activeRowIDs,
                loaderRowID: AnyHashable(TranscriptRow.ID.historyLoader),
                onNearTop: {
                    guard store.hasMoreHistory && !store.loadingMoreHistory else { return }
                    Task { await model.loadMoreHistory(store) }
                },
                // 16 pt top padding under title bar, and 16 pt under the last row (10 of it is the row's own)
                insets: EdgeInsets(top: geo.safeAreaInsets.top + 16, leading: 0, bottom: geo.safeAreaInsets.bottom + 6, trailing: 0),
                threadProbe: threadProbe
            )
            // under the title bar and the composer bar only: sideways the safe area is the sidebar floating over the
            // detail column, and rows centred across the whole window width would slide under it
            .ignoresSafeArea(.container, edges: .vertical)
        }
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { detailWidth = $0 }
        .onChange(of: pinned, initial: true) { _, now in
            onThreadMetrics?(now, sideMargin, activeRowIDs)
        }
        .onChange(of: sideMargin) { _, margin in
            onThreadMetrics?(pinned, margin, activeRowIDs)
        }
        .onChange(of: activeRowIDs) { _, ids in
            onThreadMetrics?(pinned, sideMargin, ids)
        }
        .overlay {
            if rows.isEmpty {
                ScrollView {
                    VStack(alignment: .leading, spacing: 10) { transcriptPlaceholder }
                        .padding(.horizontal, sideMargin)
                        .frame(maxWidth: Theme.readingWidth)
                        .frame(maxWidth: .infinity)
                }
            }
        }
        .environment(\.embedAgent, store.agent)
        .environment(\.transcriptSession, store.sessionId)
        .overlay(alignment: .bottom) { jumpButton }
        .overlay {
            if isDropTargeted {
                ZStack {
                    Color.black.opacity(0.16).ignoresSafeArea()
                    VStack(spacing: 10) {
                        Image(systemName: "arrow.down.doc.fill")
                            .font(.system(size: 28, weight: .semibold))
                            .foregroundStyle(AgentAura.color(for: store.agent))
                        Text("Drop files or images to attach")
                            .font(.system(size: 14, weight: .semibold))
                            .foregroundStyle(Theme.textPrimary)
                        Text("Will be sent to \(model.agentLabel(store.agent))")
                            .font(.system(size: 12))
                            .foregroundStyle(Theme.textSecondary)
                    }
                    .padding(.horizontal, 28)
                    .padding(.vertical, 22)
                    .glassEffect(.regular, in: .rect(cornerRadius: 18))
                    .overlay {
                        RoundedRectangle(cornerRadius: 18, style: .continuous)
                            .strokeBorder(AgentAura.color(for: store.agent).opacity(0.65), style: StrokeStyle(lineWidth: 1.8, dash: [6, 4]))
                    }
                    .shadow(color: .black.opacity(0.18), radius: 24, y: 12)
                }
                .allowsHitTesting(false)
                .transition(Motion.pop)
            }
        }
        .onDrop(of: [.fileURL], isTargeted: $isDropTargeted) { providers in
            handleMacDrop(providers)
        }
        .animation(Motion.quick, value: isDropTargeted)
        .safeAreaBar(edge: .bottom, spacing: 0) { bottomControls }
        .background {
            if store.running {
                Button(String()) { stopTurn() }
                    .keyboardShortcut(".", modifiers: .command)
                    .frame(width: 1, height: 1)
                    .opacity(0.001)
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
            }
        }
    }

    /// One transcript row as the AppKit list hosts it: the reading column, and the stack's 10 pt spacing as padding.
    /// A cell clips what sticks out of it, so the stats line's -4 pt (tucking it 6 pt under its answer) is taken back
    /// and the answer above it leaves 6 pt instead.
    func macRow(_ row: TranscriptRow, before next: TranscriptRow?) -> some View {
        transcriptRow(row)
            .padding(.top, Self.isStats(row) ? 4 : 0)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, sideMargin)
            .frame(maxWidth: Theme.readingWidth)
            .frame(maxWidth: .infinity)
            .padding(.bottom, next.map(Self.isStats) == true ? 6 : 10)
    }

    static func isStats(_ row: TranscriptRow) -> Bool {
        if case .item(let item, _) = row, case .stats = item { return true }
        return false
    }
    #endif

    var swiftUIScrollArea: some View {
        ScrollViewReader { proxy in
            ScrollView {
                #if os(macOS)
                // one reading rail: prompts, activity and answers share the left edge; turns are set apart by the
                // space above each prompt (displayRow), steps within a turn sit closer
                LazyVStack(alignment: .leading, spacing: 10) {
                    transcript
                }
                .padding(.horizontal, sideMargin)
                .padding(.top, 16)
                .frame(maxWidth: Theme.readingWidth)
                .frame(maxWidth: .infinity)
                #else
                LazyVStack(alignment: .leading, spacing: 12) {
                    transcript
                }
                .padding(.horizontal, 16)
                .padding(.top, 8)
                #endif
            }
            .environment(\.embedAgent, store.agent)
            .environment(\.transcriptSession, store.sessionId)
            .defaultScrollAnchor(.top, for: .alignment)
            .scrollDismissesKeyboard(.interactively)
            #if os(macOS)
            .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { detailWidth = $0 }
            // under a window's title bar the soft edge lets the transcript ghost behind the title
            .scrollEdgeEffectStyle(.hard, for: .top)
            .scrollEdgeEffectStyle(.soft, for: .bottom)
            #else
            .scrollEdgeEffectStyle(.soft, for: [.top, .bottom])
            #endif
            .onAppear {
                scrollHelper.proxy = proxy
                if !store.loading && !store.entries.isEmpty && pinned {
                    positionAtBottom()
                } else if !store.loading && store.attached {
                    initialPositioned = true
                }
            }
            .onDisappear { scrollHelper.cancel() }
            .onChange(of: store.loading) { was, now in
                scrollHelper.proxy = proxy
                if now {
                    initialPositioned = false
                } else if was {
                    if pinned && !store.entries.isEmpty {
                        positionAtBottom()
                    } else {
                        initialPositioned = true
                    }
                }
            }
            .onChange(of: store.attached) { _, attached in
                if attached && !store.loading && store.entries.isEmpty {
                    initialPositioned = true
                }
            }
            .onChange(of: store.entries.first?.id) { _, firstID in
                guard firstID != nil, !store.loading else { return }
                if pinned && !userScrolling {
                    positionAtBottom()
                } else {
                    initialPositioned = true
                }
            }
            .onChange(of: bottomTargetID) { _, id in
                ScrollDebug.log("lastRow -> \(String(describing: id)) pinned=\(pinned) exact=\(lastExactAtEnd) userScrolling=\(userScrolling)")
                guard id != nil, !store.loading, pinned, !userScrolling else { return }
                scrollHelper.schedule(animated: false, target: { bottomTargetID }) { pinned && !userScrolling && !lastExactAtEnd }
            }
            .onScrollPhaseChange { old, phase in
                userScrolling = phase == .tracking || phase == .interacting || phase == .decelerating
                if userScrolling {
                    initialPositioned = true
                    scrollHelper.cancel()
                }
                // a system scroll (status-bar tap to top) also ends here: follow again only if it ended at the bottom;
                // ignore initial `idle -> idle` emissions and our own animated jump-to-bottom
                if old != .idle && phase == .idle && !scrollHelper.isAnimating { pinned = lastAtEnd }
            }
            .onScrollGeometryChange(for: ScrollMetrics.self) { g in
                // contentOffset is UIKit's (−top inset when at the top) and containerSize already leaves out both insets
                // (measured on device: at the bottom, offset 1040 + top 116 + container 620 = content 1776)
                let visibleEnd = g.contentOffset.y + g.contentInsets.top + g.containerSize.height
                return ScrollMetrics(contentHeight: Int(g.contentSize.height.rounded()),
                                     containerHeight: Int(g.containerSize.height.rounded()),
                                     bottomInset: Int(g.contentInsets.bottom.rounded()),
                                     atEnd: visibleEnd >= g.contentSize.height - 32,
                                     exactAtEnd: visibleEnd >= g.contentSize.height - 2,
                                     pastEnd: visibleEnd > max(g.contentSize.height, g.containerSize.height) + 2)
            } action: { old, new in
                lastAtEnd = new.atEnd
                lastExactAtEnd = new.exactAtEnd
                let fitsOnScreen = new.contentHeight <= new.containerHeight
                if new.pastEnd && !userScrolling {
                    scrollHelper.schedule(animated: false, bypassAnimating: true, target: { bottomTargetID }) { !userScrolling }
                } else if userScrolling {
                    if pinned != new.atEnd { pinned = new.atEnd }
                } else if pinned && !fitsOnScreen && (new.contentHeight != old.contentHeight || new.bottomInset != old.bottomInset) && !new.exactAtEnd {
                    scrollHelper.schedule(animated: false, target: { bottomTargetID }) { pinned && !userScrolling && !lastExactAtEnd }
                } else if new.atEnd && !pinned {
                    pinned = true
                }
            }
            // floats over the transcript rather than sitting in the bar: in the bar it would raise the bottom inset
            // as it appears, moving the end out of reach of `atEnd` and keeping itself on screen at the bottom
            #if os(macOS)
            .overlay(alignment: .bottom) { jumpButton }
            #else
            .overlay(alignment: .bottomTrailing) { jumpButton }
            #endif
            // a bar, not just an inset: the system's soft scroll edge effect keeps text legible under the glass
            // (no custom fade, so the glass refracts the transcript like the system's own bars)
            .safeAreaBar(edge: .bottom, spacing: 0) { bottomControls }
        }
    }

    /// Shown while not following the newest output; laid out inside the safe area, so it rides just above the bar.
    var jumpButton: some View {
        ZStack {
            if !pinned {
                Button(action: jumpToBottom) {
                    #if os(macOS)
                    // floating chrome: an interactive Liquid Glass capsule with clear "Latest" label
                    HStack(spacing: 5) {
                        Image(systemName: "arrow.down").font(.system(size: 11.5, weight: .bold))
                        Text("Latest").font(.system(size: 12, weight: .semibold))
                    }
                    .foregroundStyle(Theme.textPrimary)
                    .padding(.horizontal, 13)
                    .frame(height: 32)
                    .contentShape(Capsule())
                    #else
                    ZStack(alignment: .topTrailing) {
                        Image(systemName: "arrow.down")
                            .font(.callout.weight(.semibold))
                            .foregroundStyle(Theme.textPrimary)
                            .frame(width: 40, height: 40)
                        if store.running {
                            Circle()
                                .fill(Theme.running)
                                .frame(width: 8, height: 8)
                                .overlay(Circle().stroke(Theme.bgBase, lineWidth: 1.5))
                                .offset(x: -5, y: 5)
                                .transition(Motion.pop)
                        }
                    }
                    .contentShape(Circle())
                    #endif
                }
                .buttonStyle(.plain)
                #if os(macOS)
                .glassEffect(.regular.interactive(), in: .capsule)
                #else
                .glassEffect(.regular.interactive(), in: .circle)
                #endif
                .accessibilityLabel("Scroll to bottom")
                .transition(Motion.pop)
            }
        }
        #if os(macOS)
        .padding(.bottom, 10)
        #else
        .padding(.trailing, 12)
        .padding(.bottom, 8)
        #endif
        .animation(Motion.layout, value: pinned)
    }

    var bottomTargetID: TranscriptRow.ID? { transcriptRows().last?.id }

    /// Live ActivityRow header and inline checklist row IDs that can change chevron/progress/latest state when new steps append below them.
    static func liveActiveRowIDs(in rows: [TranscriptRow], running: Bool) -> Set<AnyHashable> {
        guard running else { return [] }
        var active: Set<AnyHashable> = []
        var foundLive = false
        for row in rows.reversed() {
            if case .item(let item, _) = row {
                switch item {
                case .activity(let g) where g.live:
                    active.insert(AnyHashable(row.id))
                    foundLive = true
                case .activity(let g) where foundLive:
                    // the same turn, above a message sent into it: what comes below decides whether its last step still runs
                    if g.stats == nil { active.insert(AnyHashable(row.id)) }
                    return active
                case .checklist where !foundLive:
                    active.insert(AnyHashable(row.id))
                default:
                    break
                }
            }
        }
        return active
    }

    func positionAtBottom() {
        scrollHelper.schedule(
            animated: false,
            force: true,
            settle: true,
            bypassAnimating: true,
            target: { bottomTargetID },
            canScroll: { pinned && !userScrolling },
            onFirstPass: { initialPositioned = true }
        )
    }

    func jumpToBottom() {
        #if os(iOS)
        Haptics.impact(.light, intensity: 0.7)
        #endif
        pinned = true
        initialPositioned = true
        scrollToBottom(animated: true)
    }

    /// After a send: one animated pass to the bottom. (`wasAtEnd` only feeds the TEMP scroll log.)
    func followSend(wasAtEnd: Bool) {
        ScrollDebug.log("followSend wasAtEnd=\(wasAtEnd) pinned=\(pinned) exact=\(lastExactAtEnd) atEnd=\(lastAtEnd)")
        scrollToBottom(animated: true)
    }

    func scrollToBottom(animated: Bool, settle: Bool = true) {
        initialPositioned = true
        #if os(macOS)
        if macNativeTranscript {
            pinned = true
            macScrollTick += 1
            return
        }
        #else
        if iosNativeTranscript {
            pinned = true
            iosScrollTick += 1
            return
        }
        #endif
        scrollHelper.schedule(
            animated: animated,
            force: true,
            settle: settle,
            bypassAnimating: true,
            target: { bottomTargetID },
            canScroll: { pinned && !userScrolling }
        )
    }
}
