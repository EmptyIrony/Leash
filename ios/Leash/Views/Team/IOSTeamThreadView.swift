#if os(iOS)
import SwiftUI
import PhotosUI
import UniformTypeIdentifiers

// A Team thread on the iPhone: the baton strip (who has worked on it, who holds it now; tap a chip to watch that
// agent's live conversation in place), the merged timeline of everyone's words and the hand-overs between them, and
// a Liquid Glass dock with what waits for you here, a hand-over you are setting up, and the composer (text, photos,
// files; Hand-Over mode sends the words with the hand-over). The live view is the agent's own ChatView, embedded.

struct IOSTeamThreadView: View {
    let threadID: String
    /// Pushes a conversation (an earlier one, or a holder's standalone chat) onto the Team stack.
    var openSession: (String) -> Void

    private enum ContentMode: Hashable {
        case timeline
        case session(agent: String, sessionId: String)
    }

    @Environment(AppModel.self) private var model
    @Environment(\.scenePhase) private var scenePhase
    @State private var mode: ContentMode = .timeline
    @State private var composer = IOSTeamComposerState()
    @State private var sheet: IOSTeamHandoverMode?
    @State private var confirmDone = false
    @State private var actionError: String?
    @State private var position = ScrollPosition(edge: .bottom)
    @State private var pinned = true
    private var team: TeamModel { .shared }
    private var voiceOwner: String { "team.\(threadID)" }

    var body: some View {
        let b = team.board
        Group {
            if let t = b.thread(threadID) {
                content(t, b)
                    .safeAreaBar(edge: .top, spacing: 0) { batonStrip(t, b) }
                    .navigationTitle(Text(verbatim: t.label))
                    .navigationSubtitle(subtitle(t, b))
                    .inlineNavigationTitle()
                    .toolbar { toolbar(t, b) }
                    .sheet(item: $sheet) { m in IOSTeamHandoverSheet(mode: m) }
                    .confirmationDialog(Text("\(b.name(t.holder)) is still working on it"), isPresented: $confirmDone, titleVisibility: .visible) {
                        Button("Mark as Done Anyway") { act { try await team.markDone(t.id) } }
                        Button("Cancel", role: .cancel) {}
                    } message: {
                        Text("Its conversation keeps going; the thread only leaves the board. You can reopen it from Done.")
                    }
                    .onChange(of: t.holder) { _, holder in
                        // watching the previous holder live when the baton moved: follow it to the new holder
                        if case .session(let a, _) = mode, a != holder, let h = holder, let sid = t.sessions[h] {
                            withAnimation(Motion.quick) { mode = .session(agent: h, sessionId: sid) }
                        }
                    }
            } else {
                ContentUnavailableView("Thread Not Found", systemImage: "questionmark.bubble",
                                       description: Text("It may have been marked done on another device."))
            }
        }
        .background { SpaceBackground(stars: false) }
        .onAppear { team.appeared() }
        .onDisappear {
            if IOSVoiceInput.shared.isRecording(for: voiceOwner) {
                IOSVoiceInput.shared.stop()
            }
            team.disappeared()
        }
        .onChange(of: scenePhase) { _, phase in
            if phase != .active && IOSVoiceInput.shared.isRecording(for: voiceOwner) {
                IOSVoiceInput.shared.stop()
            }
        }
    }

    // MARK: Chrome

    private func subtitle(_ t: TeamThread, _ b: TeamBoard) -> String {
        if t.merged { return String(localized: "Marked as done") }
        if case .writing(let from, _)? = t.handoff { return String(localized: "Writing handoff note (\(b.name(from)))…") }
        guard let h = t.holder else { return String(localized: "Unassigned") }
        return t.running ? String(localized: "\(b.name(h)) is working…") : String(localized: "Held by \(b.name(h))")
    }

    /// The conversation the Live button shows: the one being watched, else the holder's, else the last participant's.
    private func liveTarget(_ t: TeamThread) -> (agent: String, sid: String)? {
        if case .session(let a, let s) = mode { return (a, s) }
        if let h = t.holder, let s = t.sessions[h] { return (h, s) }
        if let p = t.participants.last(where: { t.sessions[$0] != nil }), let s = t.sessions[p] { return (p, s) }
        return nil
    }

    private var watching: Bool { if case .session = mode { return true }; return false }

    @ToolbarContentBuilder private func toolbar(_ t: TeamThread, _ b: TeamBoard) -> some ToolbarContent {
        if let live = liveTarget(t), !team.isSample {
            ToolbarItem(placement: .topBarTrailing) {
                Button {
                    Haptics.selection()
                    withAnimation(Motion.quick) { mode = watching ? .timeline : .session(agent: live.agent, sessionId: live.sid) }
                } label: {
                    if watching { Label("Timeline", systemImage: "text.bubble") } else { Label("Live", systemImage: "terminal") }
                }
                .accessibilityHint(watching ? Text("Back to the thread’s timeline") : Text("Watch \(b.name(live.agent))’s live conversation here"))
            }
        }
        ToolbarItem(placement: .topBarTrailing) {
            Menu { moreMenu(t, b) } label: { Label("More", systemImage: "ellipsis") }
                .menuOrder(.fixed)
        }
    }

    @ViewBuilder private func moreMenu(_ t: TeamThread, _ b: TeamBoard) -> some View {
        if t.handoff != nil {
            Button(role: .destructive) { act { try await team.cancelHandOver(t.id) } } label: { Label("Stop Hand-Over", systemImage: "stop.circle") }
        }
        if !t.merged, t.handoff == nil, b.members.contains(where: { $0.id != t.holder }) {
            Button { sheet = t.holder == nil ? .assign(thread: t.id, to: t.usual) : .handOver(thread: t.id, to: nil) } label: {
                Label("Hand Over…", systemImage: "arrow.triangle.swap")
            }
        }
        if !t.merged, let holder = t.holder, t.handoff == nil, t.sessions[holder] != nil || team.isSample {
            Button { sheet = .restart(thread: t.id, agent: holder) } label: { Label("Continue in New Conversation", systemImage: "plus.bubble") }
        }
        if t.merged {
            Button { act { try await team.reopen(t.id) } } label: { Label("Reopen", systemImage: "arrow.uturn.backward.circle") }
        } else {
            Button {
                if t.running || t.handoff != nil { confirmDone = true } else { act { try await team.markDone(t.id); Haptics.success() } }
            } label: { Label("Mark as Done", systemImage: "checkmark.circle") }
        }
        if let holder = t.holder, let sid = t.sessions[holder] {
            Divider()
            Button { openSession(sid) } label: { Label("Open Standalone Chat", systemImage: "arrow.up.right.square") }
        }
        let earlier = t.participants.flatMap { p in (t.earlier[p] ?? []).enumerated().map { EarlierConversation(agent: p, number: $0.offset + 1, sessionId: $0.element) } }
        if !earlier.isEmpty {
            Menu {
                ForEach(earlier) { e in
                    Button { openSession(e.sessionId) } label: { Text("\(b.name(e.agent)) · Earlier Conversation \(e.number)") }
                }
            } label: {
                Label("Earlier Conversations", systemImage: "clock.arrow.circlepath")
            }
        }
    }

    private struct EarlierConversation: Identifiable {
        let agent: String
        let number: Int
        let sessionId: String
        var id: String { sessionId }
    }

    // MARK: Baton strip

    private func orderedParticipants(_ t: TeamThread) -> [String] {
        var list = t.participants.filter { $0 != t.holder }
        if let h = t.holder { list.append(h) }
        return list
    }

    private func batonStrip(_ t: TeamThread, _ b: TeamBoard) -> some View {
        let trail = orderedParticipants(t)
        return ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 6) {
                ForEach(Array(trail.enumerated()), id: \.offset) { idx, p in
                    if idx > 0 {
                        Image(systemName: "arrow.right").font(.caption2.weight(.semibold)).foregroundStyle(Theme.textTertiary)
                    }
                    batonChip(p, t, b)
                }
                if let home = t.borrowedFrom, t.handoff == nil, !t.merged {
                    Button { beginHandOver(to: home, t, b) } label: {
                        Label("Return to \(b.name(home))", systemImage: "arrow.uturn.backward")
                            .font(.footnote.weight(.medium))
                            .foregroundStyle(Theme.accent)
                            .padding(.horizontal, 10)
                            .frame(minHeight: 32)
                            .background(Theme.accent.opacity(0.12), in: .capsule)
                            .padding(.vertical, 6)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.pressable)
                    .transition(Motion.pop)
                }
            }
            .padding(.horizontal, 16)
        }
        .scrollClipDisabled()
        .frame(minHeight: 44)
        .padding(.bottom, 4)
        .animation(Motion.layout, value: t.borrowedFrom)
        .animation(Motion.quick, value: t.holder)
    }

    private func batonChip(_ p: String, _ t: TeamThread, _ b: TeamBoard) -> some View {
        let holding = p == t.holder
        let writing: Bool = { if case .writing(let from, _)? = t.handoff { return from == p }; return false }()
        let sid = t.sessions[p]
        let viewing: Bool = { if case .session(let a, _) = mode { return a == p }; return false }()
        let tint = Theme.agentTint(for: p)
        return Button {
            guard let sid, !team.isSample else { return }
            Haptics.selection()
            withAnimation(Motion.quick) { mode = viewing ? .timeline : .session(agent: p, sessionId: sid) }
        } label: {
            HStack(spacing: 5) {
                AgentIcon(agent: p, size: 14)
                Text(verbatim: b.name(p))
                    .font(.footnote.weight(holding ? .semibold : .medium))
                    .foregroundStyle(Theme.textPrimary)
                    .lineLimit(1)
                if writing {
                    Text("Writing note…").font(.caption).foregroundStyle(tint).shimmer()
                } else if holding {
                    Circle().fill(t.running ? Theme.running : tint).frame(width: 6, height: 6)
                } else {
                    Text("Paused").font(.caption).foregroundStyle(Theme.textTertiary)
                }
            }
            .padding(.horizontal, 10)
            .frame(minHeight: 32)
            .background(Capsule().fill(viewing ? tint.opacity(0.22) : holding ? tint.opacity(0.14) : Theme.bgSunken))
            .overlay(Capsule().strokeBorder(viewing ? tint : holding ? tint.opacity(0.55) : Theme.hairline, lineWidth: holding || viewing ? 1.25 : 1))
            .opacity(holding || writing || viewing ? 1 : 0.75)
            .padding(.vertical, 6)
            .contentShape(Rectangle())
        }
        .buttonStyle(.pressable)
        .accessibilityHint(sid != nil ? Text("Watch \(b.name(p))’s live conversation here") : Text(verbatim: ""))
        .accessibilityAddTraits(viewing ? .isSelected : [])
        .contextMenu {
            if let sid {
                Button { withAnimation(Motion.quick) { mode = .session(agent: p, sessionId: sid) } } label: {
                    Label("View Live Session Here", systemImage: "terminal")
                }
                Button { openSession(sid) } label: { Label("Open Standalone Conversation", systemImage: "arrow.up.right.square") }
            }
            if !holding && !t.merged && t.handoff == nil {
                Button { beginHandOver(to: p, t, b) } label: { Label("Hand Over to \(b.name(p))", systemImage: "arrow.right.circle") }
            }
            let earlier = t.earlier[p] ?? []
            if !earlier.isEmpty {
                Divider()
                ForEach(Array(earlier.enumerated().reversed()), id: \.offset) { i, old in
                    Button("Open Earlier Conversation \(i + 1)") { openSession(old) }
                }
            }
        }
    }

    // MARK: Content

    @ViewBuilder private func content(_ t: TeamThread, _ b: TeamBoard) -> some View {
        switch mode {
        case .timeline:
            timeline(t, b)
                // files in the timeline open from the holder's computer, relative paths from its conversation's folder
                .environment(\.embedAgent, t.holder ?? t.usual ?? "agy")
                .environment(\.transcriptSession, t.holder.flatMap { t.sessions[$0] })
                .overlay(alignment: .bottomTrailing) { jumpButton(running: t.running) }
                .safeAreaBar(edge: .bottom, spacing: 0) {
                    IOSTeamThreadDock(
                        thread: t,
                        board: b,
                        voiceOwner: voiceOwner,
                        composer: composer,
                        actionError: $actionError,
                        onOpenSessionMode: { agent, sid in
                            withAnimation(Motion.quick) { mode = .session(agent: agent, sessionId: sid) }
                        },
                        onReopen: { act { try await team.reopen(t.id); Haptics.selection() } },
                        onSent: { pinned = true }
                    )
                }
        case .session(_, let sid):
            ChatView(store: model.store(for: sid), openSession: openSession, embedded: true)
                .id(sid)
        }
    }

    private enum Row: Identifiable {
        case entry(TeamEntry)
        case writing(String)
        case working(String)

        var id: String {
            switch self {
            case .entry(let e): e.id
            case .writing: "timeline.writing"
            case .working: "timeline.working"
            }
        }
    }

    private func rows(_ t: TeamThread) -> [Row] {
        var r = t.entries.map(Row.entry)
        if case .writing(let from, _)? = t.handoff { r.append(.writing(from)) }
        else if t.running, let h = t.holder { r.append(.working(h)) }
        return r
    }

    private func timeline(_ t: TeamThread, _ b: TeamBoard) -> some View {
        let list = rows(t)
        return ScrollView {
            LazyVStack(alignment: .leading, spacing: 14) {
                if list.isEmpty {
                    ContentUnavailableView("Nothing Here Yet", systemImage: "text.bubble",
                                           description: Text("Messages, hand-overs and the agents’ answers show here."))
                        .padding(.top, 40)
                }
                ForEach(list) { row in
                    Group {
                        switch row {
                        case .entry(let e): entry(e, b)
                        case .writing(let from): writingRow(from, t, b)
                        case .working(let h): workingCard(h, t, b)
                        }
                    }
                    .transition(Motion.sent)
                }
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 16)
        }
        .scrollPosition($position)
        .defaultScrollAnchor(.bottom)
        .scrollDismissesKeyboard(.interactively)
        .scrollEdgeEffectStyle(.soft, for: [.top, .bottom])
        .onScrollGeometryChange(for: Bool.self) { g in
            // contentOffset is UIKit's (−top inset at the top) and containerSize excludes both insets (as ChatView)
            g.contentOffset.y + g.contentInsets.top + g.containerSize.height >= g.contentSize.height - 48
        } action: { _, atEnd in
            if pinned != atEnd { pinned = atEnd }
        }
        .onChange(of: list.last?.id) { _, _ in
            // something you wrote takes you to the end even from further up; the rest follows only while you are there
            let mine: Bool = { if case .you? = t.entries.last?.kind { return true }; return false }()
            if pinned || mine { withAnimation(Motion.layout) { position.scrollTo(edge: .bottom) } }
        }
    }

    private func jumpButton(running: Bool) -> some View {
        ZStack {
            if !pinned {
                Button {
                    Haptics.impact(.light, intensity: 0.7)
                    withAnimation(Motion.layout) { position.scrollTo(edge: .bottom) }
                } label: {
                    ZStack(alignment: .topTrailing) {
                        Image(systemName: "arrow.down")
                            .font(.callout.weight(.semibold))
                            .foregroundStyle(Theme.textPrimary)
                            .frame(width: 40, height: 40)
                        if running {
                            Circle()
                                .fill(Theme.running)
                                .frame(width: 8, height: 8)
                                .overlay(Circle().stroke(Theme.bgBase, lineWidth: 1.5))
                                .offset(x: -5, y: 5)
                                .transition(Motion.pop)
                        }
                    }
                    .contentShape(Circle())
                }
                .buttonStyle(.pressable)
                .glassEffect(.regular.interactive(), in: .circle)
                .accessibilityLabel("Scroll to bottom")
                .transition(Motion.pop)
            }
        }
        .padding(.trailing, 16)
        .padding(.bottom, 10)
        .animation(Motion.quick, value: pinned)
    }

    // MARK: Entries

    private static let bubble = UnevenRoundedRectangle(topLeadingRadius: Theme.Radius.bubble, bottomLeadingRadius: Theme.Radius.bubble,
                                                       bottomTrailingRadius: Theme.Radius.bubbleTail, topTrailingRadius: Theme.Radius.bubble, style: .continuous)

    @ViewBuilder private func entry(_ e: TeamEntry, _ b: TeamBoard) -> some View {
        switch e.kind {
        case .you(let text, let files, let imageCount):
            VStack(alignment: .trailing, spacing: 6) {
                if imageCount > 0 {
                    Label {
                        if imageCount == 1 { Text("1 image") } else { Text("\(imageCount) images") }
                    } icon: {
                        Image(systemName: "photo")
                    }
                    .font(.footnote.weight(.medium))
                    .foregroundStyle(Theme.textSecondary)
                    .padding(.horizontal, 10).padding(.vertical, 5)
                    .background(Theme.bgSunken, in: .capsule)
                }
                ForEach(files) { FileChip(ref: $0) }
                if !text.isEmpty {
                    HStack {
                        Spacer(minLength: 48)
                        Text(verbatim: text)
                            .font(.system(size: Theme.readingSize))
                            .lineSpacing(3)
                            .foregroundStyle(Theme.textPrimary)
                            .padding(.horizontal, 14).padding(.vertical, 10)
                            .background(Theme.accent.opacity(0.16), in: Self.bubble)
                            .messageMenu(text)
                    }
                }
            }
            .frame(maxWidth: .infinity, alignment: .trailing)
            .padding(.top, 6)
        case .agent(let who, let text, let work, let note):
            agentEntry(who: who, name: b.name(who), at: e.at, text: text, work: work, note: note)
        case .handoff(let from, let to, let question):
            bridge(from: from, to: to, badge: from == nil ? String(localized: "Assigned") : String(localized: "Handed Over"), question: question, at: e.at, b)
        case .passed(let from, let to, let question):
            bridge(from: from, to: to, badge: from == to ? String(localized: "Fresh Context") : String(localized: "Auto Relay"), question: question, at: e.at, b)
        case .restart(let who, let question):
            bridge(from: who, to: who, badge: String(localized: "New Conversation"), question: question, at: e.at, b)
        case .round(let n, let text):
            HStack(alignment: .firstTextBaseline, spacing: 10) {
                Text("↻ Round \(n)")
                    .font(.caption.weight(.semibold))
                    .monospacedDigit()
                    .foregroundStyle(n >= 3 ? Theme.attention : Theme.textSecondary)
                    .padding(.horizontal, 8).padding(.vertical, 3)
                    .background((n >= 3 ? Theme.attention : Theme.textTertiary).opacity(0.14), in: .capsule)
                Text(verbatim: text)
                    .font(.subheadline)
                    .foregroundStyle(Theme.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 12).padding(.vertical, 10)
            .background(Theme.bgSunken, in: RoundedRectangle(cornerRadius: Theme.Radius.inset, style: .continuous))
            .overlay {
                RoundedRectangle(cornerRadius: Theme.Radius.inset, style: .continuous)
                    .strokeBorder(n >= 3 ? Theme.attention.opacity(0.5) : Theme.hairline)
            }
        case .problem(let text):
            Label(text, systemImage: "exclamationmark.triangle.fill")
                .font(.subheadline)
                .foregroundStyle(Theme.danger)
                .padding(.horizontal, 12).padding(.vertical, 10)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(Theme.danger.opacity(0.10), in: RoundedRectangle(cornerRadius: Theme.Radius.inset, style: .continuous))
        case .event(let who, let text):
            HStack(spacing: 6) {
                if let who { AgentIcon(agent: who, size: 13) } else { Image(systemName: "person.fill").font(.caption2) }
                Text(verbatim: text).font(.footnote)
                Text(e.at, format: .dateTime.hour().minute()).font(.caption2).foregroundStyle(Theme.textTertiary)
            }
            .foregroundStyle(Theme.textSecondary)
            .frame(maxWidth: .infinity, alignment: .center)
        }
    }

    private func agentEntry(who: String, name: String, at: Date, text: String, work: String?, note: Bool) -> some View {
        let tint = Theme.agentTint(for: who)
        return VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 7) {
                AgentIcon(agent: who, size: 16)
                Text(verbatim: name).font(.subheadline.weight(.semibold)).foregroundStyle(Theme.textPrimary)
                if note {
                    Label("Handoff note", systemImage: "doc.text.fill")
                        .font(.caption.weight(.medium))
                        .foregroundStyle(tint)
                        .padding(.horizontal, 7).padding(.vertical, 2)
                        .background(tint.opacity(0.14), in: .capsule)
                }
                Spacer(minLength: 0)
                Text(at, format: .dateTime.hour().minute()).font(.caption2).foregroundStyle(Theme.textTertiary)
            }
            MarkdownView(text: text)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(note ? 14 : 0)
                .padding(.leading, note ? 4 : 0)
                .background {
                    if note {
                        let shape = RoundedRectangle(cornerRadius: Theme.Radius.card, style: .continuous)
                        shape.fill(Theme.bgRaised)
                            .overlay(alignment: .leading) {
                                Capsule().fill(tint).frame(width: 3).padding(.vertical, 10).padding(.leading, 5)
                            }
                            .overlay { shape.strokeBorder(tint.opacity(0.3), lineWidth: 1) }
                    }
                }
                .messageMenu(text, markdown: true)
            if let work {
                Label(work, systemImage: "wrench.and.screwdriver")
                    .font(.caption)
                    .foregroundStyle(Theme.textTertiary)
            }
        }
    }

    /// A baton passed between two agents (or to a new conversation of the same one): both tints, quietly.
    private func bridge(from: String?, to: String, badge: String, question: String, at: Date, _ b: TeamBoard) -> some View {
        let left = from.map { Theme.agentTint(for: $0) } ?? Theme.accent
        let right = Theme.agentTint(for: to)
        let line = LinearGradient(colors: [left, right], startPoint: .leading, endPoint: .trailing)
        let shape = RoundedRectangle(cornerRadius: Theme.Radius.row, style: .continuous)
        return VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 6) {
                if let from {
                    AgentIcon(agent: from, size: 14)
                        .padding(5)
                        .background(left.opacity(0.14), in: .circle)
                        .accessibilityLabel(Text(verbatim: b.name(from)))
                    Capsule().fill(line).frame(width: 22, height: 1.5)
                    Image(systemName: "arrow.right").font(.caption2.weight(.bold)).foregroundStyle(right)
                }
                HStack(spacing: 4) {
                    AgentIcon(agent: to, size: 14)
                    Text(verbatim: b.name(to)).font(.footnote.weight(.semibold)).foregroundStyle(Theme.textPrimary).lineLimit(1)
                }
                .padding(.horizontal, 8).padding(.vertical, 3)
                .background(right.opacity(0.14), in: .capsule)
                Text(verbatim: badge).font(.caption).foregroundStyle(Theme.textSecondary).lineLimit(1)
                Spacer(minLength: 4)
                Text(at, format: .dateTime.hour().minute()).font(.caption2).foregroundStyle(Theme.textTertiary)
            }
            if !question.isEmpty {
                Text(verbatim: question)
                    .font(.subheadline)
                    .foregroundStyle(Theme.textPrimary)
                    .textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(.horizontal, 12).padding(.vertical, 10)
        .background(LinearGradient(colors: [left.opacity(0.07), right.opacity(0.07)], startPoint: .leading, endPoint: .trailing), in: shape)
        .overlay { shape.strokeBorder(line.opacity(0.35), lineWidth: 1) }
    }

    private func writingRow(_ from: String, _ t: TeamThread, _ b: TeamBoard) -> some View {
        HStack(spacing: 8) {
            AgentIcon(agent: from, size: 16)
            Text("\(b.name(from)) is writing the handoff note…")
                .font(.subheadline)
                .foregroundStyle(Theme.textSecondary)
                .shimmer()
            Spacer(minLength: 4)
            Button("Stop") { act { try await team.cancelHandOver(t.id) } }
                .font(.footnote.weight(.semibold))
                .foregroundStyle(Theme.danger)
                .frame(minWidth: 44, minHeight: 44)
                .contentShape(Rectangle())
                .buttonStyle(.pressable)
        }
    }

    private func workingCard(_ holder: String, _ t: TeamThread, _ b: TeamBoard) -> some View {
        IOSTeamWorkingCard(agent: holder, name: b.name(holder), sessionID: team.isSample ? nil : t.sessions[holder]) {
            if let sid = t.sessions[holder], !team.isSample {
                Haptics.selection()
                withAnimation(Motion.quick) { mode = .session(agent: holder, sessionId: sid) }
            }
        }
    }

    private func beginHandOver(to agent: String, _ t: TeamThread, _ b: TeamBoard) {
        Haptics.selection()
        withAnimation(Motion.layout) {
            mode = .timeline
            composer.handOverTarget = agent
            composer.handOverNeedsFolder = false
            composer.handOverError = nil
            composer.handOverFolder = b.member(agent)?.home ?? ""
            if composer.draft.isEmpty, let ask = t.ask { composer.draft = ask }
        }
        composer.focusTick += 1
    }

    /// Runs an action on the bridge; a refusal stays above the composer (or the done bar) until dismissed.
    private func act(_ work: @escaping () async throws -> Void) {
        actionError = nil
        Task {
            do { try await work() } catch { withAnimation(Motion.layout) { actionError = error.localizedDescription }; Haptics.error() }
        }
    }
}

/// Isolated composer & handover state for `IOSTeamThreadView` so typing and 60Hz voice meters never re-render the timeline.
@Observable
@MainActor
private final class IOSTeamComposerState {
    var draft = ""
    var handOverTarget: String?
    var handOverFolder = ""
    var handOverNeedsFolder = false
    var handOverBusy = false
    var handOverError: String?
    var images: [IOSDraftImage] = []
    var files: [PendingFile] = []
    var uploading = false
    var uploaded: [String: JSON] = [:]
    var composerError: String?
    var focusTick = 0
}

private struct IOSTeamThreadDock: View {
    @Environment(AppModel.self) private var model
    let thread: TeamThread
    let board: TeamBoard
    let voiceOwner: String
    let composer: IOSTeamComposerState
    @Binding var actionError: String?
    let onOpenSessionMode: (String, String) -> Void
    let onReopen: () -> Void
    let onSent: () -> Void

    @FocusState private var composerFocused: Bool
    @Namespace private var glassNS
    @State private var browsingFolder = false
    @State private var pickerItems: [PhotosPickerItem] = []
    @State private var showPhotoPicker = false
    @State private var showFileImporter = false
    @State private var showVoiceKeyAlert = false
    @State private var showVoiceSettings = false
    private var team: TeamModel { .shared }

    private var draftBinding: Binding<String> {
        Binding(get: { composer.draft }, set: { composer.draft = $0 })
    }

    private var folderBinding: Binding<String> {
        Binding(get: { composer.handOverFolder }, set: { composer.handOverFolder = $0 })
    }

    var body: some View {
        let t = thread
        let b = board
        let prompts = b.prompts.filter { $0.thread == t.id }
        GlassEffectContainer(spacing: 8) {
            VStack(spacing: 8) {
                if t.approval != nil {
                    IOSTeamApprovalCard(thread: t, board: b, docked: true)
                        .glassEffectID("approval", in: glassNS)
                        .glassEffectTransition(.materialize)
                        .transition(Motion.tray)
                }
                ForEach(prompts) { p in
                    IOSTeamPromptCard(prompt: p, board: b, open: {
                        if let sid = p.sessionId { onOpenSessionMode(p.agent, sid) }
                    }, docked: true)
                    .glassEffectID("prompt." + p.id, in: glassNS)
                    .glassEffectTransition(.materialize)
                    .transition(Motion.tray)
                }
                if let actionError {
                    actionErrorTray(actionError)
                        .glassEffectID("action-error", in: glassNS)
                        .glassEffectTransition(.materialize)
                        .transition(Motion.tray)
                }
                if t.merged {
                    mergedBar(t)
                        .glassEffectID("merged", in: glassNS)
                } else {
                    if let to = composer.handOverTarget, let target = b.member(to) {
                        handOverTray(t, b, target: target)
                            .glassEffectID("handover", in: glassNS)
                            .glassEffectTransition(.materialize)
                            .transition(Motion.tray)
                    }
                    slab(t, b)
                }
            }
        }
        .padding(.horizontal, 12)
        .padding(.top, 8)
        .padding(.bottom, 8)
        .animation(Motion.layout, value: prompts.count)
        .animation(Motion.layout, value: t.approval)
        .animation(Motion.layout, value: composer.handOverTarget)
        .animation(Motion.layout, value: t.merged)
        .animation(Motion.layout, value: actionError)
        .onChange(of: composer.focusTick) { _, _ in composerFocused = true }
        .onChange(of: pickerItems) { _, items in loadPicked(items) }
        .sheet(isPresented: $browsingFolder) {
            NavigationStack {
                FolderBrowser(path: nil, agent: composer.handOverTarget ?? "", pick: { composer.handOverFolder = $0; browsingFolder = false },
                              actionTitle: "Use This Folder", actionIcon: "checkmark.circle.fill")
                    .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Cancel", role: .cancel) { browsingFolder = false } } }
            }
            .presentationDetents([.medium, .large])
        }
        .alert("需要 Google AI Studio API Key", isPresented: $showVoiceKeyAlert) {
            Button("前往设置") { showVoiceSettings = true }
            Button("取消", role: .cancel) {}
        } message: {
            Text("在设置中填写 Google AI Studio API Key 即可使用实时语音转写。")
        }
        .sheet(isPresented: $showVoiceSettings) {
            IOSVoiceSettingsSheet()
        }
    }

    private func actionErrorTray(_ message: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(Theme.danger)
            Text(verbatim: message).font(.footnote).foregroundStyle(Theme.textPrimary)
                .frame(maxWidth: .infinity, alignment: .leading)
            Button { actionError = nil } label: {
                Image(systemName: "xmark").font(.caption2.weight(.bold)).foregroundStyle(Theme.textSecondary)
                    .frame(width: 20, height: 20)
                    .iosTeamHitArea()
            }
            .buttonStyle(.pressable)
            .accessibilityLabel("Dismiss")
        }
        .padding(.horizontal, 14).padding(.vertical, 12)
        .iosTeamDockedTray(border: Theme.danger.opacity(0.4))
        .onAppear { AccessibilityNotification.Announcement(message).post() }
    }

    private func mergedBar(_ t: TeamThread) -> some View {
        HStack(spacing: 10) {
            Image(systemName: "checkmark.circle.fill").foregroundStyle(Theme.success)
            Text("Marked as done").font(.subheadline.weight(.medium)).foregroundStyle(Theme.textPrimary)
            Spacer(minLength: 4)
            Button("Reopen", action: onReopen)
                .buttonStyle(.glassProminent)
        }
        .padding(.leading, 16).padding(.trailing, 8)
        .frame(minHeight: 56)
        .glassEffect(.regular, in: .rect(cornerRadius: Theme.Radius.composer))
    }

    private func handOverTray(_ t: TeamThread, _ b: TeamBoard, target: TeamMember) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 6) {
                if let holder = t.holder {
                    AgentIcon(agent: holder, size: 16)
                    Text(verbatim: b.name(holder)).font(.subheadline.weight(.medium)).foregroundStyle(Theme.textPrimary).lineLimit(1)
                    Image(systemName: "arrow.right").font(.caption.weight(.bold)).foregroundStyle(Theme.accent)
                }
                Menu {
                    ForEach(b.members.filter { $0.id != t.holder }) { m in
                        Button { switchTarget(m) } label: { Text(verbatim: handOverOption(m, t, b)) }
                    }
                } label: {
                    HStack(spacing: 4) {
                        AgentIcon(agent: target.id, size: 16)
                        Text(verbatim: target.name).font(.subheadline.weight(.semibold)).lineLimit(1)
                        Image(systemName: "chevron.down").font(.caption2.weight(.bold))
                    }
                    .foregroundStyle(Theme.textPrimary)
                    .padding(.horizontal, 10)
                    .frame(minHeight: 32)
                    .background(Theme.accent.opacity(0.14), in: .capsule)
                    .padding(.vertical, 6)
                    .contentShape(Rectangle())
                }
                .padding(.vertical, -6)
                Spacer(minLength: 4)
                Button { cancelHandOverMode() } label: {
                    Image(systemName: "xmark").font(.caption.weight(.bold)).foregroundStyle(Theme.textSecondary)
                        .frame(width: 24, height: 24)
                        .iosTeamHitArea()
                }
                .buttonStyle(.pressable)
                .accessibilityLabel(Text("Cancel the hand-over"))
            }
            Group {
                if let holder = t.holder {
                    Text("\(b.name(holder)) writes a handoff note first, pauses its conversation, and passes the baton to \(target.name).")
                } else {
                    Text("Assigns this thread directly to \(target.name).")
                }
            }
            .font(.footnote)
            .foregroundStyle(Theme.textSecondary)
            .fixedSize(horizontal: false, vertical: true)

            if composer.handOverNeedsFolder {
                VStack(alignment: .leading, spacing: 6) {
                    HStack(spacing: 8) {
                        TextField("Folder", text: folderBinding, prompt: Text("Folder on \(target.name)’s computer"))
                            .font(.footnote.monospaced())
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                            .padding(.horizontal, 10)
                            .frame(minHeight: 36)
                            .background(Theme.bgSunken, in: RoundedRectangle(cornerRadius: Theme.Radius.inset, style: .continuous))
                        Button("Browse…") { browsingFolder = true }
                            .font(.footnote.weight(.semibold))
                            .buttonStyle(.glass)
                            .disabled(!model.isConnected || team.isSample)
                    }
                    Text("\(target.name) works on another computer. Name the project folder there once; Leash remembers it.")
                        .font(.caption)
                        .foregroundStyle(Theme.textSecondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .transition(Motion.reveal)
            }
            if let err = composer.handOverError {
                Label(err, systemImage: "exclamationmark.triangle.fill")
                    .font(.footnote.weight(.medium))
                    .foregroundStyle(Theme.danger)
                    .transition(Motion.reveal)
            }
        }
        .padding(14)
        .iosTeamDockedTray(tint: Theme.accent.opacity(0.08), border: Theme.accent.opacity(0.35))
        .animation(Motion.layout, value: composer.handOverNeedsFolder)
        .animation(Motion.layout, value: composer.handOverError)
    }

    private func handOverOption(_ m: TeamMember, _ t: TeamThread, _ b: TeamBoard) -> String {
        var tags: [String] = []
        if t.usual == m.id { tags.append(String(localized: "usual")) }
        tags.append(IOSTeamPresence.word(b.presence(of: m.id)))
        return "\(m.name) · " + tags.joined(separator: " · ")
    }

    private func targetID(_ t: TeamThread, _ b: TeamBoard) -> String {
        composer.handOverTarget ?? t.holder ?? t.usual ?? b.members.first?.id ?? ""
    }

    private func composerEnabled(_ t: TeamThread) -> Bool { !t.merged && t.handoff == nil }
    private func takesImages(_ target: String) -> Bool { model.agent(target)?.imageInput ?? model.imageInput }
    private var hasAttachments: Bool { !composer.images.isEmpty || !composer.files.isEmpty }

    private func slab(_ t: TeamThread, _ b: TeamBoard) -> some View {
        let isHandOver = composer.handOverTarget != nil
        let target = targetID(t, b)
        let name = b.name(target)
        let enabled = composerEnabled(t)
        let voiceActive = IOSVoiceInput.shared.isRecording(for: voiceOwner)
        let voiceCapturing = IOSVoiceInput.shared.isActivelyCapturing(for: voiceOwner)
        let slabTint: Color = isHandOver ? Theme.accent.opacity(0.12) : (voiceCapturing ? Theme.danger.opacity(0.08) : .clear)
        return VStack(alignment: .leading, spacing: 8) {
            if let e = composer.composerError { composerErrorLine(e).transition(Motion.reveal) }
            if voiceCapturing {
                IOSVoiceStatusBar(
                    ownerID: voiceOwner,
                    draft: draftBinding,
                    tint: Theme.agentTint(for: target),
                    onError: { composer.composerError = $0 }
                )
                .transition(Motion.reveal)
            }
            if hasAttachments { attachmentStrip.transition(Motion.reveal) }
            HStack(alignment: .bottom, spacing: 8) {
                leadingButton(t, b, target: target, isHandOver: isHandOver)
                ZStack(alignment: .topLeading) {
                    TextField("Message", text: draftBinding,
                              prompt: isHandOver ? Text("Instruction for \(name) (optional)") : Text("Message \(name)"),
                              axis: .vertical)
                        .lineLimit(1...8)
                        .font(.body)
                        .padding(.top, 8)
                        .padding(.bottom, 4)
                        .frame(minHeight: 34)
                        .focused($composerFocused)
                        .disabled(!enabled)
                        .opacity(voiceActive ? 0 : 1)
                        .allowsHitTesting(!voiceActive)
                    if voiceActive {
                        IOSVoiceInPlaceField(
                            ownerID: voiceOwner,
                            font: .body,
                            tint: Theme.agentTint(for: target),
                            onTapToEdit: { composerFocused = true }
                        )
                        .padding(.top, 8)
                        .padding(.bottom, 4)
                        .frame(maxWidth: .infinity, minHeight: 34, alignment: .leading)
                    }
                }
                IOSVoiceButton(
                    ownerID: voiceOwner,
                    draft: draftBinding,
                    enabled: enabled,
                    onStartCapture: {
                        composerFocused = false
                        composer.composerError = nil
                    },
                    onError: { composer.composerError = $0 },
                    onMissingApiKey: { showVoiceKeyAlert = true }
                )
                submitButton(t, b, target: target, isHandOver: isHandOver)
            }
        }
        .padding(.horizontal, 8).padding(.vertical, 6)
        .frame(minHeight: 48)
        .glassEffect(.regular.tint(slabTint), in: .rect(cornerRadius: Theme.Radius.composer))
        .glassEffectID("thread-slab", in: glassNS)
        .opacity(enabled ? 1 : 0.5)
        .animation(Motion.quick, value: composer.composerError)
        .animation(Motion.quick, value: voiceCapturing)
        .animation(Motion.layout, value: composer.images.count + composer.files.count)
        .onChange(of: composer.composerError) { _, e in
            if let e { AccessibilityNotification.Announcement(e).post() }
        }
        .onChange(of: composer.draft) { _, _ in if composer.composerError != nil && !composer.uploading { composer.composerError = nil } }
        .photosPicker(isPresented: $showPhotoPicker, selection: $pickerItems, maxSelectionCount: 4, matching: .images)
        .fileImporter(isPresented: $showFileImporter, allowedContentTypes: [.item], allowsMultipleSelection: true) { addFiles(PendingFile.load($0)) }
    }

    private func composerErrorLine(_ message: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 6) {
            Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(Theme.danger)
            Text(verbatim: message).foregroundStyle(Theme.textPrimary)
                .frame(maxWidth: .infinity, alignment: .leading)
            Button { composer.composerError = nil } label: {
                Image(systemName: "xmark").font(.caption2.weight(.bold)).foregroundStyle(Theme.textSecondary)
                    .frame(width: 20, height: 20)
                    .padding(12)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.pressable)
            .padding(-12)
            .accessibilityLabel("Dismiss")
        }
        .font(.caption.weight(.medium))
        .padding(.leading, 8).padding(.trailing, 4).padding(.top, 4)
    }

    private var attachmentStrip: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                ForEach(composer.images) { item in
                    if let ui = item.thumbnail {
                        Image(uiImage: ui).resizable().scaledToFill().frame(width: 56, height: 56)
                            .clipShape(RoundedRectangle(cornerRadius: Theme.Radius.row, style: .continuous))
                            .overlay(alignment: .topTrailing) {
                                Button {
                                    Haptics.impact(.light, intensity: 0.6)
                                    withAnimation(Motion.quick) { composer.images.removeAll { $0.id == item.id } }
                                } label: {
                                    Image(systemName: "xmark.circle.fill").foregroundStyle(Color.white, Color.black.opacity(0.6))
                                        .iosTeamHitArea()
                                }
                                .offset(x: 4, y: -4)
                                .disabled(composer.uploading)
                                .accessibilityLabel("Remove photo")
                            }
                    }
                }
                ForEach(composer.files) { f in
                    ComposerFileChip(file: f, uploading: composer.uploading) {
                        Haptics.impact(.light, intensity: 0.6)
                        composer.files.removeAll { $0.id == f.id }
                        composer.composerError = nil
                    }
                }
            }
            .padding(.top, 4).padding(.horizontal, 2)
        }
    }

    @ViewBuilder private func leadingButton(_ t: TeamThread, _ b: TeamBoard, target: String, isHandOver: Bool) -> some View {
        if isHandOver {
            Button { cancelHandOverMode(); Haptics.selection() } label: {
                Image(systemName: "arrow.triangle.swap").font(.body.weight(.semibold)).foregroundStyle(Theme.accent).frame(width: 34, height: 34)
                    .contentTransition(.symbolEffect(.replace))
                    .padding(5).contentShape(Rectangle()).padding(-5)
            }
            .buttonStyle(.pressable)
            .accessibilityLabel(Text("Cancel the hand-over"))
        } else {
            Menu {
                if takesImages(target) {
                    Button { showPhotoPicker = true } label: { Label("Photo Library", systemImage: "photo.on.rectangle") }
                }
                Button { showFileImporter = true } label: { Label("Choose Files", systemImage: "folder") }
                let others = b.members.filter { $0.id != t.holder }
                if !others.isEmpty && t.handoff == nil {
                    Divider()
                    Menu {
                        ForEach(others) { m in
                            Button { beginHandOver(to: m.id, t, b) } label: { Text(verbatim: handOverOption(m, t, b)) }
                        }
                    } label: {
                        Label("Hand Over To", systemImage: "arrow.triangle.swap")
                    }
                }
            } label: {
                Image(systemName: "plus").font(.body.weight(.semibold)).foregroundStyle(Theme.textSecondary).frame(width: 34, height: 34)
                    .contentTransition(.symbolEffect(.replace))
                    .padding(5).contentShape(Rectangle()).padding(-5)
            }
            .menuOrder(.fixed)
            .disabled(!composerEnabled(t))
            .accessibilityLabel("Add")
        }
    }

    private func submitButton(_ t: TeamThread, _ b: TeamBoard, target: String, isHandOver: Bool) -> some View {
        let trimmed = composer.draft.trimmingCharacters(in: .whitespacesAndNewlines)
        let folderMissing = isHandOver && composer.handOverNeedsFolder && composer.handOverFolder.trimmingCharacters(in: .whitespaces).isEmpty
        let busy = composer.handOverBusy || composer.uploading
        let canSubmit = !target.isEmpty && composerEnabled(t) && !busy && !folderMissing && (isHandOver || !trimmed.isEmpty || hasAttachments)
        return Button { submit(t, target: target, isHandOver: isHandOver) } label: {
            if isHandOver {
                HStack(spacing: 4) {
                    if busy { ProgressView().controlSize(.small).tint(.white) }
                    Text("Hand Over")
                    Image(systemName: "arrow.right")
                }
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(canSubmit || busy ? Color.white : Theme.textTertiary)
                .padding(.horizontal, 14)
                .frame(height: 34)
                .background(canSubmit || busy ? Theme.accent : Theme.hairline, in: .capsule)
                .padding(5).contentShape(Rectangle()).padding(-5)
            } else {
                ZStack {
                    if busy {
                        ProgressView().controlSize(.small).tint(.white)
                    } else {
                        Image(systemName: "arrow.up").font(.body.weight(.bold))
                            .foregroundStyle(canSubmit ? Color.white : Theme.textTertiary)
                    }
                }
                .frame(width: 34, height: 34)
                .background(canSubmit || busy ? Theme.accent : Theme.hairline, in: .circle)
                .padding(5).contentShape(Rectangle()).padding(-5)
            }
        }
        .buttonStyle(.pressable)
        .disabled(!canSubmit)
        .animation(Motion.quick, value: canSubmit)
        .accessibilityLabel(isHandOver ? Text("Hand Over") : Text("Send"))
    }

    private func beginHandOver(to agent: String, _ t: TeamThread, _ b: TeamBoard) {
        Haptics.selection()
        withAnimation(Motion.layout) {
            composer.handOverTarget = agent
            composer.handOverNeedsFolder = false
            composer.handOverError = nil
            composer.handOverFolder = b.member(agent)?.home ?? ""
            if composer.draft.isEmpty, let ask = t.ask { composer.draft = ask }
        }
        composerFocused = true
    }

    private func switchTarget(_ m: TeamMember) {
        Haptics.selection()
        withAnimation(Motion.layout) {
            composer.handOverTarget = m.id
            composer.handOverNeedsFolder = false
            composer.handOverFolder = m.home ?? ""
            composer.handOverError = nil
        }
    }

    private func cancelHandOverMode() {
        withAnimation(Motion.layout) {
            composer.handOverTarget = nil
            composer.handOverNeedsFolder = false
            composer.handOverError = nil
        }
    }

    private func addFiles(_ r: (files: [PendingFile], tooLarge: [String], unreadable: [String])) {
        if !r.files.isEmpty {
            withAnimation(Motion.quick) { composer.files += r.files }
            Haptics.selection()
        }
        if !r.tooLarge.isEmpty { composer.composerError = String(localized: "Files over 25 MB can't be attached: \(r.tooLarge.joined(separator: ", "))"); Haptics.error() }
        else if !r.unreadable.isEmpty { composer.composerError = String(localized: "Couldn't read: \(r.unreadable.joined(separator: ", "))"); Haptics.error() }
    }

    private func loadPicked(_ items: [PhotosPickerItem]) {
        guard !items.isEmpty else { return }
        Task {
            var decoded: [IOSDraftImage] = []
            for item in items {
                if let raw = try? await item.loadTransferable(type: Data.self) {
                    let built = await Task.detached(priority: .userInitiated) { IOSDraftImage.make(from: raw) }.value
                    if let built { decoded.append(built) }
                }
            }
            if !decoded.isEmpty {
                withAnimation(Motion.quick) { composer.images.append(contentsOf: decoded) }
                Haptics.selection()
            }
            pickerItems = []
        }
    }

    private func submit(_ t: TeamThread, target: String, isHandOver: Bool) {
        if IOSVoiceInput.shared.isRecording(for: voiceOwner) {
            IOSVoiceInput.shared.stop(skipFinalDecode: true)
        }
        guard !target.isEmpty, t.handoff == nil, !composer.handOverBusy, !composer.uploading else { return }
        let text = composer.draft.trimmingCharacters(in: .whitespacesAndNewlines)
        let imgs = composer.images.map(\.data)
        let imgIDs = Set(composer.images.map(\.id))
        let picked = composer.files
        let handing = isHandOver || target != t.holder
        guard handing || !text.isEmpty || !imgs.isEmpty || !picked.isEmpty else { return }
        let sendImgs: [Data]
        var toUpload = picked
        if takesImages(target) {
            sendImgs = imgs
        } else {
            sendImgs = []
            for (idx, d) in imgs.enumerated() {
                if let png = ImageTools.png(d) {
                    toUpload.append(PendingFile(name: imgs.count == 1 ? "image.png" : "image-\(idx + 1).png", data: png))
                }
            }
        }
        let folder = handing && composer.handOverNeedsFolder ? composer.handOverFolder.trimmingCharacters(in: .whitespaces) : nil
        if handing { composer.handOverBusy = true; composer.handOverError = nil }
        composer.uploading = !toUpload.isEmpty
        composer.composerError = nil
        Task {
            defer { composer.handOverBusy = false; composer.uploading = false }
            do {
                var links: [JSON] = []
                for f in toUpload { links.append(try await uploadLink(f, agent: target, thread: t)) }
                if handing {
                    try await team.handOver(t.id, to: target, question: text, folder: folder, images: sendImgs, attachments: links)
                    cancelHandOverMode()
                    Haptics.success()
                } else {
                    try await team.send(text, images: sendImgs, attachments: links, in: t.id)
                    Haptics.impact(.light)
                    onSent()
                }
                withAnimation(Motion.layout) {
                    if composer.draft.trimmingCharacters(in: .whitespacesAndNewlines) == text { composer.draft = "" }
                    composer.images.removeAll { imgIDs.contains($0.id) }
                    composer.files.removeAll { f in picked.contains { $0.id == f.id } }
                }
                composer.uploaded = [:]
            } catch let e as BridgeError where handing && e.code == BridgeError.needsFolder {
                withAnimation(Motion.layout) { composer.handOverNeedsFolder = true }
                Haptics.warning()
            } catch {
                if handing { composer.handOverError = error.localizedDescription } else { composer.composerError = error.localizedDescription }
                Haptics.error()
            }
        }
    }

    private func uploadLink(_ f: PendingFile, agent: String, thread t: TeamThread) async throws -> JSON {
        guard !team.isSample else {
            return .object(["type": "resource_link", "uri": .string("file:///sample/" + f.name), "name": .string(f.name)])
        }
        let key = agent + "|" + f.id.uuidString
        if let done = composer.uploaded[key] { return done }
        let link = try await model.upload(f, agent: agent, sessionId: t.sessions[agent] ?? t.id)
        composer.uploaded[key] = link
        return link
    }
}

/// While the holder works, the timeline has no words from it yet: this card says for how long and what it is doing,
/// read from its conversation's live steps. Tapping it shows that conversation in place.
private struct IOSTeamWorkingCard: View {
    let agent: String
    let name: String
    let sessionID: String?
    var openLive: () -> Void

    @Environment(AppModel.self) private var model
    @State private var followed: ChatStore?

    var body: some View {
        let store = sessionID.flatMap { model.existingStore($0) }
        let live = store.flatMap(IOSTeamLive.line)
        let started = sessionID.flatMap { model.turnStarts[$0] } ?? store?.turnStartedAt
        let tint = Theme.agentTint(for: agent)
        Button(action: openLive) {
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 8) {
                    AgentIcon(agent: agent, size: 16)
                    Text("\(name) is working…").font(.subheadline.weight(.semibold)).foregroundStyle(Theme.textPrimary).shimmer()
                    Spacer(minLength: 4)
                    if let started {
                        Text(started, style: .timer).font(Theme.monoSmall).monospacedDigit().foregroundStyle(Theme.textTertiary)
                    }
                }
                HStack(spacing: 6) {
                    if let live {
                        Text(verbatim: "❯").font(Theme.mono.weight(.bold)).foregroundStyle(tint)
                        Text(verbatim: live)
                            .font(Theme.mono)
                            .foregroundStyle(Theme.codeInk)
                            .lineLimit(1)
                            .truncationMode(.middle)
                            .contentTransition(.opacity)
                    }
                    Spacer(minLength: 4)
                    if sessionID != nil {
                        HStack(spacing: 2) {
                            Text("Live")
                            Image(systemName: "chevron.right")
                        }
                        .font(.footnote.weight(.semibold))
                        .foregroundStyle(Theme.accent)
                    }
                }
                .padding(.horizontal, 10).padding(.vertical, 7)
                .background(Theme.codeBg, in: RoundedRectangle(cornerRadius: Theme.Radius.inset, style: .continuous))
                .animation(Motion.quick, value: live)
            }
            .padding(12)
            .iosTeamCard()
            .overlay { RoundedRectangle(cornerRadius: Theme.Radius.card, style: .continuous).strokeBorder(tint.opacity(0.3)).allowsHitTesting(false) }
        }
        .buttonStyle(.pressable(scale: 0.98))
        .disabled(sessionID == nil)
        .accessibilityHint(sessionID != nil ? Text("Watch \(name)’s live conversation here") : Text(verbatim: ""))
        .task(id: sessionID) { await IOSTeamLive.follow(sessionID, agent: agent, model: model, followed: $followed) }
        .onDisappear { IOSTeamLive.stop(model: model, followed: $followed) }
    }
}
#endif
