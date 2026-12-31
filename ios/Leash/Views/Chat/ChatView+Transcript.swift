import SwiftUI

extension ChatView {
    // MARK: transcript
    func transcriptRows() -> [TranscriptRow] {
        var rows: [TranscriptRow] = []
        if store.hasMoreHistory || store.loadingMoreHistory {
            rows.append(.historyLoader)
        }
        var firstVisible = true
        for item in store.displayItems() {
            // tag-only messages (a slash-command caveat, …) render nothing; skip them so the last row is always visible
            if case .user(let m) = item, !UserBubble.hasContent(m) { continue }
            // Turn telemetry (tok/s, cache hit, tokens, cost) lives in the composer telemetry rail instead of inline prose.
            if case .stats = item { continue }
            rows.append(.item(item, isFirst: firstVisible))
            firstVisible = false
        }
        if let stop = store.lastStopReason, stop != "end_turn", !store.running {
            rows.append(.stop(stop))
        }
        if let e = store.loadError, !store.entries.isEmpty || !store.outgoing.isEmpty {
            rows.append(.reloadError(e))
        }
        if let by = store.lockedBy {
            rows.append(.locked(by))
        }
        return rows
    }

    @ViewBuilder var transcript: some View {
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
    @ViewBuilder var transcriptPlaceholder: some View {
        if store.loading {
            HStack(spacing: 10) { Spacer(); ActivitySpinner(size: 18); Text("Loading conversation…").foregroundStyle(Theme.textSecondary); Spacer() }
                .padding(.top, 60)
        } else if let e = store.loadError, store.entries.isEmpty, store.outgoing.isEmpty {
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
        } else if store.attached && store.entries.isEmpty && store.outgoing.isEmpty && !store.running {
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

    @ViewBuilder func transcriptRow(_ row: TranscriptRow) -> some View {
        switch row {
        case .historyLoader:
            HStack(spacing: 8) {
                Spacer()
                if store.loadingMoreHistory {
                    ActivitySpinner(size: 14)
                    Text("Loading earlier messages…")
                        .font(.caption)
                        .foregroundStyle(Theme.textSecondary)
                } else {
                    Button {
                        Task { await model.loadMoreHistory(store) }
                    } label: {
                        Label("Load earlier messages", systemImage: "arrow.up.circle")
                            .font(.caption.weight(.medium))
                            .foregroundStyle(Theme.textSecondary)
                    }
                    .buttonStyle(.plain)
                }
                Spacer()
            }
            .padding(.vertical, 8)
            .onAppear {
                if !pinned && store.hasMoreHistory && !store.loadingMoreHistory {
                    Task { await model.loadMoreHistory(store) }
                }
            }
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

    /// Under a message the bridge has not confirmed (ChatStore.outgoing): nothing for the first moment, then where it
    /// stands, and what can be done about it.
    @ViewBuilder func outgoingCaption(_ m: MessageItem) -> some View {
        if let o = store.outgoing.first(where: { $0.item === m }), o.note != .sending || sendingSlow {
            OutgoingCaption(note: o.note, canSend: model.canSendUnsent(store, o.id),
                            send: { model.sendUnsent(store, o.id) }, discard: { model.discardUnsent(store, o.id) })
                .transition(.opacity.animation(Motion.quick))
        }
    }

    func watchSending() async {
        sendingSlow = false
        guard let p = store.outgoing.first(where: { $0.note == .sending }) else { return }
        let wait = 2 - Date().timeIntervalSince(p.writtenAt)
        if wait > 0 { try? await Task.sleep(for: .seconds(wait)) }
        if !Task.isCancelled { withAnimation(Motion.quick) { sendingSlow = true } }
    }

    @ViewBuilder func displayRow(_ item: DisplayItem, isFirst: Bool) -> some View {
        switch item {
        case .user(let m) where m.project != nil && m.project?.kind != .reply:
            // a project's words, not the user's (ProjectNoteKind.reply is the user's own, sent from the task's page)
            #if os(macOS)
            if let note = m.project {
                ProjectNoteRow(item: m, note: note)
                    .macThreadCardEntrance(m.id)
                    .padding(.top, isFirst ? 0 : 12)
            }
            #else
            if let note = m.project { ProjectNoteRow(item: m, note: note).padding(.top, isFirst ? 0 : 12) }
            #endif
        case .user(let m):
            // tag-only messages (a slash-command caveat, …) render nothing; "!" output stays next to its command
            if UserBubble.hasContent(m) {
                let undoAction: (() -> Void)? = canUndo(message: m) ? {
                    undoTarget = UndoTarget(item: m, userIndex: store.userTurnIndex(for: m))
                } : nil
                #if os(macOS)
                // a prompt opens a turn: 20 pt above it (30 with the stack's spacing) sets turns apart
                VStack(alignment: .leading, spacing: 4) {
                    UserBubble(item: m, onUndo: undoAction)
                    outgoingCaption(m)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.top, isFirst || UserSegment.isContinuation(m.text) ? 0 : 20)
                #else
                VStack(alignment: .trailing, spacing: 4) {
                    UserBubble(item: m, onUndo: undoAction)
                    outgoingCaption(m)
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
        case .checklist(let c):
            LiveChecklistRow(item: c, store: store)
        case .thought(let m):
            let streaming: Bool = {
                guard store.running, !store.loading, !store.awaitsEcho, case .message(let last)? = store.entries.last else { return false }
                return last === m
            }()
            ThoughtRow(item: m, live: streaming, translateToChinese: store.isGemini, openFile: { openMacOrSheetFile($0) })
        case .answer(let m):
            // the answer streaming at the end of a running turn reveals its new text as it arrives
            let streaming: Bool = {
                guard store.running, !store.loading, !store.awaitsEcho, case .message(let last)? = store.entries.last else { return false }
                return last === m
            }()
            let forkAction: (() -> Void)? = (!streaming && canForkConversation) ? {
                forkConversation(seq: m.firstSeq, messageId: m.messageId)
            } : nil
            AnswerView(item: m, live: streaming, onFork: forkAction)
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

    func openMacOrSheetFile(_ path: String) {
        #if os(macOS)
        if let onInspectFile { onInspectFile(path); return }
        #endif
        fileToOpen = path
    }

    func openMacOrSheetChanges(_ changes: TurnChanges) {
        #if os(macOS)
        if let onInspectChanges { onInspectChanges(changes); return }
        #endif
        changesShown = changes
    }

    /// Asks the agent, as a message in the conversation, to commit what its last turn changed.
    func commitChanges(_ c: TurnChanges) {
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
    var trayVisible: Bool { !permissionRequests.isEmpty || !questionRequests.isEmpty }

    @ViewBuilder var bottomControls: some View {
        #if os(macOS)
        MacChatDock(
            store: store,
            composer: macComposer,
            detailWidth: detailWidth,
            sideMargin: sideMargin,
            isDropTargeted: isDropTargeted,
            embedded: embedded,
            openFile: { fileToOpen = $0 },
            onShowQuota: { showQuota = true },
            onOpenUsage: onOpenUsage,
            onPickMode: pickMode,
            onSent: {
                pinned = true
                scrollToBottom(animated: true)
            },
            onStopped: { stopTick += 1 }
        )
        #else
        IOSChatDock(
            store: store,
            composer: iosComposer,
            quotaNS: quotaNS,
            openFile: { fileToOpen = $0 },
            onShowQuota: { showQuota = true },
            onPickMode: pickMode,
            onSecondOpinion: { showSecondOpinion = true },
            onSent: {
                pinned = true
                scrollToBottom(animated: true)
            },
            onStopped: {}
        )
        #endif
    }
}
