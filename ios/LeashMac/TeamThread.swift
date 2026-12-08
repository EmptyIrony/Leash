import SwiftUI

// A thread: one piece of work as a small team's chat. Everyone who worked on it is at the top (whoever holds it now
// at full strength, the others paused); the timeline merges what each of them wrote, with your messages as the only
// bubbles and hand-overs and review rounds as dividers. A prompt the holder is stopped on docks above the composer.
// The composer talks to the holder; picking someone else in it hands the thread over, your message being the
// question. A participant's name opens that agent's own conversation in the thread.

struct TeamThreadView: View {
    let threadID: String

    @State private var draft = ""
    @State private var recipient: String?
    @State private var handingBack = false
    /// A hand-over the composer asked for (to someone other than the holder), waiting for its confirmation.
    @State private var handingTo: String?
    @State private var problem: String?
    @State private var restarting = false
    @State private var confirmDone = false
    @Environment(MacNavigation.self) private var navigation
    @State private var position = ScrollPosition(edge: .bottom)
    private var team: TeamModel { .shared }

    var body: some View {
        let board = team.board
        Group {
            if let t = board.thread(threadID) {
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 16) {
                        ForEach(t.entries) { e in
                            entry(e, board)
                                .transition(Motion.sent)
                        }
                        if case .writing(let from, _)? = t.handoff {
                            HStack(spacing: 8) {
                                AgentIcon(agent: from, size: 16)
                                Text("\(board.name(from)) is writing the handoff note…")
                                    .font(.callout)
                                    .foregroundStyle(Theme.textSecondary)
                                    .shimmer()
                            }
                            .transition(Motion.reveal)
                        } else if t.running, let holder = t.holder {
                            TeamWorkingRow(agent: holder, name: board.name(holder), sessionID: t.sessions[holder])
                                .transition(Motion.reveal)
                        }
                    }
                    .frame(maxWidth: Theme.readingWidth, alignment: .leading)
                    .padding(.horizontal, 24)
                    .padding(.vertical, 16)
                    .frame(maxWidth: .infinity)
                }
                .scrollPosition($position)
                .defaultScrollAnchor(.bottom)
                .scrollEdgeEffectStyle(.soft, for: [.top, .bottom])
                .safeAreaBar(edge: .top, spacing: 0) { holders(t, board) }
                .safeAreaBar(edge: .bottom, spacing: 0) {
                    VStack(spacing: 8) {
                        if t.approval != nil {
                            TeamApprovalCard(thread: t, board: board)
                                .transition(Motion.tray)
                        }
                        ForEach(board.prompts.filter { $0.thread == t.id }) { p in
                            TeamPromptCard(prompt: p, board: board)
                                .transition(Motion.tray)
                        }
                        composer(t, board)
                    }
                    .frame(maxWidth: Theme.readingWidth)
                    .padding(.horizontal, 16).padding(.bottom, 12).padding(.top, 4)
                    .animation(Motion.layout, value: board.prompts.count)
                    .animation(Motion.layout, value: t.approval)
                }
                .onChange(of: t.entries.count) { _, _ in withAnimation(Motion.layout) { position.scrollTo(edge: .bottom) } }
                .onChange(of: t.running) { _, _ in withAnimation(Motion.layout) { position.scrollTo(edge: .bottom) } }
                .navigationTitle(t.label)
                .navigationSubtitle(subtitle(t, board))
                .toolbar {
                    if t.handoff != nil {
                        ToolbarItem(placement: .primaryAction) {
                            Button { act { try await team.cancelHandOver(t.id) } } label: { Label("Stop Hand-Over", systemImage: "stop.circle") }
                        }
                    }
                    if let holder = t.holder, !t.merged, let m = board.member(holder) {
                        ToolbarItem(placement: .primaryAction) {
                            Button { restarting = true } label: { Label("Continue in New Conversation", systemImage: "plus.bubble") }
                                .disabled(t.handoff != nil || (t.sessions[holder] == nil && !team.isSample))
                                .help(Text("\(m.name) writes a handoff note, and a new conversation of it carries on with a clean context"))
                                .popover(isPresented: $restarting, arrowEdge: .bottom) {
                                    TeamHandoverPopover(thread: t, to: m, fromName: m.name, fresh: true) { q, _ in
                                        try await team.handOver(t.id, to: holder, question: q, fresh: true)
                                        restarting = false
                                    } cancel: { restarting = false }
                                }
                        }
                    }
                    ToolbarItem(placement: .primaryAction) {
                        if t.merged {
                            Button { act { try await team.reopen(t.id) } } label: { Label("Reopen", systemImage: "arrow.uturn.backward.circle") }
                                .help(Text("Puts the thread back on the board"))
                        } else {
                            Button {
                                if t.running || t.handoff != nil { confirmDone = true } else { act { try await team.markDone(t.id) } }
                            } label: { Label("Mark as Done", systemImage: "checkmark.circle") }
                                .help(Text("Takes the thread off the board"))
                        }
                    }
                }
                .confirmationDialog(Text("\(board.name(t.holder)) is still working on it"), isPresented: $confirmDone) {
                    Button("Mark as Done Anyway") { act { try await team.markDone(t.id) } }
                    Button("Cancel", role: .cancel) {}
                } message: {
                    Text("Its conversation keeps going; the thread only leaves the board. You can reopen it from Done Today.")
                }
                .alert("Couldn’t Do That", isPresented: Binding(get: { problem != nil }, set: { if !$0 { problem = nil } })) {
                    Button("OK", role: .cancel) {}
                } message: {
                    Text(verbatim: problem ?? "")
                }
            } else {
                ContentUnavailableView("Thread Not Found", systemImage: "questionmark.bubble")
            }
        }
        .background { SpaceBackground() }
        .onAppear { team.appeared() }
        .onDisappear { team.disappeared() }
    }

    private func subtitle(_ t: TeamThread, _ b: TeamBoard) -> String {
        guard let h = t.holder else { return String(localized: "Unassigned") }
        if t.borrowedFrom != nil { return String(localized: "\(b.name(h)) has it · handed over by you") }
        return String(localized: "\(b.name(h)) has it")
    }

    // MARK: Who is on it

    private func holders(_ t: TeamThread, _ b: TeamBoard) -> some View {
        HStack(spacing: 14) {
            ForEach(t.participants, id: \.self) { p in
                let holding = p == t.holder
                HStack(spacing: 6) {
                    AgentIcon(agent: p, size: 18)
                    if let sid = t.sessions[p] {
                        Button { navigation.selection = sid } label: {
                            Text(verbatim: b.name(p)).font(.callout.weight(holding ? .semibold : .regular))
                        }
                        .buttonStyle(.plain)
                        .help(Text("Open \(b.name(p))’s conversation"))
                        .contextMenu {
                            // the conversations it started over from
                            ForEach(Array((t.earlier[p] ?? []).enumerated().reversed()), id: \.offset) { i, old in
                                Button("Open Earlier Conversation \(i + 1)") { navigation.selection = old }
                            }
                        }
                    } else {
                        Text(verbatim: b.name(p)).font(.callout.weight(holding ? .semibold : .regular))
                    }
                    Group {
                        if case .writing(let from, _)? = t.handoff, from == p { Text("Writing handoff note…") }
                        else if holding { Text("Has it") }
                        else { Text("Paused") }
                    }
                    .font(.caption)
                    .foregroundStyle(holding ? Theme.running : Theme.textTertiary)
                }
                .opacity(holding || isWriting(t, p) ? 1 : 0.5)
                .animation(Motion.quick, value: holding)
            }
            Spacer(minLength: 8)
            if let home = t.borrowedFrom, t.handoff == nil, let m = b.member(home) {
                Button("Hand Back to \(m.name)", systemImage: "arrow.uturn.backward") { handingBack = true }
                    .buttonStyle(.glass)
                    .popover(isPresented: $handingBack, arrowEdge: .bottom) {
                        TeamHandoverPopover(thread: t, to: m, fromName: t.holder.map { b.name($0) }) { q, folder in
                            try await team.handOver(t.id, to: home, question: q, folder: folder)
                            handingBack = false
                        } cancel: { handingBack = false }
                    }
                    .transition(Motion.pop)
            }
        }
        .padding(.horizontal, 20).padding(.vertical, 10)
        .animation(Motion.layout, value: t.borrowedFrom)
    }

    private func isWriting(_ t: TeamThread, _ p: String) -> Bool {
        if case .writing(let from, _)? = t.handoff { return from == p }
        return false
    }

    // MARK: Timeline

    @ViewBuilder private func entry(_ e: TeamEntry, _ b: TeamBoard) -> some View {
        switch e.kind {
        case .you(let text):
            HStack {
                Spacer(minLength: 80)
                Text(verbatim: text)
                    .font(.system(size: Theme.readingSize))
                    .textSelection(.enabled)
                    .padding(.horizontal, 12).padding(.vertical, 8)
                    .background(Theme.bgSunken, in: RoundedRectangle(cornerRadius: Theme.Radius.bubble, style: .continuous))
            }
        case .agent(let who, let text, let work, let note):
            VStack(alignment: .leading, spacing: 5) {
                HStack(spacing: 6) {
                    AgentIcon(agent: who, size: 16)
                    Text(verbatim: b.name(who)).font(.callout.weight(.semibold))
                    if note {
                        Label("Handoff note", systemImage: "doc.text")
                            .font(.caption.weight(.medium))
                            .foregroundStyle(Theme.textSecondary)
                    }
                    Text(e.at, format: .dateTime.hour().minute()).font(.caption).foregroundStyle(Theme.textTertiary)
                }
                MarkdownView(text: text)
                    .textSelection(.enabled)
                    .padding(note ? 10 : 0)
                    .background {
                        if note { RoundedRectangle(cornerRadius: Theme.Radius.inset, style: .continuous).fill(Theme.bgRaised) }
                    }
                    .padding(.leading, 22)
                if let work {
                    Label(work, systemImage: "chevron.right")
                        .labelStyle(.titleAndIcon)
                        .font(.caption)
                        .foregroundStyle(Theme.textTertiary)
                        .padding(.leading, 22)
                }
            }
        case .handoff(let from, let to, let question):
            divider {
                if from == nil { Text("You gave it to \(b.name(to))") }
                else if question.isEmpty { Text("You handed it to \(b.name(to))") }
                else { Text("You handed it to \(b.name(to)): \(question)") }
            }
        case .passed(let from, let to, let question):
            divider {
                if from == to { Text("\(b.name(from)) moved it to a new conversation of its own") }
                else if question.isEmpty { Text("\(b.name(from)) handed it to \(b.name(to))") }
                else { Text("\(b.name(from)) handed it to \(b.name(to)): \(question)") }
            }
        case .restart(let who, let question):
            divider {
                if question.isEmpty { Text("You moved it to a new conversation of \(b.name(who))") }
                else { Text("You moved it to a new conversation of \(b.name(who)): \(question)") }
            }
        case .round(let n, let text):
            divider { Text("Round \(n) · \(text)") }
        case .problem(let text):
            Label(text, systemImage: "exclamationmark.triangle.fill")
                .font(.caption)
                .foregroundStyle(Theme.danger)
        case .event(let who, let text):
            HStack(spacing: 6) {
                if let who { AgentIcon(agent: who, size: 12) } else { Image(systemName: "person.fill").font(.caption2) }
                Text(verbatim: text)
                Text(e.at, format: .dateTime.hour().minute()).foregroundStyle(Theme.textTertiary)
            }
            .font(.caption)
            .foregroundStyle(Theme.textSecondary)
        }
    }

    /// A full-width hairline carrying a sentence.
    private func divider<Content: View>(@ViewBuilder _ label: () -> Content) -> some View {
        HStack(spacing: 10) {
            Rectangle().fill(Theme.hairline).frame(height: 1)
            label()
                .font(.caption.weight(.medium))
                .foregroundStyle(Theme.textSecondary)
                .multilineTextAlignment(.center)
                .layoutPriority(1)
            Rectangle().fill(Theme.hairline).frame(height: 1)
        }
        .padding(.vertical, 2)
    }

    // MARK: Composer

    private func composer(_ t: TeamThread, _ b: TeamBoard) -> some View {
        let target = recipient ?? t.holder ?? t.usual ?? b.members.first?.id ?? ""
        let name = b.name(target)
        let handsOver = target != t.holder
        return HStack(alignment: .bottom, spacing: 10) {
            Menu {
                ForEach(b.members) { m in
                    Button { recipient = m.id } label: {
                        if m.id == t.holder { Text("\(m.name) (has it)") } else { Text(verbatim: m.name) }
                    }
                }
            } label: {
                HStack(spacing: 5) {
                    AgentIcon(agent: target, size: 14)
                    Text("To: \(name)")
                }
            }
            .menuStyle(.button)
            .buttonStyle(.plain)
            .fixedSize()
            .padding(.bottom, 4)
            TextField("Message", text: $draft,
                      prompt: handsOver ? Text("Message \(name) (hands it over)") : Text("Message \(name)"),
                      axis: .vertical)
                .textFieldStyle(.plain)
                .font(.system(size: Theme.readingSize))
                .lineLimit(1...5)
                .padding(.bottom, 4)
                .onSubmit { send(t, to: target) }
            Button { send(t, to: target) } label: {
                Image(systemName: handsOver ? "arrow.right" : "arrow.up").fontWeight(.semibold).frame(width: 18, height: 18)
                    .contentTransition(.symbolEffect(.replace))
            }
            .buttonStyle(.glassProminent)
            .buttonBorderShape(.circle)
            .disabled(draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || target.isEmpty || t.handoff != nil)
            .accessibilityLabel(handsOver ? Text("Hand Over") : Text("Send"))
        }
        .padding(.leading, 14).padding(.trailing, 8).padding(.vertical, 8)
        .glassEffect(.regular, in: .rect(cornerRadius: Theme.Radius.composer))
        .popover(isPresented: Binding(get: { handingTo != nil }, set: { if !$0 { handingTo = nil } }), arrowEdge: .top) {
            if let to = handingTo, let m = b.member(to) {
                TeamHandoverPopover(thread: t, to: m, fromName: t.holder.map { b.name($0) }, initialQuestion: draft) { q, folder in
                    try await team.handOver(t.id, to: to, question: q, folder: folder)
                    handingTo = nil
                    draft = ""
                    recipient = nil
                } cancel: { handingTo = nil }
            }
        }
    }

    /// To the holder it is a message; to anyone else it is a hand-over, confirmed first.
    private func send(_ t: TeamThread, to target: String) {
        guard !target.isEmpty, t.handoff == nil, !draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
        guard target == t.holder else { handingTo = target; return }
        let text = draft
        draft = ""
        recipient = nil
        Task {
            do { try await team.send(text, in: t.id) }
            catch { draft = text; problem = error.localizedDescription }
        }
    }

    /// Runs an action on the bridge; a refusal is said in an alert.
    private func act(_ work: @escaping () async throws -> Void) {
        Task {
            do { try await work() } catch { problem = error.localizedDescription }
        }
    }
}

// The thread's timeline gets the holder's words only when its turn ends, so while it works this row says so: for how
// long, and what it is doing right now, read from its conversation's live steps (the view follows that conversation
// while it is on screen). Clicking it opens the conversation.
private struct TeamWorkingRow: View {
    let agent: String
    let name: String
    let sessionID: String?

    @Environment(AppModel.self) private var model
    @Environment(MacNavigation.self) private var navigation
    @State private var followed: ChatStore?

    var body: some View {
        let store = sessionID.flatMap { model.existingStore($0) }
        let live = store.flatMap(Self.liveLine)
        let started = sessionID.flatMap { model.turnStarts[$0] } ?? store?.turnStartedAt
        Button {
            if let sessionID { navigation.selection = sessionID }
        } label: {
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 6) {
                    AgentIcon(agent: agent, size: 16)
                    Text("\(name) is working…")
                        .font(.callout.weight(.semibold))
                        .shimmer()
                    if let started {
                        Text(started, style: .timer)
                            .font(.caption)
                            .monospacedDigit()
                            .foregroundStyle(Theme.textTertiary)
                    }
                }
                if let live {
                    Text(verbatim: live)
                        .font(.caption)
                        .foregroundStyle(Theme.textSecondary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                        .padding(.leading, 22)
                        .contentTransition(.opacity)
                        .animation(Motion.quick, value: live)
                }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(sessionID == nil)
        .help(Text("Open \(name)’s conversation"))
        .task(id: sessionID) {
            if let f = followed { model.unwatch(f); followed = nil }
            guard let sid = sessionID else { return }
            let s = model.store(for: sid)
            // a conversation the list has not shown yet: the store would guess its agent
            if !s.attached, s.entries.isEmpty, !model.sessions.contains(where: { $0.id == sid }) { s.agent = agent }
            followed = s
            model.watch(s)
            if !s.attached { await model.attach(s) }
        }
        .onDisappear {
            if let f = followed { model.unwatch(f); followed = nil }
        }
    }

    /// The current action of the turn still going, or the last thing it said along the way.
    private static func liveLine(_ s: ChatStore) -> String? {
        guard s.running else { return nil }
        for item in s.displayItems().reversed() {
            switch item {
            case .segment(let seg):
                if let line = seg.liveLine { return line }
            case .answer(let m):
                let line = m.text.split(whereSeparator: \.isNewline).last { !$0.trimmingCharacters(in: .whitespaces).isEmpty }
                if let line { return String(line).trimmingCharacters(in: .whitespaces) }
            case .user:
                return nil
            default:
                continue
            }
        }
        return nil
    }
}
