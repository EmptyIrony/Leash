import SwiftUI
import PhotosUI
import Translation
import UniformTypeIdentifiers
import ImageIO

struct ChatView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.undoManager) private var undoManager
    let store: ChatStore
    var openSession: (String) -> Void = { _ in }
    /// Shown inside a Team thread inspector: skips window navigation title and toolbar so they don't clash with Team's.
    var embedded = false
    /// The iPhone's Team tab is there (RootView): a conversation in a thread links to it, a standalone one can be handed
    /// over to the team. The Mac's MacChatHostView does both around ChatView.
    var openTeamThread: ((String) -> Void)? = nil
    #if os(macOS)
    /// Optional Mac Inspector callbacks: when provided, clicking files or changed-files cards opens them right beside
    /// the conversation instead of presenting blocking modal sheets.
    var onInspectFile: ((String) -> Void)? = nil
    var onInspectChanges: ((TurnChanges) -> Void)? = nil
    /// Bumped by ⌘⇧M on macOS to toggle live voice input in this chat's composer.
    var voiceToggleTick: Int = 0
    #endif
    #if os(iOS)
    @State private var teamHandOver: IOSTeamHandoverMode?
    @State private var iosComposer = IOSComposerState()
    @AppStorage("iosNativeTranscript") private var iosNativeTranscript = true
    @State private var iosScrollTick = 0
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    #endif

    @State private var draft = ""
    @State private var images: [Data] = []
    /// files picked in the composer; stored on the agent's host when the message is sent
    @State private var files: [PendingFile] = []
    @State private var showFileImporter = false
    @State private var uploading = false
    /// The composer error this view put up for a failed upload: removing a file it names clears it.
    @State private var uploadError: String?
    @State private var pickerItems: [PhotosPickerItem] = []
    /// Following the newest output; cleared when the user scrolls up, set again at the bottom or on send.
    @State private var pinned = true
    @State private var scrollHelper = ScrollHelper()
    @State private var userScrolling = false
    @State private var lastAtEnd = true
    @State private var lastExactAtEnd = true
    /// Keeps transcript rows hidden for one tick until the initial bottom jump lands, avoiding a flash of row 0.
    @State private var initialPositioned = false
    @State private var showPhotoPicker = false
    @State private var fileToOpen: String?
    /// A turn's "files changed" row was tapped.
    @State private var changesShown: TurnChanges?
    /// An approve-everything mode (agy's Turbo, Claude Code's Bypass permissions) waiting for its one-time confirmation.
    @State private var confirmMode: String?
    @State private var sendTick = 0
    @State private var stopTick = 0
    @State private var showQuota = false
    @State private var showModelEffort = false
    @State private var chipOverflow = ChipOverflow()
    @State private var showFiles = false
    /// "New Conversation Here" is waiting on the agent (session/new can take a while)
    @State private var startingNew = false
    @State private var newError: String?
    /// "Show on Computer" is waiting on the bridge / failed.
    @State private var showingInCli = false
    @State private var cliError: String?
    @AppStorage("turboConfirmed") private var turboConfirmed = false
    #if os(macOS)
    /// The AppKit transcript (MacTranscriptList); false falls back to the SwiftUI `ScrollView` + `LazyVStack` one.
    @AppStorage("macNativeTranscript") private var macNativeTranscript = true
    /// Bumped to ask the AppKit transcript for an animated scroll to the end.
    @State private var macScrollTick = 0
    #endif
    @AppStorage("bypassConfirmed") private var bypassConfirmed = false
    @FocusState private var composerFocused: Bool
    @Namespace private var glassNS
    @Namespace private var quotaNS
    /// The optimistic bubble has waited ≥ 2 s for its echo: show "Sending…" under it.
    @State private var sendingSlow = false
    /// The agent's mark above an empty conversation.
    @ScaledMetric(relativeTo: .title2) private var emptyMark: CGFloat = 28
    #if os(macOS)
    /// The detail column's width: the transcript and the composer keep 24 pt margins, 16 pt in a narrow window.
    @State private var detailWidth: CGFloat = 800
    @State private var isDropTargeted = false
    private var sideMargin: CGFloat { detailWidth < 560 ? 16 : 24 }
    #endif

    private var pendingHere: [PendingRequest] { model.pendingFor(store.sessionId) }
    private var permissionRequests: [PendingRequest] { pendingHere.filter { $0.isPermission } }
    private var questionRequests: [PendingRequest] { pendingHere.filter { !$0.isPermission } }

    // Split into small pieces so the type checker stays fast.
    var body: some View {
        #if os(macOS)
        lifecycle(folderActions(chrome(scrollArea)))
            .composerKeys(focused: composerFocused && composerEnabled, pastes: !isShell && !isBtw) { takePasted($0) }
        #else
        lifecycle(folderActions(chrome(scrollArea)))
        #endif
    }

    /// Unified rows inside the lazy transcript stack so programmatic scrolls always resolve a `ForEach` element ID
    /// (jumping to a trailing sibling or `.bottom` edge on a `LazyVStack` with variable-height rows can strand the
    /// viewport on an inflated height estimate with no rows realized).
    fileprivate enum TranscriptRow: Identifiable {
        case item(DisplayItem, isFirst: Bool)
        case stop(String)
        case reloadError(String)
        case locked(String)

        enum ID: Hashable {
            case item(UUID)
            case stop
            case reloadError
            case locked
        }

        var id: ID {
            switch self {
            case .item(let item, _): return .item(item.id)
            case .stop: return .stop
            case .reloadError: return .reloadError
            case .locked: return .locked
            }
        }
    }

    /// What pinning needs from the scroll view: content height, container height, bottom inset (composer + trays)
    /// and whether the visible area reaches the end.
    private struct ScrollMetrics: Equatable {
        var contentHeight: Int
        var containerHeight: Int
        var bottomInset: Int
        /// Close enough to the bottom for manual scrolling to re-pin.
        var atEnd: Bool
        /// Actually flush with the bottom (no small new row like "Thinking…" or a wrapped line clipped below).
        var exactAtEnd: Bool
        /// The visible area runs past the end: content shrank under a scroll that was at the bottom (a lazy row
        /// measured shorter than its estimate). The scroll view doesn't pull back on its own, so it reads blank
        /// until touched.
        var pastEnd: Bool
    }

    // Pinning is geometry-based and scrolls directly to the last rendered `ForEach` row ID: short conversations sit
    // at the top, long ones open at the bottom without `.defaultScrollAnchor(.bottom, for: .initialOffset)` fighting
    // `LazyVStack` height estimation, and growth (streaming, a tray appearing, the keyboard) keeps the end in view
    // only while pinned. All programmatic scrolling is coalesced asynchronously outside `onScrollGeometryChange` and
    // layout mutations so `LazyVStack` height estimation never re-enters into a layout/scroll loop.
    @ViewBuilder private var scrollArea: some View {
        #if os(macOS)
        if macNativeTranscript { macScrollArea } else { swiftUIScrollArea }
        #else
        if iosNativeTranscript { iosScrollArea } else { swiftUIScrollArea }
        #endif
    }

    #if os(iOS)
    /// High-performance 120Hz native UITableView transcript for iPhone: cell recycling, cached heights,
    /// bottom-out priming, and critically-damped CADisplayLink follow without LazyVStack jitter.
    private var iosScrollArea: some View {
        let rows = transcriptRows()
        let layoutVer = dynamicTypeSize.hashValue
        var hasher = Hasher()
        hasher.combine(store.structureVersion)
        hasher.combine(store.running)
        hasher.combine(store.loading)
        hasher.combine(store.lastStopReason)
        hasher.combine(store.loadError)
        hasher.combine(store.lockedBy)
        hasher.combine(store.pendingEcho?.id)
        hasher.combine(store.expandedGroups)
        hasher.combine(sendingSlow)
        hasher.combine(!permissionRequests.isEmpty)
        hasher.combine(model.isConnected)
        hasher.combine(ThoughtTranslator.shared.enabled)
        hasher.combine(ThoughtTranslator.shared.readinessVersion)
        hasher.combine(layoutVer)
        let rawHash = hasher.finalize()
        let contentVer = rawHash == 0 ? 1 : rawHash
        let lastIndex = rows.count - 1
        return GeometryReader { geo in
            IOSTranscriptList(
                ids: rows.map { AnyHashable($0.id) },
                content: { i in AnyView(iosRow(rows[i], isLast: i == lastIndex)) },
                pinned: $pinned,
                scrollToEndTick: iosScrollTick,
                layoutVersion: layoutVer,
                contentVersion: contentVer,
                conversation: AnyHashable(store.sessionId),
                insets: EdgeInsets(top: geo.safeAreaInsets.top + 8, leading: 0, bottom: geo.safeAreaInsets.bottom + 6, trailing: 0)
            )
            .ignoresSafeArea(.container, edges: .vertical)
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

    private func iosRow(_ row: TranscriptRow, isLast: Bool) -> some View {
        transcriptRow(row)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 16)
            .padding(.bottom, isLast ? 16 : 12)
    }
    #endif

    #if os(macOS)
    /// The transcript on the Mac: an NSTableView (MacTranscriptList) hosting the same row views, so every row has its
    /// measured height before it is placed and following the end is one animated scroll.
    private var macScrollArea: some View {
        let rows = transcriptRows()
        let scaleStep = MacTextScale.shared.step
        let layoutVer = (scaleStep &* 100) &+ Int(sideMargin)
        var hasher = Hasher()
        hasher.combine(store.structureVersion)
        hasher.combine(store.running)
        hasher.combine(store.loading)
        hasher.combine(store.lastStopReason)
        hasher.combine(store.loadError)
        hasher.combine(store.lockedBy)
        hasher.combine(store.pendingEcho?.id)
        hasher.combine(store.expandedGroups)
        hasher.combine(sendingSlow)
        hasher.combine(!permissionRequests.isEmpty)
        hasher.combine(model.isConnected)
        hasher.combine(ThoughtTranslator.shared.enabled)
        hasher.combine(ThoughtTranslator.shared.readinessVersion)
        hasher.combine(layoutVer)
        let rawContentHash = hasher.finalize()
        let contentVer = rawContentHash == 0 ? 1 : rawContentHash
        return GeometryReader { geo in
            MacTranscriptList(
                ids: rows.map { AnyHashable($0.id) },
                content: { i in AnyView(macRow(rows[i], before: i + 1 < rows.count ? rows[i + 1] : nil)) },
                pinned: $pinned,
                scrollToEndTick: macScrollTick,
                layoutVersion: layoutVer,
                contentVersion: contentVer,
                conversation: AnyHashable(store.sessionId),
                // 16 pt top padding under title bar, and 16 pt under the last row (10 of it is the row's own)
                insets: EdgeInsets(top: geo.safeAreaInsets.top + 16, leading: 0, bottom: geo.safeAreaInsets.bottom + 6, trailing: 0)
            )
            // under the title bar and the composer bar only: sideways the safe area is the sidebar floating over the
            // detail column, and rows centred across the whole window width would slide under it
            .ignoresSafeArea(.container, edges: .vertical)
        }
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { detailWidth = $0 }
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
    private func macRow(_ row: TranscriptRow, before next: TranscriptRow?) -> some View {
        transcriptRow(row)
            .padding(.top, Self.isStats(row) ? 4 : 0)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, sideMargin)
            .frame(maxWidth: Theme.readingWidth)
            .frame(maxWidth: .infinity)
            .padding(.bottom, next.map(Self.isStats) == true ? 6 : 10)
    }

    private static func isStats(_ row: TranscriptRow) -> Bool {
        if case .item(let item, _) = row, case .stats = item { return true }
        return false
    }
    #endif

    private var swiftUIScrollArea: some View {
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
    private var jumpButton: some View {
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

    private var bottomTargetID: TranscriptRow.ID? { transcriptRows().last?.id }

    private func positionAtBottom() {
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

    private func jumpToBottom() {
        #if os(iOS)
        Haptics.impact(.light, intensity: 0.7)
        #endif
        pinned = true
        initialPositioned = true
        scrollToBottom(animated: true)
    }

    /// After a send: one animated pass to the bottom. (`wasAtEnd` only feeds the TEMP scroll log.)
    private func followSend(wasAtEnd: Bool) {
        ScrollDebug.log("followSend wasAtEnd=\(wasAtEnd) pinned=\(pinned) exact=\(lastExactAtEnd) atEnd=\(lastAtEnd)")
        scrollToBottom(animated: true)
    }

    private func scrollToBottom(animated: Bool, settle: Bool = true) {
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

    private var subtitle: String {
        let path = store.cwd.map { model.shortPath($0, agent: store.agent) } ?? ""
        return model.agents.count > 1 ? model.agentLabel(store.agent) + " · " + path : path
    }
    private var imageInput: Bool { model.agent(store.agent)?.imageInput ?? model.imageInput }

    private var fileSheet: Binding<IdentifiedPath?> {
        Binding(get: { fileToOpen.map { IdentifiedPath(path: $0) } }, set: { fileToOpen = $0?.path })
    }

    /// The Mac's chat sits on a plain canvas (crisp text, no gradient or glow behind it); the iPhone's on space.
    @ViewBuilder private var canvas: some View {
        #if os(macOS)
        Theme.macCanvas.ignoresSafeArea()
        #else
        SpaceBackground(stars: false)
        #endif
    }

    private func chrome<V: View>(_ content: V) -> some View {
        chromeTitle(content.background { canvas })
            .translationTask(ThoughtTranslator.shared.downloadConfiguration) { session in
                await ThoughtTranslator.shared.handleDownloadSession(session)
            }
            .navigationDestination(for: SubagentRoute.self) { r in SubagentView(store: model.store(for: r.root), childId: r.child) }
            .sheet(item: fileSheet) { f in FileViewer(path: f.path, agent: store.agent, sessionId: store.sessionId) }
            .sheet(isPresented: $showQuota) {
                QuotaSheet()
                    #if os(iOS)
                    .sheetDetents([.medium, .large])   // a Mac sheet sizes itself to the agents (MacQuotaSheet)
                    #endif
                    .zoomTransition(sourceID: "quota", in: quotaNS)
            }
            .embedFullscreenHost()
            .confirmationDialog(confirmMode == "bypassPermissions" ? Text("Turn on Bypass permissions?") : Text("Turn on Turbo?"),
                                isPresented: Binding(get: { confirmMode != nil }, set: { if !$0 { confirmMode = nil } }),
                                titleVisibility: .visible, presenting: confirmMode) { mode in
                if mode == "bypassPermissions" {
                    Button("Bypass permissions — never ask", role: .destructive) { enableApproveAll(mode) }
                } else {
                    Button("Turbo — approve everything", role: .destructive) { enableApproveAll(mode) }
                }
            } message: { mode in
                if mode == "bypassPermissions" {
                    Text("Claude Code will run every command and edit in this conversation without asking you first.")
                } else {
                    Text("Every command and edit the agent asks for in this conversation will be approved automatically on the computer running the bridge.")
                }
            }
    }

    @ViewBuilder private func chromeTitle<V: View>(_ content: V) -> some View {
        if embedded {
            content
        } else {
            content
                .safeAreaBar(edge: .top, spacing: 0) {
                    #if os(iOS)
                    VStack(spacing: 0) {
                        IOSChatTeamStrip(sessionId: store.sessionId, openThread: openTeamThread)
                        otherSessionsBanner
                    }
                    #else
                    otherSessionsBanner
                    #endif
                }
                #if os(iOS)
                .sheet(item: $teamHandOver) { mode in
                    IOSTeamHandoverSheet(mode: mode) { tid in openTeamThread?(tid) }
                }
                #endif
                .navigationTitle(store.title ?? String(localized: "Conversation"))
                .navigationSubtitle(subtitle)
                .inlineNavigationTitle()
                .toolbar { ToolbarItem(placement: .trailingBar) { moreMenu } }
        }
    }

    /// The folder actions of the ⋯ menu (kept out of `chrome` so neither chain grows too long to type-check).
    private func folderActions<V: View>(_ content: V) -> some View {
        content
            .sheet(isPresented: $showFiles) {
                if let cwd = store.cwd { ProjectBrowser(root: cwd, agent: store.agent, sessionId: store.sessionId) }
            }
            .sheet(item: $changesShown) { c in
                ChangesSheet(changes: c, cwd: store.cwd, agent: store.agent, sessionId: store.sessionId,
                             commit: c.canCommit ? { commitChanges(c) } : nil,
                             commitEnabled: composerEnabled && !store.running && pendingHere.isEmpty)
                    .sheetDetents([.large])
            }
            .overlay { startingCapsule }
            .alert("Couldn't start a conversation", isPresented: showNewError, presenting: newError) { _ in
                Button("OK", role: .cancel) {}
            } message: { Text($0) }
            .alert("Couldn't show it on the computer", isPresented: showCliError, presenting: cliError) { _ in
                Button("OK", role: .cancel) {}
            } message: { Text($0) }
    }

    @ViewBuilder private var startingCapsule: some View {
        if startingNew {
            HStack(spacing: 10) { ActivitySpinner(size: 18); Text("Starting…") }
                .padding(.horizontal, 18).padding(.vertical, 12)
                .glassEffect(.regular, in: .capsule)
                .transition(.opacity.animation(Motion.quick))
        }
    }

    private var showNewError: Binding<Bool> {
        Binding(get: { newError != nil }, set: { if !$0 { newError = nil } })
    }

    private var showCliError: Binding<Bool> {
        Binding(get: { cliError != nil }, set: { if !$0 { cliError = nil } })
    }

    private func enableApproveAll(_ mode: String) {
        if mode == "bypassPermissions" { bypassConfirmed = true } else { turboConfirmed = true }
        confirmMode = nil
        model.choose(mode: mode, for: store)
    }

    private func pickMode(_ v: String) {
        let confirmed = v == "bypassPermissions" ? bypassConfirmed : turboConfirmed
        if ModeNames.approvesAll(v) && !confirmed { confirmMode = v } else { model.choose(mode: v, for: store) }
    }

    private func lifecycle<V: View>(_ content: V) -> some View {
        let base = content
            // keyed by the conversation: the Mac keeps this view while the sidebar selection moves (MacRootView)
            .task(id: store.sessionId) {
                await model.attach(store)
            }
            .task(id: store.sessionId) { await model.refreshQuotaIfStale() }
            .task(id: store.pendingEcho?.id) { await watchSending() }
            // on open and after each turn: a first turn here is what creates the transcript
            .task(id: "\(store.sessionId) \(store.running)") { if !store.running { await model.refreshCliListing(store) } }
            .onChange(of: store.sessionId) { old, _ in switchConversation(from: old) }
            #if os(macOS)
            .onChange(of: pickerItems) { _, items in loadPicked(items) }
            .onChange(of: store.unsentDraft) { _, t in
                // a queued message taken back goes in front of whatever is being typed
                if let t, !t.isEmpty { draft = draft.isEmpty ? t : t + "\n" + draft; store.unsentDraft = nil }
            }
            .onChange(of: store.unsentImages) { _, imgs in
                if let imgs, !imgs.isEmpty { images.insert(contentsOf: imgs, at: 0); store.unsentImages = nil }
            }
            #endif
        return base
            .haptic(.impact(weight: .light), trigger: sendTick)                                   // message leaves
            .haptic(.impact(flexibility: .rigid, intensity: 0.9), trigger: stopTick)              // hard stop
            .haptic(.warning, trigger: pendingHere.count) { old, new in new > old }               // agent needs you
            .haptic(.success, trigger: store.running) { was, now in was && !now && turnWasLong }  // long task done
            #if os(macOS)
            .haptic(.selection, trigger: images.count + files.count) { old, new in new > old }     // photo / file attached
            #endif
            // a pushed subagent transcript keeps the conversation attached and on screen (AppModel.watch)
            // what was typed stays with the conversation: left (Back, a Bark tap, the Live Activity) or the app
            // put away, also across launches
            .onAppear {
                model.watch(store)
                #if os(macOS)
                if draft.isEmpty, let d = model.drafts[store.sessionId] { draft = d }
                #else
                if iosComposer.draft.isEmpty, let d = model.drafts[store.sessionId] { iosComposer.draft = d }
                #endif
            }
            .onDisappear {
                #if os(macOS)
                if MacVoiceInput.shared.isRecording(for: "chat.\(store.sessionId)") { MacVoiceInput.shared.stop() }
                #else
                if IOSVoiceInput.shared.isRecording(for: "chat.\(store.sessionId)") { IOSVoiceInput.shared.stop() }
                #endif
                model.unwatch(store)
                // the undo window may end while no chat is on screen to see it: no shake-to-undo outlives this view
                undoManager?.removeAllActions(withTarget: store)
                #if os(macOS)
                model.setDraft(draft, for: store.sessionId)
                #else
                model.setDraft(iosComposer.draft, for: store.sessionId)
                #endif
            }
            #if os(macOS)
            .onChange(of: voiceToggleTick) { _, _ in
                guard composerEnabled && !isShell && !isBtw else { return }
                composerFocused = true
                MacVoiceInput.shared.toggle(ownerID: "chat.\(store.sessionId)", currentDraft: draft) { updated in
                    draft = updated
                }
            }
            #endif
            .onChange(of: scenePhase) { _, phase in
                if phase != .active {
                    #if os(iOS)
                    if IOSVoiceInput.shared.isRecording(for: "chat.\(store.sessionId)") { IOSVoiceInput.shared.stop() }
                    model.setDraft(iosComposer.draft, for: store.sessionId)
                    #else
                    model.setDraft(draft, for: store.sessionId)
                    #endif
                }
            }
            #if os(macOS)
            // sent (or cleared): a crash after that mustn't bring it back
            .onChange(of: draft.isEmpty) { _, empty in if empty { model.setDraft("", for: store.sessionId) } }
            #endif
    }

    /// Another conversation in this same view (the Mac keeps one chat view as the sidebar selection moves, so a switch
    /// doesn't rebuild the toolbar, the composer and the window's layout): what belonged to the one it showed goes
    /// with it, as leaving it would (onDisappear), and the next one starts as a newly opened view would.
    private func switchConversation(from old: String) {
        #if os(macOS)
        if MacVoiceInput.shared.isRecording(for: "chat.\(old)") { MacVoiceInput.shared.stop() }
        #else
        if IOSVoiceInput.shared.isRecording(for: "chat.\(old)") { IOSVoiceInput.shared.stop() }
        #endif
        if let prev = model.existingStore(old) {
            #if os(macOS)
            model.setDraft(draft, for: old)
            #else
            model.setDraft(iosComposer.draft, for: old)
            #endif
            undoManager?.removeAllActions(withTarget: prev)
            model.unwatch(prev)
        }
        #if os(macOS)
        draft = model.drafts[store.sessionId] ?? ""
        images = []
        files = []
        pickerItems = []
        showFileImporter = false
        showPhotoPicker = false
        uploading = false
        uploadError = nil
        #else
        iosComposer.reset(draft: model.drafts[store.sessionId] ?? "")
        #endif
        pinned = true
        userScrolling = false
        lastAtEnd = true
        lastExactAtEnd = true
        initialPositioned = false
        scrollHelper.cancel()
        fileToOpen = nil
        changesShown = nil
        confirmMode = nil
        showQuota = false
        showModelEffort = false
        showFiles = false
        chipOverflow = ChipOverflow()
        startingNew = false
        newError = nil
        showingInCli = false
        cliError = nil
        sendingSlow = false
        model.watch(store)
    }

    /// Only celebrate turns that took a while (≥ 8 s) and ended normally.
    private var turnWasLong: Bool {
        guard store.lastStopReason == nil || store.lastStopReason == "end_turn" else { return false }
        guard let start = store.turnStartedAt else { return false }
        return Date().timeIntervalSince(start) >= 8
    }

    /// ⌘V on the Mac with files or a picture on the clipboard: a picture goes in as a photo when the agent takes
    /// images, otherwise as a PNG file.
    private func takePasted(_ p: PastedAttachment) {
        switch p {
        case .files(let urls): addFiles(PendingFile.load(.success(urls)))
        case .image(let data):
            if imageInput, let jpeg = ImageTools.jpeg(data) { images.append(jpeg) }
            else if let png = ImageTools.png(data) { files.append(PendingFile(name: "pasted-image.png", data: png)) }
        }
    }

    private func loadPicked(_ items: [PhotosPickerItem]) {
        guard !items.isEmpty else { return }
        Task {
            for item in items {
                if let data = try? await item.loadTransferable(type: Data.self), let jpeg = ImageTools.jpeg(data) { images.append(jpeg) }
            }
            pickerItems = []
        }
    }

    // MARK: transcript
    private func transcriptRows() -> [TranscriptRow] {
        var rows: [TranscriptRow] = []
        var firstVisible = true
        for item in store.displayItems() {
            // tag-only messages (a slash-command caveat, …) render nothing; skip them so the last row is always visible
            if case .user(let m) = item, !UserBubble.hasContent(m) { continue }
            rows.append(.item(item, isFirst: firstVisible))
            firstVisible = false
        }
        if let stop = store.lastStopReason, stop != "end_turn", !store.running {
            rows.append(.stop(stop))
        }
        if let e = store.loadError, !store.entries.isEmpty {
            rows.append(.reloadError(e))
        }
        if let by = store.lockedBy {
            rows.append(.locked(by))
        }
        return rows
    }

    @ViewBuilder private var transcript: some View {
        transcriptPlaceholder
        let rows = transcriptRows()
        let lastID = rows.last?.id
        ForEach(rows) { row in
            transcriptRow(row)
                // Breathing room belongs on the last row itself so `scrollTo(lastID, anchor: .bottom)` keeps it visible above the composer.
                .padding(.bottom, row.id == lastID ? 16 : 0)
                .opacity(initialPositioned ? 1 : 0)
        }
    }

    /// Loading, a failed load, or an empty conversation: shown above (or instead of) the rows.
    @ViewBuilder private var transcriptPlaceholder: some View {
        if store.loading {
            HStack(spacing: 10) { Spacer(); ActivitySpinner(size: 18); Text("Loading conversation…").foregroundStyle(Theme.textSecondary); Spacer() }
                .padding(.top, 60)
        } else if let e = store.loadError, store.entries.isEmpty {
            ContentUnavailableView {
                Label("Couldn't load the conversation", systemImage: "exclamationmark.triangle")
            } description: {
                Text(verbatim: e)
            } actions: {
                // attach does nothing while the agent can't be reached
                Button("Try Again") { Task { await model.attach(store) } }
                    .disabled(!model.isReady(store.agent))
            }
            .frame(maxWidth: .infinity)
            .padding(.top, 40)
        } else if store.attached && store.entries.isEmpty && !store.running {
            #if os(macOS)
            macEmptyStarter
            #else
            VStack(spacing: 10) {
                AgentIcon(agent: store.agent, size: emptyMark)
                Group {
                    switch store.agent {
                    case "claude": Text("Ask Claude anything")
                    case "codex": Text("Ask Codex anything")
                    default: Text("Ask Antigravity anything")
                    }
                }
                    .font(.headline).fontWidth(.expanded)
                if let cwd = store.cwd { Text(verbatim: model.shortPath(cwd, agent: store.agent)).font(Theme.mono).foregroundStyle(Theme.textTertiary) }
            }
            .frame(maxWidth: .infinity).padding(.top, 80)
            #endif
        }
    }

    @ViewBuilder private func transcriptRow(_ row: TranscriptRow) -> some View {
        switch row {
        case .item(let item, let isFirst):
            displayRow(item, isFirst: isFirst)
        case .stop(let stop):
            HStack(spacing: 10) {
                #if os(macOS)
                Label(Self.stopText(stop), systemImage: stop == "agent_exited" ? "bolt.slash.circle" : "stop.circle")
                    .font(Theme.MacFont.meta).foregroundStyle(Theme.textTertiary)
                #else
                Label(Self.stopText(stop), systemImage: stop == "agent_exited" ? "bolt.slash.circle" : "stop.circle")
                    .font(.caption).foregroundStyle(Theme.textTertiary)
                #endif
                if Self.canContinueStop(stop) {
                    Button(action: continueInterruptedTurn) {
                        Label("Continue", systemImage: "arrow.clockwise").bold()
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                    .disabled(!composerEnabled)
                }
            }
        case .reloadError(let e):
            // a reload under a transcript already on screen failed: what is shown may be out of date
            VStack(alignment: .leading, spacing: 8) {
                Label {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Couldn't load the conversation").foregroundStyle(Theme.textPrimary)
                        Text(verbatim: e).font(.caption).foregroundStyle(Theme.textSecondary)
                    }
                } icon: {
                    Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(Theme.danger)
                }
                .font(.callout)
                Button("Try Again") { Task { await model.attach(store) } }.font(.callout.weight(.semibold))
                    .disabled(!model.isReady(store.agent))
            }
            .padding(14)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Theme.bgRaised, in: RoundedRectangle(cornerRadius: Theme.Radius.card, style: .continuous))
        case .locked(let by):
            VStack(alignment: .leading, spacing: 8) {
                Label(Self.lockText(by), systemImage: "lock.fill").font(.callout).foregroundStyle(Theme.textPrimary)
                Button("Retry") { Task { await model.attach(store) } }.font(.callout.weight(.semibold))
            }
            .padding(14)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Theme.bgRaised, in: RoundedRectangle(cornerRadius: Theme.Radius.card, style: .continuous))
        }
    }

    /// Under the optimistic bubble (ChatStore.pendingEcho, drawn as the last user row) once it is taking a while
    /// or the Mac is unreachable.
    private var sendingCaption: some View {
        Text("Sending…")
            #if os(macOS)
            .font(Theme.MacFont.meta)
            #else
            .font(.caption)
            #endif
            .foregroundStyle(Theme.textTertiary)
            .transition(.opacity.animation(Motion.quick))
    }

    private func watchSending() async {
        sendingSlow = false
        guard let p = store.pendingEcho else { return }
        let wait = 2 - Date().timeIntervalSince(p.sentAt)
        if wait > 0 { try? await Task.sleep(for: .seconds(wait)) }
        if !Task.isCancelled { withAnimation(Motion.quick) { sendingSlow = true } }
    }

    @ViewBuilder private func displayRow(_ item: DisplayItem, isFirst: Bool) -> some View {
        switch item {
        case .user(let m):
            // tag-only messages (a slash-command caveat, …) render nothing; "!" output stays next to its command
            if UserBubble.hasContent(m) {
                #if os(macOS)
                // a prompt opens a turn: 20 pt above it (30 with the stack's spacing) sets turns apart
                VStack(alignment: .leading, spacing: 4) {
                    UserBubble(item: m)
                    if sendingSlow || !model.isConnected, store.pendingEcho?.item === m { sendingCaption }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.top, isFirst || UserSegment.isContinuation(m.text) ? 0 : 20)
                #else
                VStack(alignment: .trailing, spacing: 4) {
                    UserBubble(item: m)
                    if sendingSlow || !model.isConnected, store.pendingEcho?.item === m { sendingCaption }
                }
                .frame(maxWidth: .infinity, alignment: .trailing)
                .padding(.top, isFirst || UserSegment.isContinuation(m.text) ? 0 : 12)
                .transition(Motion.sent)
                #endif
            }
        case .activity(let g):
            ActivityRow(group: g, store: store,
                        blocked: g.live && !permissionRequests.isEmpty,
                        turnStartedAt: store.turnStartedAt,
                        openFile: { openMacOrSheetFile($0) })
        case .segment(let s):
            SegmentRow(segment: s, store: store, blocked: s.liveLine != nil && !permissionRequests.isEmpty, openFile: { openMacOrSheetFile($0) })
        case .thought(let m):
            let streaming: Bool = {
                guard store.running, !store.loading, store.pendingEcho == nil, case .message(let last)? = store.entries.last else { return false }
                return last === m
            }()
            ThoughtRow(item: m, live: streaming, translateToChinese: store.isGemini, openFile: { openMacOrSheetFile($0) })
        case .answer(let m):
            // the answer streaming at the end of a running turn reveals its new text as it arrives
            let streaming: Bool = {
                guard store.running, !store.loading, store.pendingEcho == nil, case .message(let last)? = store.entries.last else { return false }
                return last === m
            }()
            AnswerView(item: m, live: streaming)
        case .stats(let s):
            #if os(macOS)
            StatsLine(stats: s).padding(.top, -4)   // 6 pt under its answer
            #else
            StatsLine(stats: s)
            #endif
        case .notice(let n):
            NoticeView(item: n)
        case .planDoc(let p):
            PlanCard(item: p)
        case .changes(let c):
            ChangesRow(changes: c) { openMacOrSheetChanges(c) }
        }
    }

    private func openMacOrSheetFile(_ path: String) {
        #if os(macOS)
        if let onInspectFile { onInspectFile(path); return }
        #endif
        fileToOpen = path
    }

    private func openMacOrSheetChanges(_ changes: TurnChanges) {
        #if os(macOS)
        if let onInspectChanges { onInspectChanges(changes); return }
        #endif
        changesShown = changes
    }

    /// Asks the agent, as a message in the conversation, to commit what its last turn changed.
    private func commitChanges(_ c: TurnChanges) {
        let paths = c.files.map { $0.relative(to: store.cwd) }.joined(separator: ", ")
        clearComposerError()
        withAnimation(Motion.layout) {
            model.send(store, text: String(localized: "Commit the changes from your last turn: \(paths)"), images: [])
            pinned = true
        }
        scrollToBottom(animated: true)
        sendTick += 1
    }

    // MARK: bottom controls (approval / question tray + composer + selector chips), one glass container
    private var trayVisible: Bool { !permissionRequests.isEmpty || !questionRequests.isEmpty }

    @ViewBuilder private var bottomControls: some View {
        #if os(macOS)
        let commands = paletteMatches
        macDock(commands)
            // the queue moved on (a turn ended or started, the queue went out): what was removed stays removed
            .onChange(of: store.running) { _, _ in store.forgetRemovedQueued() }
            .onChange(of: store.turnStartedAt) { _, _ in store.forgetRemovedQueued() }
            .onChange(of: store.removedQueued) { _, r in
                if r == nil { undoManager?.removeAllActions(withTarget: store) }
            }
        #else
        IOSChatDock(
            store: store,
            composer: iosComposer,
            quotaNS: quotaNS,
            openFile: { fileToOpen = $0 },
            onShowQuota: { showQuota = true },
            onPickMode: pickMode,
            onSent: {
                pinned = true
                scrollToBottom(animated: true)
            },
            onStopped: {}
        )
        #endif
    }

    #if os(macOS)
    // MARK: Mac dock: the trays and one desktop composer card, floating Liquid Glass over the solid transcript

    @ViewBuilder private func macDock(_ commands: [AgentCommand]) -> some View {
        GlassEffectContainer(spacing: 8) {
            VStack(alignment: .leading, spacing: 8) {
                if let req = permissionRequests.first {
                    ApprovalTray(request: req, index: 1, total: permissionRequests.count, openFile: { fileToOpen = $0 })
                        .glassEffectID("tray", in: glassNS)
                        .glassEffectTransition(.materialize)
                        .transition(Motion.tray)
                } else if let req = questionRequests.first {
                    QuestionTray(request: req, index: 1, total: questionRequests.count)
                        .glassEffectID("tray", in: glassNS)
                        .glassEffectTransition(.materialize)
                        .transition(Motion.tray)
                }
                let agents = store.runningSubagents
                if !agents.isEmpty {
                    SubagentsTray(agents: agents, rootSessionId: store.sessionId, collapsed: trayVisible)
                        .glassEffectID("subagents", in: glassNS)
                        .glassEffectTransition(.materialize)
                        .transition(Motion.tray)
                }
                if let side = store.sideQuestions.first {
                    SideQuestionTray(item: side, index: 1, total: store.sideQuestions.count, collapsed: trayVisible,
                                     close: { withAnimation(Motion.layout) { model.closeSideQuestion(store, side.id) } })
                        .environment(\.embedAgent, store.agent)
                        .environment(\.transcriptSession, store.sessionId)
                        .id(side.id)
                        .glassEffectID("btw", in: glassNS)
                        .glassEffectTransition(.materialize)
                        .transition(Motion.tray)
                }
                if !store.queued.isEmpty || store.removedQueued != nil {
                    QueueTray(items: store.queued, running: store.running, canSteer: model.steers(store.agent), collapsed: trayVisible, enabled: composerEnabled,
                              removed: store.removedQueued,
                              edit: { model.unqueue(store, $0); composerFocused = true },
                              delete: removeQueued,
                              sendNow: sendQueuedNow,
                              undo: { model.undoRemoveQueued(store) })
                        .glassEffectID("queue", in: glassNS)
                        .glassEffectTransition(.materialize)
                        .transition(Motion.tray)
                }
                if !commands.isEmpty {
                    CommandPalette(items: commands, compact: trayVisible || !store.queued.isEmpty || !store.sideQuestions.isEmpty,
                                   pick: pickCommand)
                        .glassEffectID("commands", in: glassNS)
                        .glassEffectTransition(.materialize)
                        .transition(Motion.tray)
                }
                macComposer
            }
        }
        .padding(.horizontal, sideMargin)
        .padding(.top, 8)
        .padding(.bottom, 14)
        .animation(Motion.layout, value: permissionRequests.first?.key)
        .animation(Motion.layout, value: questionRequests.first?.key)
        .animation(Motion.layout, value: store.queued)
        .animation(Motion.layout, value: store.sideQuestions.map(\.id))
        .animation(Motion.layout, value: store.runningSubagents.isEmpty)
        .animation(Motion.layout, value: commands.isEmpty)
        .animation(Motion.disclose, value: store.removedQueued)
        .frame(maxWidth: Theme.readingWidth)
        .frame(maxWidth: .infinity)
    }

    private var macComposerShape: RoundedRectangle {
        RoundedRectangle(cornerRadius: Theme.Radius.composer, style: .continuous)
    }

    /// One Liquid Glass card: what the composer is in (shell, side question, a command, an error) and the
    /// attachments on top, the field, and a control bar along the bottom (+, model and effort, mode, quota, context,
    /// send). A focus ring only while typing; at rest the glass's own edge is enough.
    private var macComposer: some View {
        VStack(alignment: .leading, spacing: 0) {
            macComposerBanners
            macComposerField
            macComposerBar
        }
        .glassEffect(.regular.tint(isDropTargeted ? Theme.accent.opacity(0.16) : macComposerTint), in: .rect(cornerRadius: Theme.Radius.composer))
        .glassEffectID("slab", in: glassNS)
        .overlay {
            if isDropTargeted {
                macComposerShape
                    .strokeBorder(AgentAura.color(for: store.agent), style: StrokeStyle(lineWidth: 2, dash: [6, 4]))
                    .allowsHitTesting(false)
            } else if composerFocused {
                macComposerShape
                    .strokeBorder(macComposerFocusGradient, lineWidth: 1.4)
                    .allowsHitTesting(false)
            }
        }
        .shadow(color: composerFocused ? AgentAura.color(for: store.agent).opacity(0.14) : .black.opacity(0.06), radius: composerFocused ? 18 : 10, y: 4)
        .animation(Motion.quick, value: isShell)
        .animation(Motion.quick, value: isBtw)
        .animation(Motion.quick, value: pickedCommand?.name)
        .animation(Motion.quick, value: store.composerError)
        .animation(Motion.quick, value: composerFocused)
        .onChange(of: store.composerError) { _, e in
            if let e { AccessibilityNotification.Announcement(e).post() }
        }
        .photosPicker(isPresented: $showPhotoPicker, selection: $pickerItems, maxSelectionCount: 4, matching: .images)
        .fileImporter(isPresented: $showFileImporter, allowedContentTypes: [.item], allowsMultipleSelection: true) { addFiles(PendingFile.load($0)) }
    }

    /// Handles Finder drag-and-drop onto the macOS composer card.
    private func handleMacDrop(_ providers: [NSItemProvider]) -> Bool {
        guard composerEnabled, !isShell, !isBtw else { return false }
        let fileProviders = providers.filter { $0.hasItemConformingToTypeIdentifier(UTType.fileURL.identifier) }
        guard !fileProviders.isEmpty else { return false }
        for provider in fileProviders {
            provider.loadItem(forTypeIdentifier: UTType.fileURL.identifier, options: nil) { item, _ in
                let url: URL?
                if let data = item as? Data { url = URL(dataRepresentation: data, relativeTo: nil) }
                else if let u = item as? URL { url = u }
                else { url = nil }
                guard let url else { return }
                Task { @MainActor in
                    let ext = url.pathExtension.lowercased()
                    let isImg = ["png", "jpg", "jpeg", "webp", "heic", "tiff", "gif"].contains(ext)
                    if isImg, imageInput, let data = try? Data(contentsOf: url), let jpeg = ImageTools.jpeg(data) {
                        withAnimation(Motion.quick) { images.append(jpeg) }
                    } else {
                        withAnimation(Motion.quick) { addFiles(PendingFile.load(.success([url]))) }
                    }
                }
            }
        }
        return true
    }

    private var macComposerTint: Color {
        if isShell { return Theme.shell.opacity(0.14) }
        if isBtw { return Theme.accent.opacity(0.12) }
        return .clear
    }

    private var macComposerFocusGradient: LinearGradient {
        if isShell {
            return LinearGradient(colors: [Theme.shell.opacity(0.85), Theme.attention.opacity(0.65)], startPoint: .leading, endPoint: .trailing)
        }
        if isBtw {
            return LinearGradient(colors: [Theme.accent.opacity(0.85), Theme.accent.opacity(0.45)], startPoint: .leading, endPoint: .trailing)
        }
        return AgentAura.gradient(for: store.agent)
    }

    /// Vibrant interactive starter shown inside an empty macOS conversation so anyone can start with 1 click.
    private var macEmptyStarter: some View {
        let starters: [(icon: String, title: LocalizedStringKey, prompt: String)] = [
            ("map.fill", "Explain this project", "Give me a concise overview of this project's structure, key files, and how everything fits together."),
            ("clock.arrow.circlepath", "Review recent changes", "Summarize recent git changes and uncommitted work in this folder, highlighting anything risky."),
            ("ant.fill", "Find bugs & edge cases", "Inspect the codebase for subtle bugs, race conditions, or error-handling gaps."),
            ("sparkles", "Suggest improvements", "Identify the highest-impact performance or UX improvements we can make next.")
        ]

        return VStack(spacing: 24) {
            VStack(spacing: 12) {
                MacAgentOrb(agent: store.agent, size: 54, pulsing: false)
                Group {
                    switch store.agent {
                    case "claude": Text("What shall we build with Claude?")
                    case "codex": Text("What shall we build with Codex?")
                    default: Text("What shall we build with Antigravity?")
                    }
                }
                .font(.system(size: 22, weight: .bold))
                .foregroundStyle(Theme.textPrimary)

                if let cwd = store.cwd, !cwd.isEmpty {
                    HStack(spacing: 6) {
                        Image(systemName: "folder.fill")
                            .font(.system(size: 11))
                            .foregroundStyle(Theme.accent)
                        Text(verbatim: model.shortPath(cwd, agent: store.agent))
                            .font(.system(size: 12, design: .monospaced))
                            .foregroundStyle(Theme.textSecondary)
                    }
                    .padding(.horizontal, 11)
                    .padding(.vertical, 5)
                    .background(Theme.macSunkenBg, in: Capsule())
                    .overlay { Capsule().strokeBorder(Theme.macSunkenBorder) }
                }
            }

            LazyVGrid(columns: [GridItem(.flexible(), spacing: 10), GridItem(.flexible(), spacing: 10)], spacing: 10) {
                ForEach(Array(starters.enumerated()), id: \.offset) { _, s in
                    Button {
                        draft = s.prompt
                        send()
                        composerFocused = true
                    } label: {
                        HStack(spacing: 10) {
                            Image(systemName: s.icon)
                                .font(.system(size: 13, weight: .semibold))
                                .foregroundStyle(AgentAura.color(for: store.agent))
                                .frame(width: 28, height: 28)
                                .background(AgentAura.color(for: store.agent).opacity(0.12), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                            Text(s.title)
                                .font(.system(size: 13, weight: .medium))
                                .foregroundStyle(Theme.textPrimary)
                                .lineLimit(1)
                            Spacer(minLength: 4)
                            Image(systemName: "arrow.up.right")
                                .font(.system(size: 10.5, weight: .semibold))
                                .foregroundStyle(Theme.textTertiary)
                        }
                        .padding(.horizontal, 12)
                        .padding(.vertical, 11)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(Theme.macSunkenBg, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                        .overlay { RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(Theme.macSunkenBorder) }
                        .macHover(cornerRadius: 12)
                        .contentShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                    }
                    .buttonStyle(.pressable(scale: 0.985))
                    .disabled(!composerEnabled)
                }
            }
            .frame(maxWidth: 560)
        }
        .frame(maxWidth: .infinity)
        .padding(.top, 56)
    }

    private var macComposerFocusBorder: Color {
        isShell ? Theme.shell.opacity(0.65) : Theme.accent.opacity(0.55)
    }

    private var macHasAttachments: Bool { (!images.isEmpty || !files.isEmpty) && !isShell && !isBtw }

    @ViewBuilder private var macComposerBanners: some View {
        if store.composerError != nil || isShell || isBtw || pickedCommand != nil || macHasAttachments {
            VStack(alignment: .leading, spacing: 6) {
                if let e = store.composerError { composerErrorLine(e).transition(Motion.reveal) }
                if isShell { shellStatus.transition(Motion.reveal) }
                if isBtw { btwStatus.transition(Motion.reveal) }
                if let c = pickedCommand { commandStatus(c).transition(Motion.reveal) }
                if macHasAttachments { macAttachmentStrip }
            }
            .padding(.horizontal, 6).padding(.top, 6)
        }
    }

    private var macAttachmentStrip: some View {
        MacAttachmentFlow {
            ForEach(Array(images.enumerated()), id: \.offset) { i, d in
                if let ui = PlatformImage(data: d) {
                    Image(platformImage: ui).resizable().scaledToFill().frame(width: 48, height: 48)
                        .clipShape(RoundedRectangle(cornerRadius: Theme.Radius.row, style: .continuous))
                        .overlay(RoundedRectangle(cornerRadius: Theme.Radius.row, style: .continuous).strokeBorder(Theme.macSunkenBorder, lineWidth: 1))
                        .overlay(alignment: .topTrailing) {
                            Button { images.remove(at: i) } label: {
                                Image(systemName: "xmark.circle.fill").foregroundStyle(Color.white, Color.black.opacity(0.6))
                            }
                            .buttonStyle(.plain)
                            .offset(x: 4, y: -4)
                            .accessibilityLabel("Remove photo")
                        }
                }
            }
            ForEach(files) { f in
                ComposerFileChip(file: f, uploading: uploading) {
                    files.removeAll { $0.id == f.id }
                    if let e = uploadError, store.composerError == e { store.composerError = nil }
                    uploadError = nil
                }
            }
        }
    }

    private var macComposerField: some View {
        let voiceOwner = "chat.\(store.sessionId)"
        let voiceActive = MacVoiceInput.shared.isRecording(for: voiceOwner)
        return ZStack(alignment: .topLeading) {
            TextField(placeholder, text: $draft, axis: .vertical)
                .lineLimit(1...10)
                .font(isShell ? Theme.MacFont.composerMono : Theme.MacFont.composer)
                .lineSpacing(4)
                .autocorrectionDisabled(isShell)
                // Return sends, Shift- or Option-Return starts a new line (composerKeys). onSubmit, not a key press: an
                // input method uses Return to confirm what is being composed, and that must not send
                .textFieldStyle(.plain)
                .onSubmit { send(); composerFocused = true }
                .focused($composerFocused)
                .disabled(!composerEnabled)
                .onKeyPress(.return, phases: .down) { press in
                    if press.modifiers.contains(.command) { send(); return .handled }
                    return .ignored
                }
                .opacity(voiceActive ? 0 : 1)
                .allowsHitTesting(!voiceActive)

            if voiceActive {
                MacVoiceInPlaceField(
                    ownerID: voiceOwner,
                    font: Theme.MacFont.composer,
                    tint: AgentAura.color(for: store.agent),
                    onTapToEdit: { composerFocused = true }
                )
            }
        }
        .padding(.horizontal, 14).padding(.top, 12).padding(.bottom, 8)
        .frame(maxWidth: .infinity, minHeight: 42, alignment: .topLeading)
        // a click in the card's margin around the text also puts the cursor in the field
        .background {
            Color.clear.contentShape(Rectangle())
                .onTapGesture { if composerEnabled { composerFocused = true } }
        }
        .opacity(composerEnabled ? 1 : 0.5)
    }

    private var macComposerBar: some View {
        HStack(spacing: 4) {
            macLeadingButton
            macShellToggleButton
            if !store.commands.isEmpty && !isShell && !isBtw { macSlashButton }
            if store.modelOption != nil || store.effortOption != nil { macModelEffortButton }
            macModeMenu
            Spacer(minLength: 6)
            HStack(spacing: 5) {
                if detailWidth >= 520 {
                    macQuotaButton
                    macContextIndicator
                }
                if !isShell && !isBtw {
                    MacVoiceButton(
                        ownerID: "chat.\(store.sessionId)",
                        draft: $draft,
                        enabled: composerEnabled,
                        onFocus: { composerFocused = true }
                    )
                }
                actionButton
            }
        }
        .padding(.horizontal, 8)
        .frame(minHeight: 36)
        .padding(.bottom, 7)
    }

    /// Explicit 1-click Shell mode toggle so users never have to guess `!` syntax.
    private var macShellToggleButton: some View {
        Button {
            withAnimation(Motion.quick) {
                if isShell {
                    draft.removeFirst()
                } else {
                    draft = "!" + draft
                }
                composerFocused = true
            }
        } label: {
            Image(systemName: "terminal")
                .font(.system(size: 12.5, weight: .semibold))
                .foregroundStyle(isShell ? Theme.shell : Theme.textSecondary)
                .frame(width: 28, height: 28)
                .background(isShell ? Theme.shell.opacity(0.16) : Color.clear, in: RoundedRectangle(cornerRadius: 7, style: .continuous))
                .macHover(cornerRadius: 7)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(!composerEnabled)
        .help(Text(isShell ? "Exit shell mode" : "Run a shell command (!)"))
    }

    /// Explicit 1-click `/` command palette trigger.
    private var macSlashButton: some View {
        Button {
            withAnimation(Motion.quick) {
                if !draft.hasPrefix("/") { draft = "/" + draft }
                composerFocused = true
            }
        } label: {
            Image(systemName: "command")
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(draft.hasPrefix("/") ? Theme.accent : Theme.textSecondary)
                .frame(width: 28, height: 28)
                .background(draft.hasPrefix("/") ? Theme.accent.opacity(0.14) : Color.clear, in: RoundedRectangle(cornerRadius: 7, style: .continuous))
                .macHover(cornerRadius: 7)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(!composerEnabled)
        .help(Text("Slash commands (/)"))
    }

    private func macBarIcon(_ symbol: String, tint: Color) -> some View {
        Image(systemName: symbol)
            .font(.system(size: 14, weight: .semibold))
            .foregroundStyle(tint)
            .contentTransition(.symbolEffect(.replace))
            .frame(width: 28, height: 28)
            .macHover(cornerRadius: 7)
            .contentShape(Rectangle())
    }

    /// "+" menu (photos, files, side question); in shell or side-question mode a button that leaves the mode.
    @ViewBuilder private var macLeadingButton: some View {
        if isBtw {
            Button { draft = String(draft.dropFirst(4)).trimmingCharacters(in: .whitespaces) } label: {
                macBarIcon("bubble.left.and.bubble.right.fill", tint: Theme.accent)
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Leave side question")
        } else if isShell {
            Button { draft.removeFirst() } label: {
                macBarIcon("terminal.fill", tint: Theme.shell)
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Leave shell mode")
        } else {
            Menu {
                if imageInput {
                    Button { showPhotoPicker = true } label: { Label("Photo Library", systemImage: "photo.on.rectangle") }
                }
                Button { showFileImporter = true } label: { Label("Choose Files", systemImage: "folder") }
                if model.asksSideQuestions(store.agent) {
                    Divider()
                    Button { draft = "/btw " + draft; composerFocused = true } label: { Label("Ask a side question", systemImage: "bubble.left.and.bubble.right") }
                }
            } label: {
                macBarIcon("plus", tint: Theme.textSecondary)
            }
            .menuOrder(.fixed)
            .customLabelMenu()
            .disabled(!composerEnabled)
            .accessibilityLabel("Add")
        }
    }

    /// Model · effort as one flat control; "Default (recommended)" reads "Default".
    private var macModelEffortButton: some View {
        let m = store.modelOption
        let e = store.effortOption
        return Button { showModelEffort = true } label: {
            HStack(spacing: 5) {
                if let m {
                    ProviderIcon(provider: store.agent == "claude" ? .anthropic : Provider.of(m.current.string), size: 14)
                    Text(verbatim: ModelEffortPopover.conciseModelName(m.currentName))
                        .foregroundStyle(Theme.textPrimary)
                } else if let e {
                    Image(systemName: effortIcon(e.current.string))
                        .foregroundStyle(Theme.textPrimary)
                        .contentTransition(.symbolEffect(.replace))
                }
                if let e {
                    if m != nil { Text(verbatim: "·").foregroundStyle(Theme.textTertiary) }
                    Text(verbatim: EffortNames.name(e.current.string ?? "", fallback: e.currentName))
                        .foregroundStyle(m == nil ? Theme.textPrimary : Theme.textSecondary)
                }
                Image(systemName: "chevron.down")
                    .font(.system(size: 9, weight: .bold))
                    .foregroundStyle(Theme.textTertiary)
            }
            .font(Theme.MacFont.composerControl)
            .lineLimit(1)
            .padding(.horizontal, 8).frame(height: 28)
            .macHover(cornerRadius: 7)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .popover(isPresented: $showModelEffort) {
            ModelEffortPopover(
                modelOption: store.modelOption,
                effortOption: store.effortOption,
                agent: store.agent,
                orchestratorEnabled: model.agent(store.agent)?.orchestrator,
                onToggleOrchestrator: { v in model.setOrchestrator(v, agent: store.agent) },
                onSelectModel: { v in
                    if let opt = store.modelOption { model.setConfig(store, option: opt, value: .string(v)) }
                },
                onSelectEffort: { v in
                    if let opt = store.effortOption { model.setConfig(store, option: opt, value: .string(v)) }
                }
            )
        }
    }

    /// The permission mode: neutral normally, tinted in Plan, in the Turbo colour with a hairline when it approves all.
    @ViewBuilder private var macModeMenu: some View {
        let modeChoices: [ConfigChoice] = store.modeOption?.choices ?? store.modes.map { ConfigChoice(value: $0.id, name: $0.name, description: nil, group: nil) }
        let agent = store.agent
        let turbo = model.hasTurbo(agent)
        let current = store.autoApprove && turbo ? "turbo" : (store.modeOption?.current.string ?? store.currentMode ?? "default")
        let approveAll = ModeNames.approvesAll(current)
        let ink: Color = approveAll ? Theme.turbo : (current == "plan" ? Theme.running : Theme.textSecondary)
        let fill: Color = approveAll ? Theme.turbo.opacity(0.12) : (current == "plan" ? Theme.running.opacity(0.10) : Color.clear)
        let text: String = ModeNames.name(current, agent: agent, fallback: modeChoices.first { $0.value == current }?.name ?? String(localized: "Mode"))
        if !modeChoices.isEmpty {
            Menu {
                Picker("Mode", selection: Binding(get: { current }, set: { pickMode($0) })) {
                    ForEach(modeChoices) { c in Label(ModeNames.name(c.value, agent: agent, fallback: c.name), systemImage: modeIcon(c.value)).tag(c.value) }
                    // Antigravity only: Claude Code's own list already has Bypass permissions
                    if turbo { Label("Turbo · approve all", systemImage: "bolt.fill").tag("turbo") }
                }
            } label: {
                HStack(spacing: 5) {
                    Image(systemName: modeIcon(current)).font(.system(size: 12, weight: .semibold))
                    Text(text).lineLimit(1)
                    Image(systemName: "chevron.down").font(.system(size: 9, weight: .bold)).opacity(0.6)
                }
                .font(Theme.MacFont.composerControl)
                .foregroundStyle(ink)
                .padding(.horizontal, 8).frame(height: 28)
                .background(fill, in: RoundedRectangle(cornerRadius: 7, style: .continuous))
                .overlay {
                    if approveAll {
                        RoundedRectangle(cornerRadius: 7, style: .continuous).strokeBorder(Theme.turbo.opacity(0.35), lineWidth: 0.75)
                    }
                }
                .macHover(cornerRadius: 7)
                .contentShape(Rectangle())
            }
            .customLabelMenu()
        }
    }

    /// Remaining quota of the pool the selected model draws from (its tightest window).
    @ViewBuilder private var macQuotaButton: some View {
        let limit = model.quotas[store.agent]?.limiting(forModel: store.modelOption?.current.string, agent: store.agent)
        let pool = limit?.pool
        if model.isConnected {
            Button { showQuota = true } label: {
                HStack(spacing: 5) {
                    if let b = limit?.bucket, let f = b.fraction {
                        RingGauge(fraction: f, size: 12, lineWidth: 1.8, tint: f < 0.4 ? quotaTint(f) : Theme.accent)
                        Text(verbatim: "\(b.shortLabel) \(Int((f * 100).rounded()))%")
                            .foregroundStyle(f < 0.4 ? quotaTint(f) : Theme.textSecondary)
                    } else {
                        RingGauge(fraction: nil, size: 12, lineWidth: 1.8)
                        Text("Quota").foregroundStyle(Theme.textSecondary)
                    }
                }
                .font(.system(size: 11.5).monospacedDigit())
                .lineLimit(1)
                .padding(.horizontal, 7).frame(height: 28)
                .macHover(cornerRadius: 7)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(pool.map { p in Text("\(p.label) quota") } ?? Text("Quota"))
        }
    }

    /// Context-window usage, with its own glyph so it isn't mistaken for quota; the numbers in a tooltip and a menu.
    @ViewBuilder private var macContextIndicator: some View {
        if let u = store.usage, u.size > 0 {
            let f = Double(u.used) / Double(u.size)
            Menu {
                Text("Context: \(compactNumber(u.used)) of \(compactNumber(u.size)) tokens")
            } label: {
                HStack(spacing: 4) {
                    Image(systemName: "text.alignleft").font(.system(size: 11))
                    Text(verbatim: "\(Int((f * 100).rounded()))%").font(.system(size: 11.5).monospacedDigit())
                }
                .foregroundStyle(f > 0.8 ? Theme.attention : Theme.textSecondary)
                .padding(.horizontal, 6).frame(height: 28)
                .macHover(cornerRadius: 7)
                .contentShape(Rectangle())
            }
            .customLabelMenu()
            .help(Text("Context: \(compactNumber(u.used)) of \(compactNumber(u.size)) tokens"))
            .accessibilityLabel("Context \(compactNumber(u.used)) of \(compactNumber(u.size)) tokens")
        }
    }
    #endif

    /// One tap removes a queued message; its row offers Undo for a few seconds, and so does shaking the phone.
    private func removeQueued(_ q: QueuedMessage) {
        model.removeQueued(store, q)
        Haptics.selection()
        AccessibilityNotification.Announcement(String(localized: "Removed")).post()
        guard let undoManager else { return }
        let appModel = model
        undoManager.removeAllActions(withTarget: store)
        undoManager.registerUndo(withTarget: store) { s in
            Task { @MainActor in appModel.undoRemoveQueued(s) }
        }
        // the system's shake alert is titled "Undo " + this
        undoManager.setActionName(String(localized: "Remove Queued Message"))
    }

    /// The draft is a bare "/word" being typed: the commands it could start, Leash's own first, then the agent's in
    /// the order it lists them.
    private var paletteMatches: [AgentCommand] {
        guard composerFocused, draft.hasPrefix("/"), !draft.contains(where: \.isWhitespace) else { return [] }
        let q = draft.dropFirst().lowercased()
        var all: [AgentCommand] = []
        if model.asksSideQuestions(store.agent) {
            all.append(AgentCommand(name: "btw", description: String(localized: "Side question · not added to the conversation"), hint: String(localized: "question")))
        }
        // mid-turn a message is steered into the turn or queued, not run as a command
        if !store.running { all += store.commands.filter { $0.name.lowercased() != "btw" } }
        return q.isEmpty ? all : all.filter { $0.name.lowercased().hasPrefix(q) }
    }

    private func pickCommand(_ c: AgentCommand) {
        draft = "/" + c.name + " "
        composerFocused = true
        Haptics.selection()
    }

    /// A command was picked (or typed) and takes something: what, where shell mode says where it runs.
    private var pickedCommand: AgentCommand? {
        guard !isBtw, draft.hasPrefix("/"), let space = draft.firstIndex(where: \.isWhitespace) else { return nil }
        let name = draft[draft.index(after: draft.startIndex)..<space]
        return store.commands.first { $0.name == name && !($0.hint ?? "").isEmpty }
    }

    private func commandStatus(_ c: AgentCommand) -> some View {
        HStack(spacing: 6) {
            Image(systemName: "slash.circle")
            Text(verbatim: "/" + c.name + " · " + (c.hint ?? ""))
        }
        #if os(macOS)
        .font(Theme.MacFont.composerStatus)
        #else
        .font(.caption.weight(.medium))
        #endif
        .foregroundStyle(Theme.textSecondary)
        .lineLimit(1).truncationMode(.tail)
        .padding(.horizontal, 8).padding(.top, 4)
    }

    /// Why a turn ended early, in words (ACP stop reasons); a failed turn's own notice says what went wrong.
    static func stopText(_ reason: String) -> String {
        switch reason {
        case "agent_exited": return String(localized: "Interrupted by restart")
        case "max_tokens": return String(localized: "Stopped: the reply hit its length limit")
        case "max_turn_requests": return String(localized: "Stopped: too many steps in one turn")
        case "refusal": return String(localized: "The agent declined to continue")
        default: return String(localized: "Stopped")   // cancelled, error, …
        }
    }

    static func canContinueStop(_ reason: String) -> Bool {
        reason == "agent_exited" || reason == "max_tokens" || reason == "max_turn_requests" || reason == "error"
    }

    static func lockText(_ by: String) -> String {
        switch by {
        case "cli": return String(localized: "Claude Code in a terminal on your computer is running a task in this conversation. It reopens here when that finishes.")
        case "claude-desktop": return String(localized: "The Claude desktop app is running a task in this conversation. It reopens here when that finishes.")
        case "antigravity": return String(localized: "The Antigravity desktop app is running a task in this conversation. It reopens here when that finishes.")
        default: return String(localized: "Another device is running a task in this conversation. It reopens here when that finishes.")
        }
    }

    /// "!" at the start of the draft switches the composer to shell mode (like Claude Code's CLI).
    private var isShell: Bool { draft.hasPrefix("!") }
    /// "/btw …" asks a side question (like Claude Code's /btw), for agents the bridge can fork (Claude Code).
    private var isBtw: Bool {
        guard model.asksSideQuestions(store.agent), draft.lowercased().hasPrefix("/btw") else { return false }
        return draft.count == 4 || draft.dropFirst(4).first?.isWhitespace == true
    }
    private var btwQuestion: String { String(draft.dropFirst(4)).trimmingCharacters(in: .whitespacesAndNewlines) }
    private var sideQuestionsFull: Bool { store.sideQuestions.count >= AppModel.maxSideQuestions }
    private var shellCommand: String { String(draft.dropFirst()).trimmingCharacters(in: .whitespacesAndNewlines) }

    private var canSend: Bool {
        guard model.isReady(store.agent) && store.attached else { return false }
        // not held back by a running turn: that is what side questions are for
        if isBtw { return !btwQuestion.isEmpty && !sideQuestionsFull }
        if isShell { return !shellCommand.isEmpty && !store.running && !store.shellRunning }
        if uploading { return false }
        return !draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || !images.isEmpty || !files.isEmpty
    }
    private var composerEnabled: Bool { model.isReady(store.agent) && store.attached }

    private var slab: some View {
        #if os(iOS)
        let voiceOwner = "chat.\(store.sessionId)"
        let iosVoiceActive = IOSVoiceInput.shared.isRecording(for: voiceOwner)
        let iosVoiceCapturing = IOSVoiceInput.shared.isActivelyCapturing(for: voiceOwner)
        #endif
        return VStack(alignment: .leading, spacing: 8) {
            if let e = store.composerError { composerErrorLine(e).transition(Motion.reveal) }
            #if os(iOS)
            if iosVoiceCapturing {
                IOSVoiceStatusBar(
                    ownerID: voiceOwner,
                    draft: $draft,
                    tint: Theme.agentTint(for: store.agent),
                    onError: { store.composerError = $0 }
                )
                .transition(Motion.reveal)
            }
            #endif
            if isShell { shellStatus.transition(Motion.reveal) }
            if isBtw { btwStatus.transition(Motion.reveal) }
            if let c = pickedCommand { commandStatus(c).transition(Motion.reveal) }
            if (!images.isEmpty || !files.isEmpty) && !isShell && !isBtw {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 8) {
                        ForEach(Array(images.enumerated()), id: \.offset) { i, d in
                            if let ui = PlatformImage(data: d) {
                                Image(platformImage: ui).resizable().scaledToFill().frame(width: 56, height: 56)
                                    .clipShape(RoundedRectangle(cornerRadius: Theme.Radius.row, style: .continuous))
                                    .overlay(alignment: .topTrailing) {
                                        Button { images.remove(at: i) } label: {
                                            Image(systemName: "xmark.circle.fill").foregroundStyle(Color.white, Color.black.opacity(0.6))
                                        }
                                        .offset(x: 4, y: -4)
                                        .accessibilityLabel("Remove photo")
                                    }
                            }
                        }
                        ForEach(files) { f in
                            ComposerFileChip(file: f, uploading: uploading) {
                                files.removeAll { $0.id == f.id }
                                if let e = uploadError, store.composerError == e { store.composerError = nil }
                                uploadError = nil
                            }
                        }
                    }
                    .padding(.top, 4).padding(.horizontal, 2)
                }
            }
            HStack(alignment: .bottom, spacing: 8) {
                leadingButton
                ZStack(alignment: .topLeading) {
                    TextField(placeholder, text: $draft, axis: .vertical)
                        .lineLimit(1...8)
                        .font(isShell ? .body.monospaced() : .body)
                        .autocorrectionDisabled(isShell)
                        #if os(iOS)
                        .textInputAutocapitalization(isShell ? .never : .sentences)
                        .keyboardType(isShell ? .asciiCapable : .default)
                        #else
                        // Return sends, Shift- or Option-Return starts a new line (composerKeys). onSubmit, not a key press: an
                        // input method uses Return to confirm what is being composed, and that must not send
                        .textFieldStyle(.plain)
                        .onSubmit { send(); composerFocused = true }
                        #endif
                        .focused($composerFocused)
                        #if os(macOS)
                        // macOS .body is 13 pt: symmetric vertical padding centres single-line text optically with the 34 pt buttons
                        .padding(.vertical, 6)
                        #else
                        // one line is exactly as tall as the 34 pt buttons; more lines grow upward with the buttons staying
                        // on the last line (the HStack is bottom-aligned). The line box reserves descender room, so the
                        // glyphs sit ~2 pt above its centre: the padding is shifted down by that to centre them optically
                        // on the + and send circles.
                        .padding(.top, 8)
                        .padding(.bottom, 4)
                        .opacity(iosVoiceActive ? 0 : 1)
                        .allowsHitTesting(!iosVoiceActive)
                        #endif
                        .frame(minHeight: 34)
                        .disabled(!composerEnabled)
                        .onKeyPress(.return, phases: .down) { press in
                            if press.modifiers.contains(.command) { send(); return .handled }
                            return .ignored
                        }
                    #if os(iOS)
                    if iosVoiceActive {
                        IOSVoiceInPlaceField(
                            ownerID: voiceOwner,
                            font: .body,
                            tint: Theme.agentTint(for: store.agent),
                            onTapToEdit: { composerFocused = true }
                        )
                        .padding(.top, 8)
                        .padding(.bottom, 4)
                        .frame(maxWidth: .infinity, minHeight: 34, alignment: .leading)
                    }
                    #endif
                }
                #if os(iOS)
                if !isShell && !isBtw {
                    IOSVoiceButton(
                        ownerID: voiceOwner,
                        draft: $draft,
                        enabled: composerEnabled,
                        onStartCapture: {
                            composerFocused = false
                            clearComposerError()
                        },
                        onError: { store.composerError = $0 },
                        onMissingApiKey: {}
                    )
                }
                #endif
                actionButton
            }
        }
        .padding(.horizontal, 8).padding(.vertical, 6)
        .frame(minHeight: 48)
        .glassEffect(.regular.tint(slabTint), in: .rect(cornerRadius: Theme.Radius.composer))
        .glassEffectID("slab", in: glassNS)
        .opacity(composerEnabled ? 1 : 0.5)
        .animation(Motion.quick, value: isShell)
        .animation(Motion.quick, value: isBtw)
        .animation(Motion.quick, value: pickedCommand?.name)
        .animation(Motion.quick, value: store.composerError)
        #if os(iOS)
        .animation(Motion.quick, value: iosVoiceCapturing)
        #endif
        .onChange(of: store.composerError) { _, e in
            if let e { AccessibilityNotification.Announcement(e).post() }
        }
        .photosPicker(isPresented: $showPhotoPicker, selection: $pickerItems, maxSelectionCount: 4, matching: .images)
        .fileImporter(isPresented: $showFileImporter, allowedContentTypes: [.item], allowsMultipleSelection: true) { addFiles(PendingFile.load($0)) }
    }

    /// Files picked or pasted; the ones that can't go are named in the composer.
    private func addFiles(_ r: (files: [PendingFile], tooLarge: [String], unreadable: [String])) {
        files += r.files
        if !r.tooLarge.isEmpty { store.composerError = String(localized: "Files over 25 MB can't be attached: \(r.tooLarge.joined(separator: ", "))"); Haptics.error() }
        else if !r.unreadable.isEmpty { store.composerError = String(localized: "Couldn't read: \(r.unreadable.joined(separator: ", "))"); Haptics.error() }
    }

    private var slabTint: Color {
        if isShell { return Theme.shell.opacity(0.16) }
        if isBtw { return Theme.accent.opacity(0.14) }
        #if os(iOS)
        if IOSVoiceInput.shared.isActivelyCapturing(for: "chat.\(store.sessionId)") {
            return Theme.danger.opacity(0.08)
        }
        #endif
        return .clear   // plain Liquid Glass, as the system's search field
    }

    /// "+" menu (photos, files, side question); in shell or side-question mode a button that leaves the mode.
    @ViewBuilder private var leadingButton: some View {
        if isBtw {
            Button { draft = String(draft.dropFirst(4)).trimmingCharacters(in: .whitespaces); Haptics.selection() } label: {
                Image(systemName: "bubble.left.and.bubble.right.fill").font(.body.weight(.semibold)).foregroundStyle(Theme.accent).frame(width: 34, height: 34)
                    .contentTransition(.symbolEffect(.replace))
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Leave side question")
        } else if isShell {
            Button { draft.removeFirst(); Haptics.selection() } label: {
                Image(systemName: "terminal.fill").font(.body.weight(.semibold)).foregroundStyle(Theme.shell).frame(width: 34, height: 34)
                    .contentTransition(.symbolEffect(.replace))
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Leave shell mode")
        } else {
            Menu {
                if imageInput {
                    Button { showPhotoPicker = true } label: { Label("Photo Library", systemImage: "photo.on.rectangle") }
                }
                Button { showFileImporter = true } label: { Label("Choose Files", systemImage: "folder") }
                if model.asksSideQuestions(store.agent) {
                    Divider()
                    Button { draft = "/btw " + draft; composerFocused = true } label: { Label("Ask a side question", systemImage: "bubble.left.and.bubble.right") }
                }
            } label: {
                Image(systemName: "plus").font(.body.weight(.semibold)).foregroundStyle(Theme.textSecondary).frame(width: 34, height: 34)
                    .contentTransition(.symbolEffect(.replace))
            }
            .menuOrder(.fixed)
            .customLabelMenu()
            .disabled(!composerEnabled)
            .accessibilityLabel("Add")
        }
    }

    /// What went wrong with what is in the composer (ChatStore.composerError); the × puts it away.
    private func composerErrorLine(_ message: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 6) {
            Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(Theme.danger)
            Text(verbatim: message).foregroundStyle(Theme.textPrimary)
                .frame(maxWidth: .infinity, alignment: .leading)
            // a 20 pt glyph with a 44 pt hit area that doesn't grow the line
            Button { store.composerError = nil; uploadError = nil } label: {
                Image(systemName: "xmark").font(.caption2.weight(.bold)).foregroundStyle(Theme.textSecondary)
                    .frame(width: 20, height: 20)
                    .padding(12)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.pressable)
            .padding(-12)
            .accessibilityLabel("Dismiss")
        }
        #if os(macOS)
        .font(Theme.MacFont.composerStatus)
        #else
        .font(.caption.weight(.medium))
        #endif
        .padding(.leading, 8).padding(.trailing, 4).padding(.top, 4)
    }

    /// What a side question is, or why another one can't be asked yet.
    private var btwStatus: some View {
        HStack(spacing: 6) {
            Image(systemName: sideQuestionsFull ? "hourglass" : "bubble.left.and.bubble.right")
            if sideQuestionsFull { Text("Close a side question to ask another") } else { Text("Side question · not added to the conversation") }
        }
        #if os(macOS)
        .font(Theme.MacFont.composerStatus)
        #else
        .font(.caption.weight(.medium))
        #endif
        .foregroundStyle(sideQuestionsFull ? Theme.textSecondary : Theme.accent)
        .lineLimit(1).truncationMode(.tail)
        .padding(.horizontal, 8).padding(.top, 4)
    }

    /// Where the command runs, or why it can't run yet.
    @ViewBuilder private var shellStatus: some View {
        HStack(spacing: 6) {
            if store.shellRunning {
                ActivitySpinner(size: 12, color: Theme.shell)
                Text("Running…")
            } else if store.running {
                Image(systemName: "hourglass")
                Text("Shell commands run when the agent finishes")
            } else {
                Image(systemName: "terminal")
                Text("Shell · \(store.cwd.map { model.shortPath($0, agent: store.agent) } ?? "~")")
            }
        }
        #if os(macOS)
        .font(Theme.MacFont.composerStatus)
        #else
        .font(.caption.weight(.medium))
        #endif
        .foregroundStyle(store.running ? Theme.textSecondary : Theme.shell)
        .lineLimit(1).truncationMode(.middle)
        .padding(.horizontal, 8).padding(.top, 4)
    }

    private var placeholder: String {
        if !model.isReady(store.agent) { return model.isConnected ? String(localized: "\(model.agentLabel(store.agent)) is not running") : String(localized: "Bridge offline…") }
        if store.running { return String(localized: "Queue a message…") }
        switch store.agent {
        case "claude": return String(localized: "Ask Claude…")
        case "codex": return String(localized: "Ask Codex…")
        default: return String(localized: "Ask Antigravity…")
        }
    }

    private var hasDraft: Bool {
        !draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || !images.isEmpty || !files.isEmpty
    }

    /// What the primary circle shows. One control whose fill and symbol morph in place between these.
    private enum ActionGlyph: Equatable {
        case stop
        case send(shell: Bool)
        case disabled(shell: Bool)

        var symbol: String {
            switch self {
            case .stop: return "stop.fill"
            case .send(let shell), .disabled(let shell): return shell ? "return" : "arrow.up"
            }
        }
        var isDisabled: Bool {
            if case .disabled = self { return true }
            return false
        }
    }

    private var actionGlyph: ActionGlyph {
        if store.running && !hasDraft { return .stop }
        return canSend ? .send(shell: isShell) : .disabled(shell: isShell)
    }

    private var actionButton: some View {
        HStack(spacing: 6) {
            if store.running && hasDraft {
                secondaryStop.transition(Motion.trailingPop)
            }
            primaryControl
        }
        .animation(Motion.quick, value: store.running)
        .animation(Motion.quick, value: hasDraft)
    }

    /// Smaller stop next to send while a draft is waiting; its 28 pt look keeps a 44 pt hit area without growing the row.
    private var secondaryStop: some View {
        Button(action: stopTurn) {
            #if os(macOS)
            Image(systemName: "stop.fill").font(.system(size: 10, weight: .bold)).foregroundStyle(Theme.textSecondary)
                .frame(width: 28, height: 28)
                .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).strokeBorder(Theme.macCardBorder, lineWidth: 1))
                .padding(8)
                .contentShape(Rectangle())
            #else
            Image(systemName: "stop.fill").font(.caption).foregroundStyle(Theme.textSecondary)
                .frame(width: 28, height: 28).overlay(Circle().stroke(Theme.hairline, lineWidth: 1.5))
                .padding(8)
                .contentShape(Rectangle())
            #endif
        }
        .buttonStyle(.plain)
        .padding(-8)
        .accessibilityLabel("Stop")
    }

    /// Stop / send / run share one circle. The plain button and the steer menu are both always mounted with the
    /// same glyph, so the glyph morphs in place in both and only the live one shows (switching it doesn't animate).
    private var primaryControl: some View {
        let glyph = actionGlyph
        let menuLive = store.running && model.steers(store.agent) && hasDraft && !isShell && !isBtw
        return ZStack {
            primaryButton(glyph).actionLayer(live: !menuLive)
            steerMenu(glyph).actionLayer(live: menuLive)
        }
    }

    private func primaryButton(_ glyph: ActionGlyph) -> some View {
        Button {
            if glyph == .stop { stopTurn() } else { send() }
        } label: {
            primaryGlyph(glyph)
        }
        .buttonStyle(.plain)
        .disabled(glyph.isDisabled)
        .accessibilityLabel(glyph == .stop ? Text("Stop") : (isShell ? Text("Run") : (isBtw ? Text("Ask") : Text("Send"))))
    }

    // tap: queue for the end of the turn; touch and hold: send right after the current step finishes (without cancelling tools).
    private func steerMenu(_ glyph: ActionGlyph) -> some View {
        Menu {
            Button(action: sendNext) { Label("Send Next", systemImage: "forward.end.fill") }
        } label: {
            primaryGlyph(glyph)
        } primaryAction: {
            send()
        }
        .menuStyle(.button)
        .buttonStyle(.plain)
        #if os(macOS)
        .menuIndicator(.hidden)
        #endif
        .disabled(glyph.isDisabled)
        .accessibilityLabel(Text("Send"))
        .accessibilityAction(named: Text("Send Next"), sendNext)
    }

    private func primaryGlyph(_ glyph: ActionGlyph) -> some View {
        #if os(macOS)
        // the Mac's bar: a 30 pt rounded square
        return Image(systemName: glyph.symbol)
            .font(.system(size: glyph == .stop ? 11 : 13, weight: .bold))
            .foregroundStyle(glyphForeground(glyph))
            .contentTransition(.symbolEffect(.replace))
            .frame(width: 30, height: 30)
            .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(glyphFill(glyph)))
            .animation(Motion.quick, value: glyph)
        #else
        return Image(systemName: glyph.symbol)
            .font(glyph == .stop ? .caption.weight(.bold) : .body.weight(.bold))
            .foregroundStyle(glyphForeground(glyph))
            .contentTransition(.symbolEffect(.replace))
            .frame(width: 34, height: 34)
            .background(Circle().fill(glyphFill(glyph)))
            .scaleEffect(glyph.isDisabled ? 0.92 : 1)
            .animation(Motion.quick, value: glyph)
        #endif
    }

    private func glyphForeground(_ glyph: ActionGlyph) -> Color {
        switch glyph {
        case .stop:
            #if os(macOS)
            return Theme.macCanvas
            #else
            return Theme.bgBase
            #endif
        case .send: return Color.white
        case .disabled: return Theme.textTertiary
        }
    }

    private func glyphFill(_ glyph: ActionGlyph) -> Color {
        switch glyph {
        case .stop: return Theme.textPrimary
        case .send(let shell): return shell ? Theme.shell : Theme.accent
        case .disabled:
            #if os(macOS)
            return Theme.macHoverBg
            #else
            return Theme.hairline
            #endif
        }
    }

    private func stopTurn() {
        model.cancel(store)
        stopTick += 1
    }

    /// Inject the draft (plus anything queued) right after the current step finishes, without cancelling running tools.
    private func sendNext() {
        #if os(macOS)
        if MacVoiceInput.shared.isRecording(for: "chat.\(store.sessionId)") {
            MacVoiceInput.shared.stop(skipFinalDecode: true)
        }
        #else
        if IOSVoiceInput.shared.isRecording(for: "chat.\(store.sessionId)") {
            IOSVoiceInput.shared.stop(skipFinalDecode: true)
        }
        #endif
        guard canSend, !isShell, !isBtw else { return }
        clearComposerError()
        let wasAtEnd = pinned && lastExactAtEnd
        withAnimation(Motion.layout) {
            sendDraft(steer: store.running)
            pinned = true
        }
        if files.isEmpty { followSend(wasAtEnd: wasAtEnd) }
        sendTick += 1
    }

    private func continueInterruptedTurn() {
        clearComposerError()
        let wasAtEnd = pinned && lastExactAtEnd
        withAnimation(Motion.layout) {
            model.continueTurn(store)
            pinned = true
        }
        followSend(wasAtEnd: wasAtEnd)
        sendTick += 1
    }

    private func sendQueuedNow() {
        clearComposerError()
        let wasAtEnd = pinned && lastExactAtEnd
        withAnimation(Motion.layout) {
            model.sendQueued(store)
            pinned = true
        }
        followSend(wasAtEnd: wasAtEnd)
        sendTick += 1
    }

    /// The draft clears, the message rises into the transcript and the scroll follows it.
    private func send() {
        #if os(macOS)
        if MacVoiceInput.shared.isRecording(for: "chat.\(store.sessionId)") {
            MacVoiceInput.shared.stop(skipFinalDecode: true)
        }
        #else
        if IOSVoiceInput.shared.isRecording(for: "chat.\(store.sessionId)") {
            IOSVoiceInput.shared.stop(skipFinalDecode: true)
        }
        #endif
        guard canSend else { return }
        clearComposerError()
        if isBtw {
            // answered beside the conversation: no steering, no queue, no scroll
            withAnimation(Motion.layout) { model.askSideQuestion(store, btwQuestion); draft = "" }
            sendTick += 1
            return
        }
        let wasAtEnd = pinned && lastExactAtEnd
        #if os(macOS)
        // On macOS, snap the composer height back in one clean frame (no inset-vs-scroll fight) and let
        // MacTranscriptList's CADisplayLink spring own the entire 120fps glide to the sent message.
        var t = Transaction()
        t.disablesAnimations = true
        withTransaction(t) {
            if isShell {
                model.runShell(store, command: shellCommand)
                draft = ""
            } else {
                sendDraft(steer: false)
            }
            pinned = true
        }
        #else
        withAnimation(Motion.layout) {
            if isShell {
                model.runShell(store, command: shellCommand)
                draft = ""
            } else {
                sendDraft(steer: false)
            }
            pinned = true
        }
        #endif
        if isShell || files.isEmpty { followSend(wasAtEnd: wasAtEnd) }
        sendTick += 1
    }

    private func clearComposerError() {
        store.composerError = nil
        uploadError = nil
    }

    /// Text, photos and files go out as one message; picked files are stored on the agent's host first and the
    /// prompt points at them. The composer keeps them (and shows why) if an upload fails.
    private func sendDraft(steer: Bool) {
        let text = draft.trimmingCharacters(in: .whitespacesAndNewlines)
        let imgs = images
        guard !files.isEmpty else {
            model.send(store, text: text, images: imgs, steer: steer)
            draft = ""; images = []
            return
        }
        let picked = files
        uploading = true
        Task {
            defer { uploading = false }
            do {
                var links: [JSON] = []
                for f in picked { links.append(try await model.upload(f, to: store)) }
                withAnimation(Motion.layout) {
                    model.send(store, text: text, images: imgs, attachments: links, steer: steer && store.running)
                    if draft.trimmingCharacters(in: .whitespacesAndNewlines) == text { draft = "" }
                    if images == imgs { images = [] }
                    files.removeAll { f in picked.contains { $0.id == f.id } }
                }
                if pinned { followSend(wasAtEnd: lastExactAtEnd) }
            } catch {
                store.composerError = error.localizedDescription
                uploadError = store.composerError
                Haptics.error()
            }
        }
    }

    // MARK: selector chips
    private struct ChipOverflow: Equatable {
        var leading = false
        var trailing = false
    }

    private var chipRow: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                if store.modelOption != nil || store.effortOption != nil { modelEffortChip }
                modeChip
                quotaChip
                contextChip
            }
            .padding(.vertical, 2)
        }
        .contentMargins(.horizontal, 12, for: .scrollContent)
        .onScrollGeometryChange(for: ChipOverflow.self) { g in
            let hasOverflow = g.contentSize.width > g.containerSize.width + 1
            let visibleLeading = g.contentOffset.x + g.contentInsets.leading
            let visibleTrailing = visibleLeading + g.containerSize.width
            return ChipOverflow(
                leading: hasOverflow && visibleLeading > 1,
                trailing: hasOverflow && visibleTrailing < g.contentSize.width - 1
            )
        } action: { _, next in
            if chipOverflow != next { chipOverflow = next }
        }
        .mask {
            HStack(spacing: 0) {
                LinearGradient(
                    stops: [
                        .init(color: .clear, location: 0),
                        .init(color: .black.opacity(0.25), location: 0.3),
                        .init(color: .black.opacity(0.75), location: 0.7),
                        .init(color: .black, location: 1)
                    ],
                    startPoint: .leading,
                    endPoint: .trailing
                )
                .frame(width: chipOverflow.leading ? 24 : 0)
                Rectangle().fill(.black)
                LinearGradient(
                    stops: [
                        .init(color: .black, location: 0),
                        .init(color: .black.opacity(0.75), location: 0.3),
                        .init(color: .black.opacity(0.25), location: 0.7),
                        .init(color: .clear, location: 1)
                    ],
                    startPoint: .leading,
                    endPoint: .trailing
                )
                .frame(width: chipOverflow.trailing ? 40 : 0)
            }
        }
        .animation(Motion.quick, value: chipOverflow)
    }

    private var modelEffortChip: some View {
        let m = store.modelOption
        let e = store.effortOption
        return Button { showModelEffort = true } label: {
            HStack(spacing: 6) {
                if let m {
                    ProviderIcon(provider: store.agent == "claude" ? .anthropic : Provider.of(m.current.string), size: 15)
                    Text(verbatim: shortModel(m.currentName))
                        .font(.footnote.weight(.medium))
                        .foregroundStyle(Theme.textPrimary)
                        .lineLimit(1)
                } else if let e {
                    Image(systemName: effortIcon(e.current.string))
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(Theme.textPrimary)
                        .contentTransition(.symbolEffect(.replace))
                }
                if let e {
                    if m != nil {
                        Text(verbatim: "·")
                            .font(.footnote.weight(.medium))
                            .foregroundStyle(Theme.textTertiary)
                    }
                    Text(verbatim: EffortNames.name(e.current.string ?? "", fallback: e.currentName))
                        .font(.footnote.weight(m == nil ? .medium : .regular))
                        .foregroundStyle(m == nil ? Theme.textPrimary : Theme.textSecondary)
                        .lineLimit(1)
                }
                Image(systemName: "chevron.down")
                    .font(.system(size: 9, weight: .bold))
                    .foregroundStyle(Theme.textTertiary)
            }
            .padding(.horizontal, 12).frame(height: 32)
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .glassEffect(.regular.interactive(), in: .capsule)
        .popover(isPresented: $showModelEffort) {
            ModelEffortPopover(
                modelOption: store.modelOption,
                effortOption: store.effortOption,
                agent: store.agent,
                orchestratorEnabled: model.agent(store.agent)?.orchestrator,
                onToggleOrchestrator: { v in model.setOrchestrator(v, agent: store.agent) },
                onSelectModel: { v in
                    if let opt = store.modelOption {
                        model.setConfig(store, option: opt, value: .string(v))
                        Haptics.selection()
                    }
                },
                onSelectEffort: { v in
                    if let opt = store.effortOption {
                        model.setConfig(store, option: opt, value: .string(v))
                    }
                }
            )
            .presentationCompactAdaptation(.popover)
        }
    }

    /// Remaining quota of the pool the selected model draws from (its tightest window).
    @ViewBuilder private var quotaChip: some View {
        let limit = model.quotas[store.agent]?.limiting(forModel: store.modelOption?.current.string, agent: store.agent)
        let pool = limit?.pool
        if model.isConnected {
            Button { showQuota = true } label: {
                HStack(spacing: 5) {
                    if let b = limit?.bucket, let f = b.fraction {
                        RingGauge(fraction: f, size: 13, lineWidth: 2, tint: f < 0.4 ? quotaTint(f) : Theme.accent)
                        Text(verbatim: "\(b.shortLabel) \(Int((f * 100).rounded()))%")
                            .font(.footnote.monospacedDigit()).foregroundStyle(f < 0.4 ? quotaTint(f) : Theme.textSecondary)
                            .lineLimit(1)
                    } else {
                        RingGauge(fraction: nil, size: 13, lineWidth: 2)
                        Text("Quota").font(.footnote).foregroundStyle(Theme.textSecondary)
                            .lineLimit(1)
                    }
                }
                .padding(.horizontal, 12).frame(height: 32)
                .contentShape(Capsule())
            }
            .buttonStyle(.plain)
            .glassEffect(.regular.interactive(), in: .capsule)
            .matchedTransitionSource(id: "quota", in: quotaNS)
            .accessibilityLabel(pool.map { p in Text("\(p.label) quota") } ?? Text("Quota"))
        }
    }

    /// Context-window usage, labelled so it isn't mistaken for quota.
    @ViewBuilder private var contextChip: some View {
        if let u = store.usage, u.size > 0 {
            let f = Double(u.used) / Double(u.size)
            Menu {
                Text("Context: \(compactNumber(u.used)) of \(compactNumber(u.size)) tokens")
            } label: {
                HStack(spacing: 5) {
                    Image(systemName: "text.alignleft").font(.caption)
                    Text(verbatim: "\(Int((f * 100).rounded()))%").font(.footnote.monospacedDigit())
                }
                .foregroundStyle(f > 0.8 ? Theme.attention : Theme.textSecondary)
                .padding(.horizontal, 12).frame(height: 32)
            }
            .customLabelMenu()
            .glassEffect(.regular.interactive(), in: .capsule)
            .accessibilityLabel("Context \(compactNumber(u.used)) of \(compactNumber(u.size)) tokens")
        }
    }

    @ViewBuilder private var modeChip: some View {
        let modeChoices: [ConfigChoice] = store.modeOption?.choices ?? store.modes.map { ConfigChoice(value: $0.id, name: $0.name, description: nil, group: nil) }
        let agent = store.agent
        let turbo = model.hasTurbo(agent)
        let current = store.autoApprove && turbo ? "turbo" : (store.modeOption?.current.string ?? store.currentMode ?? "default")
        let approveAll = ModeNames.approvesAll(current)
        let chipTint: Color = approveAll ? Theme.turbo : (current == "plan" ? Theme.running : Theme.textPrimary)
        let glass: Glass = approveAll ? Glass.regular.tint(Theme.turbo.opacity(0.14)).interactive() : Glass.regular.interactive()
        let chipText: String = ModeNames.name(current, agent: agent, fallback: modeChoices.first { $0.value == current }?.name ?? String(localized: "Mode"))
        if !modeChoices.isEmpty {
            Menu {
                Picker("Mode", selection: Binding(get: { current }, set: { pickMode($0) })) {
                    ForEach(modeChoices) { c in Label(ModeNames.name(c.value, agent: agent, fallback: c.name), systemImage: modeIcon(c.value)).tag(c.value) }
                    // Antigravity only: Claude Code's own list already has Bypass permissions
                    if turbo { Label("Turbo · approve all", systemImage: "bolt.fill").tag("turbo") }
                }
            } label: {
                ChipLabel(icon: modeIcon(current), text: chipText)
            }
            .customLabelMenu()
            .tint(chipTint)
            .glassEffect(glass, in: .capsule)
            .overlay {
                if approveAll {
                    Capsule()
                        .stroke(Theme.turbo.opacity(0.35), lineWidth: 0.75)
                        .allowsHitTesting(false)
                }
            }
        }
    }

    private func shortModel(_ n: String) -> String { ModelEffortPopover.shortModelName(n) }
    private func effortIcon(_ v: String?) -> String {
        switch v {
        case "low": return "gauge.with.dots.needle.33percent"
        case "medium": return "gauge.with.dots.needle.50percent"
        case "high": return "gauge.with.dots.needle.67percent"
        default: return "gauge.with.dots.needle.100percent"
        }
    }
    private func modeIcon(_ v: String) -> String {
        switch v {
        case "accept-edits", "acceptEdits": return "pencil.line"
        case "bypassPermissions": return "exclamationmark.shield"
        case "dontAsk": return "hand.raised.slash"
        case "auto": return "wand.and.sparkles"
        case "plan": return "list.bullet.clipboard"
        case "turbo": return "bolt.fill"
        default: return "hand.raised"
        }
    }

    // MARK: top banner for other sessions waiting on you
    @ViewBuilder private var otherSessionsBanner: some View {
        let others = model.pending.values.filter { $0.sessionId != store.sessionId }.sorted { $0.key < $1.key }
        if let first = others.first {
            Button { if let sid = first.sessionId { openSession(sid) } } label: {
                HStack(spacing: 10) {
                    Image(systemName: "hand.raised.fill").foregroundStyle(Theme.attention)
                    Group {
                        if others.count > 1 { Text("\(others.count) other conversations need you") } else { Text("Another conversation needs approval") }
                    }
                    #if os(macOS)
                    .font(.system(size: 12.5, weight: .medium)).lineLimit(1)
                    #else
                    .font(.subheadline.weight(.medium)).lineLimit(1)
                    #endif
                    Spacer(minLength: 4)
                    Image(systemName: "chevron.right").font(.caption.weight(.semibold)).foregroundStyle(Theme.textTertiary)
                }
                .padding(.horizontal, 16).frame(height: 40)
            }
            .buttonStyle(.plain)
            .glassEffect(.regular.tint(Theme.attention.opacity(0.35)).interactive(), in: .capsule)
            .padding(.horizontal, 16).padding(.bottom, 4)
            .transition(Motion.banner)
        }
    }

    /// What acts on this conversation's folder; the context and quota live in the chips below.
    private var moreMenu: some View {
        Menu {
            Button(action: startNewHere) { Label("New Conversation Here", systemImage: "square.and.pencil") }
                .disabled(store.cwd == nil || startingNew || !model.isReady(store.agent))
            Divider()
            Button { showFiles = true } label: { Label("Browse Files", systemImage: "folder") }
                .disabled(store.cwd == nil || !model.isConnected)
            #if os(macOS)
            Button { draft = "!" + draft; composerFocused = true } label: { Label("Run Shell Command", systemImage: "terminal") }
                .disabled(isShell || isBtw || !composerEnabled)
            #else
            Button {
                Haptics.selection()
                if !iosComposer.draft.hasPrefix("!") { iosComposer.draft = "!" + iosComposer.draft }
                iosComposer.focusTick += 1
            } label: { Label("Run Shell Command", systemImage: "terminal") }
                .disabled(!composerEnabled)
            #endif
            if let cwd = store.cwd {
                Button {
                    Platform.copy(cwd)
                    Haptics.impact(.light, intensity: 0.65)
                    #if os(iOS)
                    IOSToastCenter.shared.show(String(localized: "Copied path"), systemImage: "doc.on.doc")
                    #endif
                } label: { Label("Copy Folder Path", systemImage: "doc.on.doc") }
            }
            if model.hasCliList(store.agent) {
                Button(action: showInCli) {
                    Label("Show on Computer", systemImage: "desktopcomputer")
                    Text(store.listedInCli == true ? "Already in Claude Code's /resume" : "Adds it to Claude Code's /resume")
                }
                .disabled(store.listedInCli == true || showingInCli || !model.isConnected)
            }
            #if os(iOS)
            if openTeamThread != nil {
                IOSChatTeamMenuItem(sessionId: store.sessionId, agent: store.agent,
                                    title: store.title ?? String(localized: "Conversation")) { teamHandOver = $0 }
            }
            #endif
        } label: {
            Image(systemName: "ellipsis")
        }
        .menuOrder(.fixed)
    }

    /// Claude Code on the computer leaves conversations started here out of /resume until the bridge relabels them.
    private func showInCli() {
        guard !showingInCli else { return }
        showingInCli = true
        Task {
            do { try await model.showInCli(store); Haptics.success() }
            catch { cliError = error.localizedDescription; Haptics.error() }
            showingInCli = false
        }
    }

    /// A fresh conversation in this folder, replacing this one on the stack (Back goes to the list).
    private func startNewHere() {
        guard let cwd = store.cwd, !startingNew else { return }
        startingNew = true
        let agent = store.agent, here = store.sessionId
        Task {
            do {
                let id = try await model.newSession(cwd: cwd, agent: agent)
                startingNew = false
                Haptics.impact(.medium)
                // only if the user is still here; a late answer must not pull them out of wherever they went
                if model.visibleSessionId == here { openSession(id) }
            } catch {
                startingNew = false
                newError = error.localizedDescription
                Haptics.error()
            }
        }
    }
}

struct AnswerView: View {
    let item: MessageItem
    var live = false
    #if os(macOS)
    @State private var hovering = false
    @State private var copied = false
    #endif
    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            MarkdownView(text: item.text, live: live)
            if !item.images.isEmpty || !item.files.isEmpty { MessageAttachments(images: item.images, files: item.files) }
            #if os(macOS)
            if !live {
                HStack(spacing: 0) {
                    copyButton
                    Spacer(minLength: 0)
                }
                .padding(.top, -4)
            }
            #endif
        }
            .frame(maxWidth: .infinity, alignment: .leading)
            .messageMenu(item.text, markdown: true)
            #if os(macOS)
            .onHover { hovering = $0 }
            #endif
    }

    #if os(macOS)
    private var copyButton: some View {
        Button {
            Platform.copy(item.text)
            MacToastCenter.shared.show(String(localized: "Copied response"), systemImage: "doc.on.doc")
            copied = true
            Task {
                try? await Task.sleep(for: .seconds(1.5))
                copied = false
            }
        } label: {
            HStack(spacing: 4) {
                Image(systemName: copied ? "checkmark" : "doc.on.doc")
                    .contentTransition(.symbolEffect(.replace))
                Text(copied ? "Copied" : "Copy response")
            }
            .font(Theme.MacFont.meta)
            .foregroundStyle(copied ? Theme.success : Theme.textTertiary)
            .padding(.horizontal, 6).padding(.vertical, 3)
            .macHover(cornerRadius: 6)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .padding(.leading, -6)
        .opacity(hovering || copied ? 1 : 0)
        .allowsHitTesting(hovering || copied)
        .animation(Motion.quick, value: hovering)
        .animation(Motion.quick, value: copied)
        .help("Copy response")
        .accessibilityLabel("Copy response")
    }
    #endif
}

/// Each CLI's own names for its permission modes, localized (the agents send English names).
enum ModeNames {
    static func name(_ id: String, agent: String, fallback: String) -> String {
        if agent == "codex" {
            // Codex (codex-acp): its approval presets
            switch id {
            case "read-only": return String(localized: "Read-only")
            case "workspace-write": return String(localized: "Workspace access")
            case "agent": return String(localized: "Auto review")
            case "agent-full-access": return String(localized: "Full access")
            default: return fallback
            }
        }
        if agent == "claude" {
            // Claude Code (claude-agent-acp): default = "Manual", the CLI's --permission-mode manual
            switch id {
            case "default": return String(localized: "Manual")
            case "acceptEdits": return String(localized: "Accept edits")
            case "plan": return String(localized: "Plan")
            case "auto": return String(localized: "Auto")
            case "dontAsk": return String(localized: "Don't ask")
            case "bypassPermissions": return String(localized: "Bypass permissions")
            default: return fallback
            }
        }
        // Antigravity (agy acp), plus Leash's bridge-side "turbo"
        switch id {
        case "default": return String(localized: "Default")
        case "accept-edits": return String(localized: "Accept edits")
        case "auto": return String(localized: "Auto")
        case "plan": return String(localized: "Plan")
        case "turbo": return String(localized: "Turbo")
        default: return fallback
        }
    }

    /// Modes that run everything without asking: agy's Turbo, Claude Code's Bypass permissions.
    static func approvesAll(_ id: String) -> Bool { id == "turbo" || id == "bypassPermissions" }
}

enum EffortNames {
    static func name(_ id: String, fallback: String) -> String {
        switch id {
        case "low": return String(localized: "Low")
        case "medium": return String(localized: "Medium")
        case "high": return String(localized: "High")
        case "xhigh": return String(localized: "Extra")
        case "max": return String(localized: "Max")
        case "default": return String(localized: "Default")
        default: return fallback
        }
    }

    static func blurb(_ id: String) -> String {
        switch id {
        case "default": return String(localized: "Use the model's own default.")
        case "low": return String(localized: "Fastest answers, light reasoning.")
        case "medium": return String(localized: "Balanced speed and depth.")
        case "high": return String(localized: "Thinks longer before acting. Good default for coding.")
        case "xhigh", "max": return String(localized: "Most thorough and slowest; uses more quota.")
        default: return ""
        }
    }
}

struct ChipLabel: View {
    let icon: String
    let text: String
    var body: some View {
        HStack(spacing: 5) {
            Image(systemName: icon).font(.caption.weight(.semibold))
            Text(text).font(.footnote.weight(.medium)).lineLimit(1)
            Image(systemName: "chevron.down").font(.system(size: 9, weight: .bold)).opacity(0.6)
        }
        .padding(.horizontal, 12).frame(height: 32)
        .contentShape(Capsule())
    }
}

/// A glass capsule that opens a picker for one server-driven config option.
struct OptionChip: View {
    let icon: String
    let label: String
    let option: ConfigOption
    var nameFor: (ConfigChoice) -> String = { $0.name }
    var onSelect: (String) -> Void
    @State private var tick = 0

    var body: some View {
        Menu {
            Picker(option.name, selection: Binding(get: { option.current.string ?? "" }, set: { onSelect($0); tick += 1 })) {
                ForEach(option.choices) { c in Text(nameFor(c)).tag(c.value) }
            }
        } label: {
            ChipLabel(icon: icon, text: label)
        }
        .customLabelMenu()
        .tint(Theme.textPrimary)
        .glassEffect(.regular.interactive(), in: .capsule)
        .haptic(.selection, trigger: tick)
    }
}

fileprivate extension View {
    /// One of the stacked primary-control layers: only the live one is visible, hit-testable and accessible.
    /// The switch itself never animates, so the two copies never cross-fade.
    func actionLayer(live: Bool) -> some View {
        self
            .animation(nil) { $0.opacity(live ? 1 : 0) }
            .allowsHitTesting(live)
            .accessibilityHidden(!live)
    }
}

struct IdentifiedPath: Identifiable { let path: String; var id: String { path } }

enum ImageTools {
    /// Downscale to max 1600px via streaming ImageIO and re-encode as JPEG so 48MP photos never expand full
    /// uncompressed bitmaps into RAM on iPhone or Mac.
    nonisolated static func jpeg(_ data: Data, maxSide: CGFloat = 1600) -> Data? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil) else { return nil }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: Int(maxSide),
        ]
        guard let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else { return nil }
        let out = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(out as CFMutableData, UTType.jpeg.identifier as CFString, 1, nil) else { return nil }
        CGImageDestinationAddImage(destination, image, [kCGImageDestinationLossyCompressionQuality: 0.8] as CFDictionary)
        return CGImageDestinationFinalize(destination) ? out as Data : nil
    }

    #if os(iOS)
    /// Decodes a compact pre-scaled UIImage thumbnail off the main thread for composer strips.
    nonisolated static func thumbnail(_ data: Data, maxSide: Int = 168) -> UIImage? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil) else { return nil }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceShouldCacheImmediately: true,
            kCGImageSourceThumbnailMaxPixelSize: maxSide,
        ]
        guard let cg = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else { return nil }
        return UIImage(cgImage: cg)
    }
    #endif
}

/// TEMP scroll diagnostics; prints only in Debug builds.
enum ScrollDebug {
    static let start = Date()
    static func log(_ message: @autoclosure () -> String) {
        #if DEBUG
        print(String(format: "[scrolldbg %.3f] ", Date().timeIntervalSince(start)) + message())
        #endif
    }
}

/// Coalesces programmatic scroll-to-bottom requests onto a post-layout main-actor tick so `onScrollGeometryChange`
/// and animated `LazyVStack` updates never re-enter each other.
@MainActor
fileprivate final class ScrollHelper {
    var proxy: ScrollViewProxy?
    private var task: Task<Void, Never>?
    private var pendingAnimated = false
    private var pendingForce = false
    private var pendingSettle = false
    private var pendingOnFirstPass: (@MainActor () -> Void)?
    private var animatingUntil: Date = .distantPast
    private var lastAutoScrollAt: Date = .distantPast

    var isAnimating: Bool { Date() < animatingUntil }

    func schedule(
        animated: Bool,
        force: Bool = false,
        settle: Bool = false,
        bypassAnimating: Bool = false,
        target: @escaping @MainActor () -> ChatView.TranscriptRow.ID?,
        canScroll: @escaping @MainActor () -> Bool,
        onFirstPass: (@MainActor () -> Void)? = nil
    ) {
        if animated { pendingAnimated = true }
        if force { pendingForce = true }
        if settle { pendingSettle = true }
        if let onFirstPass {
            let previous = pendingOnFirstPass
            pendingOnFirstPass = { previous?(); onFirstPass() }
        }
        if force, task != nil {
            // Upgrade an existing non-forced task so initial/load jumps are never dropped.
            task?.cancel()
            task = nil
        }
        guard task == nil else { return }
        let sinceLast = Date().timeIntervalSince(lastAutoScrollAt)
        let baseDelayMs = (force || pendingForce) ? 16 : max(16, Int((0.05 - min(0.05, sinceLast)) * 1000))
        // Never drop growth that arrives mid-animation (e.g. "Thinking…" appearing right after send): defer until the animation finishes.
        let animWaitMs = (!bypassAnimating && !force) ? max(0, Int((animatingUntil.timeIntervalSinceNow * 1000).rounded(.up))) : 0
        let delayMs = max(baseDelayMs, animWaitMs)
        task = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(delayMs))
            guard let self, !Task.isCancelled else { return }
            let useAnimation = self.pendingAnimated
            let doSettle = self.pendingSettle
            let onFirst = self.pendingOnFirstPass
            self.pendingAnimated = false
            self.pendingForce = false
            self.pendingSettle = false
            self.pendingOnFirstPass = nil
            self.task = nil
            guard let proxy = self.proxy, canScroll(), let id = target() else {
                ScrollDebug.log("helper skipped (canScroll or no target)")
                onFirst?()
                return
            }
            ScrollDebug.log("helper scrollTo \(id) animated=\(useAnimation) settle=\(doSettle)")
            self.lastAutoScrollAt = Date()
            if useAnimation {
                self.animatingUntil = Date().addingTimeInterval(0.38)
                withAnimation(Motion.layout) {
                    proxy.scrollTo(id, anchor: .bottom)
                }
                onFirst?()
            } else {
                var t = Transaction()
                t.disablesAnimations = true
                withTransaction(t) {
                    proxy.scrollTo(id, anchor: .bottom)
                    onFirst?()
                }
            }
            if doSettle {
                // Follow-up passes settle height estimates after LazyVStack realizes the jumped-to target and neighbors.
                let delays = useAnimation ? [400] : [40, 80]
                self.task = Task { @MainActor [weak self] in
                    for delay in delays {
                        try? await Task.sleep(for: .milliseconds(delay))
                        guard let self, !Task.isCancelled else { return }
                        guard let proxy = self.proxy, canScroll(), let id = target() else {
                            self.task = nil
                            return
                        }
                        self.lastAutoScrollAt = Date()
                        ScrollDebug.log("helper settle scrollTo \(id) after \(delay)ms")
                        var t = Transaction()
                        t.disablesAnimations = true
                        withTransaction(t) {
                            proxy.scrollTo(id, anchor: .bottom)
                        }
                    }
                    self?.task = nil
                }
            }
        }
    }

    func cancel() {
        task?.cancel()
        task = nil
        pendingAnimated = false
        pendingForce = false
        pendingSettle = false
        animatingUntil = .distantPast
        let onFirst = pendingOnFirstPass
        pendingOnFirstPass = nil
        onFirst?()
    }
}
