#if os(iOS)
import SwiftUI

extension IOSTeamHomeView {
    // MARK: Agent pulse strip

    func pulseStrip(_ b: TeamBoard) -> some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                ForEach(b.members) { m in pulseChip(m, b) }
            }
            .padding(.horizontal, 16)
        }
        .scrollClipDisabled()
    }

    func pulseChip(_ m: TeamMember, _ b: TeamBoard) -> some View {
        let presence = b.presence(of: m.id)
        let selected = filterAgent == m.id
        let lane = b.lane(m.id).count
        return Button {
            Haptics.selection()
            withAnimation(Motion.layout) { filterAgent = selected ? nil : m.id }
        } label: {
            HStack(spacing: 10) {
                AgentIcon(agent: m.id, size: 18)
                    .frame(width: 32, height: 32)
                    .background(Theme.bgSunken, in: .circle)
                    .overlay { Circle().strokeBorder(IOSTeamPresence.ring(presence), lineWidth: 1.5) }
                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 4) {
                        Text(verbatim: m.name).font(.subheadline.weight(.semibold)).foregroundStyle(Theme.textPrimary).lineLimit(1)
                        if m.isRemote {
                            Image(systemName: "server.rack").font(.caption2).foregroundStyle(Theme.textTertiary)
                        }
                    }
                    HStack(spacing: 4) {
                        Circle().fill(IOSTeamPresence.tint(presence)).frame(width: 5.5, height: 5.5)
                        IOSTeamPresence.text(presence)
                        if lane > 0 { Text(verbatim: "· \(lane)") }
                    }
                    .font(.caption)
                    .foregroundStyle(Theme.textSecondary)
                    .lineLimit(1)
                }
            }
            .padding(.leading, 10).padding(.trailing, 14)
            .frame(minWidth: 112, minHeight: 54, alignment: .leading)
            .background(Theme.bgRaised, in: RoundedRectangle(cornerRadius: Theme.Radius.row, style: .continuous))
            .overlay {
                RoundedRectangle(cornerRadius: Theme.Radius.row, style: .continuous)
                    .fill(selected ? Theme.accent.opacity(0.10) : .clear)
                    .allowsHitTesting(false)
            }
            .overlay {
                RoundedRectangle(cornerRadius: Theme.Radius.row, style: .continuous)
                    .strokeBorder(selected ? Theme.accent.opacity(0.75) : Theme.hairline, lineWidth: selected ? 1.5 : 1)
                    .allowsHitTesting(false)
            }
            .contentShape(RoundedRectangle(cornerRadius: Theme.Radius.row, style: .continuous))
        }
        .buttonStyle(.pressable)
        .accessibilityAddTraits(selected ? .isSelected : [])
        .accessibilityHint(Text("Shows only threads with \(m.name)"))
        .contextMenu {
            Button { newThread = IOSTeamNewThreadRequest(agent: m.id) } label: { Label("New Thread with \(m.name)…", systemImage: "plus.bubble") }
            Button { scheduleEditor = .new(agent: m.id) } label: { Label("New Schedule for \(m.name)…", systemImage: "clock") }
            Button { roleFor = m } label: { Label("Edit Role…", systemImage: "person.text.rectangle") }
            if !team.isSample {
                Button { showStanding = true } label: { Label("Standing Instructions…", systemImage: "text.badge.checkmark") }
            }
        }
    }

    // MARK: Needs you

    func needsYouHeader(_ b: TeamBoard) -> some View {
        Button {
            Haptics.selection()
            withAnimation(Motion.disclose) { needsYouCollapsed.toggle() }
        } label: {
            HStack(spacing: 8) {
                Image(systemName: "hand.raised.fill").foregroundStyle(Theme.attention)
                Text("Needs You").font(.subheadline.weight(.semibold)).foregroundStyle(Theme.textPrimary)
                Text("\(b.needsYouCount)")
                    .font(.caption.weight(.bold))
                    .monospacedDigit()
                    .foregroundStyle(.white)
                    .padding(.horizontal, 7).padding(.vertical, 1)
                    .background(Theme.attention, in: .capsule)
                Spacer()
                Image(systemName: "chevron.down")
                    .font(.footnote.weight(.semibold))
                    .foregroundStyle(Theme.textSecondary)
                    .rotationEffect(.degrees(needsYouCollapsed ? -90 : 0))
            }
            .frame(minHeight: 44)
            .contentShape(Rectangle())
        }
        .buttonStyle(.pressable(scale: 1))
        .accessibilityValue(needsYouCollapsed ? Text("Collapsed") : Text("Expanded"))
    }

    func openPrompt(_ p: TeamPrompt) {
        if let tid = p.thread { openThread(tid) } else if let sid = p.sessionId { openSession(sid) }
    }

    // MARK: Threads

    func threadsHeader(_ b: TeamBoard, count: Int) -> some View {
        HStack(spacing: 8) {
            Text(filterAgent.map { String(localized: "Threads with \(b.name($0))") } ?? String(localized: "Active Threads"))
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(Theme.textSecondary)
            Text("\(count)")
                .font(.caption.weight(.semibold))
                .monospacedDigit()
                .foregroundStyle(Theme.textTertiary)
                .padding(.horizontal, 7).padding(.vertical, 1)
                .background(Theme.bgSunken, in: .capsule)
            Spacer()
            if filterAgent != nil {
                Button("Show All") { withAnimation(Motion.layout) { filterAgent = nil } }
                    .font(.subheadline.weight(.medium))
                    .foregroundStyle(Theme.accent)
                    .frame(minHeight: 44)
                    .buttonStyle(.pressable)
            }
        }
        .padding(.top, 6)
    }

    func threadRow(_ t: TeamThread, _ b: TeamBoard) -> some View {
        IOSTeamThreadCard(thread: t, board: b, actionError: cardErrors[t.id],
                          handOver: { to in handOver = .handOver(thread: t.id, to: to) },
                          stopHandOver: { act(t.id) { try await team.cancelHandOver(t.id) } },
                          dismissError: { cardErrors[t.id] = nil })
            .onTapGesture { openThread(t.id) }
            .accessibilityAddTraits(.isButton)
            .accessibilityAction(named: Text("Hand Over")) { handOver = .handOver(thread: t.id, to: nil) }
            .accessibilityAction(named: Text("Mark as Done")) { markDone(t) }
            .swipeActions(edge: .trailing, allowsFullSwipe: !t.running && t.handoff == nil) {
                Button { markDone(t) } label: { Label("Mark as Done", systemImage: "checkmark.circle.fill") }
                    .tint(Theme.success)
            }
            .swipeActions(edge: .leading, allowsFullSwipe: true) {
                if t.handoff == nil && b.members.contains(where: { $0.id != t.holder }) {
                    Button { handOver = .handOver(thread: t.id, to: nil) } label: { Label("Hand Over", systemImage: "arrow.triangle.swap") }
                        .tint(Theme.accent)
                }
            }
            .contextMenu { threadMenu(t, b) }
    }

    @ViewBuilder func threadMenu(_ t: TeamThread, _ b: TeamBoard) -> some View {
        if t.handoff != nil {
            Button(role: .destructive) { act(t.id) { try await team.cancelHandOver(t.id) } } label: { Label("Stop Hand-Over", systemImage: "stop.circle") }
        }
        if let home = t.borrowedFrom, t.handoff == nil {
            Button { handOver = .handOver(thread: t.id, to: home) } label: { Label("Hand Back to \(b.name(home))", systemImage: "arrow.uturn.backward") }
        }
        if t.handoff == nil && b.members.contains(where: { $0.id != t.holder }) {
            Button { handOver = .handOver(thread: t.id, to: nil) } label: { Label("Hand Over…", systemImage: "arrow.triangle.swap") }
        }
        if let holder = t.holder, t.handoff == nil, t.sessions[holder] != nil || team.isSample {
            Button { handOver = .restart(thread: t.id, agent: holder) } label: { Label("Continue in New Conversation", systemImage: "plus.bubble") }
        }
        Divider()
        Button { openThread(t.id) } label: { Label("Open Thread", systemImage: "text.bubble") }
        if let holder = t.holder, let sid = t.sessions[holder] {
            Button { openSession(sid) } label: { Label("Open \(b.name(holder))’s Live Chat", systemImage: "bubble.left") }
        }
        Button { markDone(t) } label: { Label("Mark as Done", systemImage: "checkmark.circle") }
    }

    // MARK: Done

    func doneList(_ b: TeamBoard) -> some View {
        let done = b.done.filter { matches($0, b) }
        return List {
            IOSTeamSegmentPicker(segment: $segment)
                .iosTeamSegmentRow()
            ForEach(done) { t in
                doneRow(t, b)
                    .cardRow()
            }
            if done.isEmpty && search.isEmpty {
                ContentUnavailableView {
                    Label {
                        if b.doneToday > 0 { Text("Done Today: \(b.doneToday)") } else { Text("Nothing Done Yet Today") }
                    } icon: {
                        Image(systemName: "checkmark.circle")
                    }
                } description: {
                    Text("Threads marked done today show here, so one marked by mistake can be reopened.")
                }
                .listRowBackground(Color.clear)
                .listRowSeparator(.hidden)
            }
        }
        .listStyle(.plain)
        .scrollContentBackground(.hidden)
        .background { SpaceBackground() }
        .scrollEdgeEffectStyle(.soft, for: [.top, .bottom])
        .iosTeamListChrome(search: $search)
        .overlay {
            if !search.isEmpty && done.isEmpty { ContentUnavailableView.search(text: search) }
        }
    }

    func doneRow(_ t: TeamThread, _ b: TeamBoard) -> some View {
        HStack(spacing: 10) {
            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 6) {
                    if let ref = t.ref {
                        Text(verbatim: ref).font(.caption.weight(.semibold)).monospacedDigit().foregroundStyle(Theme.textSecondary)
                    }
                    Text(verbatim: t.title).font(.body.weight(.semibold)).foregroundStyle(Theme.textPrimary).lineLimit(2)
                }
                IOSTeamRelayChain(thread: t, board: b, compact: true)
                if let e = cardErrors[t.id] {
                    Label(e, systemImage: "exclamationmark.triangle.fill").font(.footnote).foregroundStyle(Theme.danger).lineLimit(2)
                }
            }
            Spacer(minLength: 8)
            Button("Reopen") { reopen(t) }
                .buttonStyle(.glass)
                .controlSize(.small)
                .frame(minHeight: 44)
        }
        .padding(14)
        .iosTeamCard()
        .onTapGesture { openThread(t.id) }
        .accessibilityAddTraits(.isButton)
        .swipeActions(edge: .trailing, allowsFullSwipe: true) {
            Button { reopen(t) } label: { Label("Reopen", systemImage: "arrow.uturn.backward.circle.fill") }
                .tint(Theme.accent)
        }
    }

    // MARK: Undo pill (kubai 016: do it at once, offer Undo)

    @ViewBuilder var undoPill: some View {
        if let u = undo {
            HStack(spacing: 12) {
                Image(systemName: "checkmark.circle.fill").foregroundStyle(Theme.success)
                Text("Marked “\(u.title)” as done")
                    .font(.subheadline)
                    .foregroundStyle(Theme.textPrimary)
                    .lineLimit(1)
                Spacer(minLength: 4)
                Button { undoDone(u) } label: {
                    Text("Undo").font(.subheadline.weight(.semibold)).foregroundStyle(Theme.accent)
                        .frame(minWidth: 44, minHeight: 44)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.pressable)
            }
            .padding(.leading, 16).padding(.trailing, 8)
            .frame(minHeight: 50)
            .glassEffect(.regular, in: .capsule)
            .padding(.horizontal, 16)
            .padding(.bottom, 8)
            .transition(Motion.pop)
            .accessibilityElement(children: .combine)
            .accessibilityAction(named: Text("Undo")) { undoDone(u) }
        }
    }

    // MARK: Actions

    /// Mark as done: an idle thread at once with Undo; one whose holder is still at work asks first.
    func markDone(_ t: TeamThread) {
        if t.running || t.handoff != nil { confirmDone = t } else { finish(t, undoable: true) }
    }

    func finish(_ t: TeamThread, undoable: Bool) {
        cardErrors[t.id] = nil
        let id = t.id, title = t.label
        Task {
            do {
                try await team.markDone(id)
            } catch {
                cardErrors[id] = error.localizedDescription
                Haptics.error()
                return
            }
            Haptics.success()
            guard undoable else { return }
            let u = IOSTeamUndo(id: id, title: title)
            withAnimation(Motion.layout) { undo = u }
            AccessibilityNotification.Announcement(String(localized: "Marked as done")).post()
            undoManager?.registerUndo(withTarget: TeamModel.shared) { model in
                Task { @MainActor in try? await model.reopen(id) }
            }
            undoManager?.setActionName(String(localized: "Mark as Done"))
            try? await Task.sleep(for: AppModel.queueUndoWindow)
            if undo == u { withAnimation(Motion.layout) { undo = nil } }
        }
    }

    func undoDone(_ u: IOSTeamUndo) {
        Haptics.selection()
        withAnimation(Motion.layout) { undo = nil }
        undoManager?.removeAllActions(withTarget: TeamModel.shared)
        act(u.id) { try await team.reopen(u.id) }
    }

    func reopen(_ t: TeamThread) {
        Haptics.selection()
        act(t.id) { try await team.reopen(t.id) }
    }

    func setAutoLimit(_ n: Int) {
        menuError = nil
        Task {
            do { try await team.setAutoLimit(n) } catch { menuError = error.localizedDescription; Haptics.error() }
        }
    }

    /// Runs an action on the bridge; a refusal shows on the thread's card.
    func act(_ id: String, _ work: @escaping () async throws -> Void) {
        cardErrors[id] = nil
        Task {
            do { try await work() } catch { cardErrors[id] = error.localizedDescription; Haptics.error() }
        }
    }
}

private extension View {
    /// A full-width card row in the board's plain list: no separator, the space background through it, and borderless
    /// button style so List never hoists inner buttons or DisclosureGroups to a cell-wide tap action.
    func cardRow() -> some View {
        listRowInsets(EdgeInsets(top: 5, leading: 16, bottom: 5, trailing: 16))
            .listRowSeparator(.hidden)
            .listRowBackground(Color.clear)
            .buttonStyle(.borderless)
    }
}
#endif
