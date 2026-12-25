import SwiftUI
import PhotosUI
import Translation
import UniformTypeIdentifiers

extension ChatView {
    var subtitle: String {
        let path = store.cwd.map { model.shortPath($0, agent: store.agent) } ?? ""
        return model.agents.count > 1 ? model.agentLabel(store.agent) + " · " + path : path
    }
    var imageInput: Bool { model.agent(store.agent)?.imageInput ?? model.imageInput }

    var fileSheet: Binding<IdentifiedPath?> {
        Binding(get: { fileToOpen.map { IdentifiedPath(path: $0) } }, set: { fileToOpen = $0?.path })
    }

    /// The Mac's chat sits on a plain canvas (crisp text, no gradient or glow behind it); the iPhone's on space.
    @ViewBuilder var canvas: some View {
        #if os(macOS)
        Theme.macCanvas.ignoresSafeArea()
        #else
        SpaceBackground(stars: false)
        #endif
    }

    func chrome<V: View>(_ content: V) -> some View {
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

    @ViewBuilder func chromeTitle<V: View>(_ content: V) -> some View {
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
                .sheet(isPresented: $showSecondOpinion) {
                    IOSSecondOpinionSheet(store: store, onOpenSession: openSession)
                }
                #endif
                .navigationTitle(store.title ?? String(localized: "Conversation"))
                .navigationSubtitle(subtitle)
                .inlineNavigationTitle()
                .toolbar { ToolbarItem(placement: .trailingBar) { moreMenu } }
        }
    }

    /// The folder actions of the ⋯ menu (kept out of `chrome` so neither chain grows too long to type-check).
    func folderActions<V: View>(_ content: V) -> some View {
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
            .sheet(item: $undoTarget) { target in
                UndoSheet(store: store, target: target) { result in
                    handleUndoCompleted(result)
                }
            }
            .overlay { startingCapsule }
            .alert("Couldn't start a conversation", isPresented: showNewError, presenting: newError) { _ in
                Button("OK", role: .cancel) {}
            } message: { Text($0) }
    }

    @ViewBuilder var startingCapsule: some View {
        if startingNew {
            HStack(spacing: 10) { ActivitySpinner(size: 18); Text("Starting…") }
                .padding(.horizontal, 18).padding(.vertical, 12)
                .glassEffect(.regular, in: .capsule)
                .transition(.opacity.animation(Motion.quick))
        }
    }

    var showNewError: Binding<Bool> {
        Binding(get: { newError != nil }, set: { if !$0 { newError = nil } })
    }

    func enableApproveAll(_ mode: String) {
        if mode == "bypassPermissions" { bypassConfirmed = true } else { turboConfirmed = true }
        confirmMode = nil
        model.choose(mode: mode, for: store)
    }

    func pickMode(_ v: String) {
        let confirmed = v == "bypassPermissions" ? bypassConfirmed : turboConfirmed
        if ModeNames.approvesAll(v) && !confirmed { confirmMode = v } else { model.choose(mode: v, for: store) }
    }

    func canUndo(message m: MessageItem) -> Bool {
        guard !embedded,
              store.attached,
              !store.running,
              !store.shellRunning,
              store.lockedBy == nil,
              !store.outgoing.contains(where: { $0.item === m }),
              model.isReady(store.agent),
              model.agent(store.agent)?.canUndo == true else { return false }
        let trimmed = m.text.trimmingCharacters(in: .whitespacesAndNewlines)
        return !UserSegment.isContinuation(m.text) && !trimmed.hasPrefix("<bash-input>")
    }

    func handleUndoCompleted(_ result: UndoResult) {
        let toastText: String = {
            if result.filesReverted && result.revertedFileCount > 0 {
                return result.mode == .rewind
                    ? String(localized: "Rewound & reverted \(result.revertedFileCount) file(s)")
                    : String(localized: "Branched & reverted \(result.revertedFileCount) file(s)")
            }
            return result.mode == .rewind
                ? String(localized: "Rewound to this point")
                : String(localized: "Branched before message")
        }()
        #if os(macOS)
        MacToastCenter.shared.show(toastText, systemImage: "arrow.uturn.backward")
        #else
        IOSToastCenter.shared.show(toastText, systemImage: "arrow.uturn.backward")
        #endif
        if let newSid = result.newSessionId {
            openSession(newSid)
        } else {
            #if os(macOS)
            composerFocused = true
            #else
            iosComposer.focusTick += 1
            #endif
        }
    }

    func lifecycle<V: View>(_ content: V) -> some View {
        let base = content
            // keyed by the conversation: the Mac keeps this view while the sidebar selection moves (MacRootView)
            .task(id: store.sessionId) {
                await model.attach(store)
            }
            .task(id: store.sessionId) { await model.refreshQuotaIfStale() }
            .task(id: store.outgoing.first(where: { $0.note == .sending })?.id) { await watchSending() }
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
            .onChange(of: store.unsentFiles) { _, back in
                if let back, !back.isEmpty { files.insert(contentsOf: back, at: 0); store.unsentFiles = nil }
            }
            #endif
        return base
            .haptic(.impact(weight: .light), trigger: sendTick)                                   // message leaves
            .haptic(.impact(flexibility: .rigid, intensity: 0.9), trigger: stopTick)              // hard stop
            .haptic(.warning, trigger: pendingHere.count) { old, new in new > old && scenePhase == .active && model.isOnScreen(store.sessionId) }
            .haptic(.success, trigger: store.running) { was, now in was && !now && turnWasLong && scenePhase == .active && model.isOnScreen(store.sessionId) }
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
                keepDraft(for: store.sessionId)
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
                    keepDraft(for: store.sessionId)
                    #endif
                }
            }
            #if os(macOS)
            // sent (or cleared): a crash after that mustn't bring it back
            .onChange(of: draft.isEmpty) { _, empty in if empty { model.setDraft("", for: store.sessionId) } }
            #endif
    }

    #if os(macOS)
    /// An empty composer has nothing to keep (emptying it already cleared the draft), and the same conversation in the
    /// other window may have left its draft there.
    private func keepDraft(for sessionId: String) {
        if !draft.isEmpty { model.setDraft(draft, for: sessionId) }
    }
    #endif

    /// Another conversation in this same view (the Mac keeps one chat view as the sidebar selection moves, so a switch
    /// doesn't rebuild the toolbar, the composer and the window's layout): what belonged to the one it showed goes
    /// with it, as leaving it would (onDisappear), and the next one starts as a newly opened view would.
    func switchConversation(from old: String) {
        #if os(macOS)
        if MacVoiceInput.shared.isRecording(for: "chat.\(old)") { MacVoiceInput.shared.stop() }
        #else
        if IOSVoiceInput.shared.isRecording(for: "chat.\(old)") { IOSVoiceInput.shared.stop() }
        #endif
        if let prev = model.existingStore(old) {
            #if os(macOS)
            keepDraft(for: old)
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
        showSecondOpinion = false
        observedSessionId = store.sessionId
        chipOverflow = ChipOverflow()
        startingNew = false
        newError = nil
        sendingSlow = false
        model.watch(store)
    }

    /// Only celebrate turns that took a while (≥ 8 s) and ended normally.
    var turnWasLong: Bool {
        guard store.lastStopReason == nil || store.lastStopReason == "end_turn" else { return false }
        guard let start = store.turnStartedAt else { return false }
        return Date().timeIntervalSince(start) >= 8
    }

    /// ⌘V on the Mac with files or a picture on the clipboard: a picture goes in as a photo when the agent takes
    /// images, otherwise as a PNG file.
    func takePasted(_ p: PastedAttachment) {
        switch p {
        case .files(let urls):
            #if os(macOS)
            addFiles(PendingFile.load(.success(urls), agent: store.agent, model: model))
            #else
            addFiles(PendingFile.load(.success(urls)))
            #endif
        case .image(let data):
            if imageInput, let jpeg = ImageTools.jpeg(data) { images.append(jpeg) }
            else if let png = ImageTools.png(data) { files.append(PendingFile(name: "pasted-image.png", data: png)) }
        }
    }

    func loadPicked(_ items: [PhotosPickerItem]) {
        guard !items.isEmpty else { return }
        Task {
            for item in items {
                if let data = try? await item.loadTransferable(type: Data.self), let jpeg = ImageTools.jpeg(data) { images.append(jpeg) }
            }
            pickerItems = []
        }
    }

    // MARK: top banner for other sessions waiting on you
    @ViewBuilder var otherSessionsBanner: some View {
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

    var canForkConversation: Bool {
        !embedded
            && store.attached
            && !store.running
            && !store.shellRunning
            && store.lockedBy == nil
            && !store.entries.isEmpty
            && !startingNew
            && model.isReady(store.agent)
            && model.agent(store.agent)?.fork == true
    }

    func forkConversation(seq: Int? = nil, messageId: String? = nil) {
        guard canForkConversation else { return }
        startingNew = true
        let here = store.sessionId
        Task {
            do {
                let id = try await model.forkSession(store, seq: seq, messageId: messageId)
                startingNew = false
                Haptics.success()
                #if os(macOS)
                MacToastCenter.shared.show(String(localized: "Forked conversation"), systemImage: "arrow.triangle.branch")
                #else
                IOSToastCenter.shared.show(String(localized: "Forked conversation"), systemImage: "arrow.triangle.branch")
                #endif
                if model.isOnScreen(here) { openSession(id) }
            } catch {
                startingNew = false
                newError = error.localizedDescription
                Haptics.error()
            }
        }
    }

    /// What acts on this conversation's folder; the context and quota live in the chips below.
    var moreMenu: some View {
        Menu {
            Button(action: startNewHere) { Label("New Conversation Here", systemImage: "square.and.pencil") }
                .disabled(store.cwd == nil || startingNew || !model.isReady(store.agent))
            if model.agent(store.agent)?.fork == true {
                Button { forkConversation() } label: { Label("Fork Conversation", systemImage: "arrow.triangle.branch") }
                    .disabled(!canForkConversation)
            }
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

    /// A fresh conversation in this folder, replacing this one on the stack (Back goes to the list).
    func startNewHere() {
        guard let cwd = store.cwd, !startingNew else { return }
        startingNew = true
        let agent = store.agent, here = store.sessionId
        Task {
            do {
                let id = try await model.newSession(cwd: cwd, agent: agent)
                startingNew = false
                Haptics.impact(.medium)
                // only if the user is still here; a late answer must not pull them out of wherever they went
                if model.isOnScreen(here) { openSession(id) }
            } catch {
                startingNew = false
                newError = error.localizedDescription
                Haptics.error()
            }
        }
    }
}
