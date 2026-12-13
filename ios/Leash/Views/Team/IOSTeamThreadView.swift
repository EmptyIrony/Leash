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

    enum ContentMode: Hashable {
        case timeline
        case session(agent: String, sessionId: String)
    }

    @Environment(AppModel.self) var model
    @Environment(\.scenePhase) var scenePhase
    @State var mode: ContentMode = .timeline
    @State var composer = IOSTeamComposerState()
    @State var sheet: IOSTeamHandoverMode?
    @State var confirmDone = false
    @State var actionError: String?
    @State var position = ScrollPosition(edge: .bottom)
    @State var pinned = true
    var team: TeamModel { .shared }
    var voiceOwner: String { "team.\(threadID)" }


    init(
        threadID: String,
        openSession: @escaping (String) -> Void
    ) {
        self.threadID = threadID
        self.openSession = openSession
    }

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

    func subtitle(_ t: TeamThread, _ b: TeamBoard) -> String {
        if t.merged { return String(localized: "Marked as done") }
        if case .writing(let from, _)? = t.handoff { return String(localized: "Writing handoff note (\(b.name(from)))…") }
        guard let h = t.holder else { return String(localized: "Unassigned") }
        return t.running ? String(localized: "\(b.name(h)) is working…") : String(localized: "Held by \(b.name(h))")
    }

    /// The conversation the Live button shows: the one being watched, else the holder's, else the last participant's.
    func liveTarget(_ t: TeamThread) -> (agent: String, sid: String)? {
        if case .session(let a, let s) = mode { return (a, s) }
        if let h = t.holder, let s = t.sessions[h] { return (h, s) }
        if let p = t.participants.last(where: { t.sessions[$0] != nil }), let s = t.sessions[p] { return (p, s) }
        return nil
    }

    var watching: Bool { if case .session = mode { return true }; return false }

    @ToolbarContentBuilder func toolbar(_ t: TeamThread, _ b: TeamBoard) -> some ToolbarContent {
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

    @ViewBuilder func moreMenu(_ t: TeamThread, _ b: TeamBoard) -> some View {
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

    struct EarlierConversation: Identifiable {
        let agent: String
        let number: Int
        let sessionId: String
        var id: String { sessionId }
    }

    // MARK: Baton strip

    func orderedParticipants(_ t: TeamThread) -> [String] {
        var list = t.participants.filter { $0 != t.holder }
        if let h = t.holder { list.append(h) }
        return list
    }

    func batonStrip(_ t: TeamThread, _ b: TeamBoard) -> some View {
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

    func batonChip(_ p: String, _ t: TeamThread, _ b: TeamBoard) -> some View {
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
}
#endif
