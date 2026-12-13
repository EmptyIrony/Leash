#if os(iOS)
import SwiftUI

// The iPhone Team board's building blocks: a thread's card and its pieces (relay chain, live line, auto dots, flag),
// and what waits for you (a permission prompt, a hand-over held for approval, a thread whose holder stopped, an
// unassigned thread). Phone-first: full-width vertical cards, 44 pt targets, no hover. Agent tints are accents only.

// MARK: - Shared pieces

/// An agent's state as a short word and a tint (pulse strip, pickers).
enum IOSTeamPresence {
    static func tint(_ p: TeamPresence) -> Color {
        switch p {
        case .working: Theme.running
        case .waitingForYou: Theme.attention
        case .offline: Theme.textTertiary
        default: Theme.textSecondary
        }
    }

    static func ring(_ p: TeamPresence) -> Color {
        switch p {
        case .working: Theme.running
        case .waitingForYou: Theme.attention
        default: Theme.hairline
        }
    }

    static func text(_ p: TeamPresence) -> Text {
        switch p {
        case .working: Text("Working")
        case .idle: Text("Idle")
        case .waitingForYou: Text("Waiting")
        case .nextRun(let d): Text("Next \(d.formatted(date: .omitted, time: .shortened))")
        case .offline: Text("Offline")
        }
    }

    static func word(_ p: TeamPresence) -> String {
        switch p {
        case .working: String(localized: "Working")
        case .idle, .nextRun: String(localized: "Idle")
        case .waitingForYou: String(localized: "Waiting")
        case .offline: String(localized: "Offline")
        }
    }
}

/// How a thread travels: past participants → the holder (name and live dot) → what comes next; the review round.
struct IOSTeamRelayChain: View {
    let thread: TeamThread
    let board: TeamBoard
    var compact = false

    private var trail: [String] {
        var list = thread.participants.filter { $0 != thread.holder }
        if let h = thread.holder { list.append(h) }
        return list
    }

    var body: some View {
        HStack(spacing: 4) {
            ForEach(Array(trail.enumerated()), id: \.offset) { idx, agent in
                let isHolder = agent == thread.holder
                if idx > 0 {
                    Image(systemName: "arrow.right")
                        .font(.caption2.weight(.semibold))
                        .imageScale(.small)
                        .foregroundStyle(Theme.textTertiary)
                }
                HStack(spacing: 4) {
                    AgentIcon(agent: agent, size: isHolder ? 14 : 12)
                    if isHolder && !compact {
                        Text(verbatim: board.name(agent))
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(Theme.textPrimary)
                            .lineLimit(1)
                        if thread.running && thread.handoff == nil {
                            Circle().fill(Theme.running).frame(width: 6, height: 6)
                        } else if thread.waiting || thread.approval != nil {
                            Circle().fill(Theme.attention).frame(width: 6, height: 6)
                        }
                    }
                }
                .padding(.horizontal, isHolder && !compact ? 8 : 4)
                .padding(.vertical, 3)
                .background {
                    if isHolder {
                        Capsule().fill(Theme.agentTint(for: agent).opacity(0.14))
                    } else {
                        Capsule().fill(Theme.bgSunken)
                    }
                }
                .overlay {
                    if isHolder { Capsule().strokeBorder(Theme.agentTint(for: agent).opacity(0.45), lineWidth: 0.75) }
                }
                .opacity(isHolder ? 1 : 0.7)
            }

            if let a = thread.approval {
                Image(systemName: "arrow.right").font(.caption2.weight(.bold)).imageScale(.small).foregroundStyle(Theme.attention)
                HStack(spacing: 3) {
                    AgentIcon(agent: a.to, size: 12)
                    Image(systemName: "hand.raised.fill").font(.caption2).imageScale(.small).foregroundStyle(Theme.attention)
                }
                .padding(.horizontal, 5).padding(.vertical, 3)
                .background(Theme.attention.opacity(0.14), in: .capsule)
            } else if case .handOver(let to)? = thread.next {
                Image(systemName: "arrow.right").font(.caption2.weight(.semibold)).imageScale(.small).foregroundStyle(Theme.accent)
                AgentIcon(agent: to, size: 12)
                    .padding(.horizontal, 5).padding(.vertical, 3)
                    .overlay { Capsule().strokeBorder(Theme.accent.opacity(0.7), style: StrokeStyle(lineWidth: 1, dash: [3, 2])) }
            } else if thread.next == .finish {
                Image(systemName: "arrow.right").font(.caption2.weight(.semibold)).imageScale(.small).foregroundStyle(Theme.textTertiary)
                Image(systemName: "checkmark.circle.fill").font(.caption).foregroundStyle(Theme.success)
            }

            if !compact {
                Spacer(minLength: 4)
                if thread.round > 1 {
                    Text("↻ R\(thread.round)")
                        .font(.caption2.weight(.semibold))
                        .monospacedDigit()
                        .foregroundStyle(thread.round >= 3 ? Theme.attention : Theme.textSecondary)
                        .padding(.horizontal, 6).padding(.vertical, 2)
                        .background((thread.round >= 3 ? Theme.attention : Theme.textTertiary).opacity(0.14), in: .capsule)
                        .accessibilityLabel(Text("Review round \(thread.round)"))
                }
            }
        }
        .accessibilityElement(children: .combine)
    }
}

/// Automatic hand-overs used out of the board's limit (●●○○○○ 2/6).
struct IOSTeamAutoDots: View {
    let used: Int
    let limit: Int

    var body: some View {
        let slots = min(limit, 8)
        let warn = used >= max(1, limit - 1)
        HStack(spacing: 2.5) {
            ForEach(0..<slots, id: \.self) { i in
                Circle()
                    .fill(i < used ? (warn ? Theme.attention : Theme.accent) : Theme.textTertiary.opacity(0.3))
                    .frame(width: 5, height: 5)
            }
            Text("\(used)/\(limit)")
                .font(.caption2)
                .monospacedDigit()
                .foregroundStyle(warn ? Theme.attention : Theme.textTertiary)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text("\(used) of \(limit) automatic hand-overs in a row before asking for approval"))
    }
}

struct IOSTeamFlagBadge: View {
    let flag: TeamFlag
    var body: some View {
        Group {
            switch flag {
            case .looping: Text("Looping")
            case .stalled: Text("Stalled")
            }
        }
        .font(.caption2.weight(.semibold))
        .foregroundStyle(Theme.attention)
        .padding(.horizontal, 7).padding(.vertical, 2)
        .background(Theme.attention.opacity(0.12), in: .capsule)
    }
}

/// What a running holder is doing right now, read from its conversation's live steps (watched while on screen).
struct IOSTeamCardLiveLine: View {
    let sessionID: String?
    let agent: String
    let fallback: String

    @Environment(AppModel.self) private var model
    @State private var followed: ChatStore?

    var body: some View {
        let store = sessionID.flatMap { model.existingStore($0) }
        let live = store.flatMap(IOSTeamLive.line)
        let started = sessionID.flatMap { model.turnStarts[$0] } ?? store?.turnStartedAt
        HStack(spacing: 6) {
            Text(verbatim: "❯")
                .font(Theme.mono.weight(.bold))
                .foregroundStyle(Theme.agentTint(for: agent))
            Text(verbatim: live ?? fallback)
                .font(Theme.mono)
                .foregroundStyle(Theme.codeInk)
                .lineLimit(1)
                .truncationMode(.middle)
                .shimmer()
            Spacer(minLength: 4)
            if let started {
                Text(started, style: .timer)
                    .font(Theme.monoSmall)
                    .monospacedDigit()
                    .foregroundStyle(Theme.textTertiary)
            } else {
                ActivitySpinner(size: 12, color: Theme.agentTint(for: agent))
            }
        }
        .task(id: sessionID) { await IOSTeamLive.follow(sessionID, agent: agent, model: model, followed: $followed) }
        .onDisappear { IOSTeamLive.stop(model: model, followed: $followed) }
    }
}

/// Following a holder's conversation from the board or a thread: attach it and watch it while it is on screen.
@MainActor
enum IOSTeamLive {
    static func follow(_ sessionID: String?, agent: String, model: AppModel, followed: Binding<ChatStore?>) async {
        stop(model: model, followed: followed)
        guard let sid = sessionID, !TeamModel.shared.isSample else { return }
        let s = model.store(for: sid)
        if !s.attached, s.entries.isEmpty, !model.sessions.contains(where: { $0.id == sid }) { s.agent = agent }
        followed.wrappedValue = s
        model.watch(s)
        if !s.attached { await model.attach(s) }
    }

    static func stop(model: AppModel, followed: Binding<ChatStore?>) {
        if let f = followed.wrappedValue { model.unwatch(f); followed.wrappedValue = nil }
    }

    /// The current action of the turn still going, or the last thing it said along the way.
    static func line(_ s: ChatStore) -> String? {
        guard s.running else { return nil }
        for item in s.displayItems().reversed() {
            switch item {
            case .segment(let seg):
                if let line = seg.liveLine { return line }
            case .answer(let m):
                let line = m.text.split(whereSeparator: \.isNewline).last { !$0.trimmingCharacters(in: .whitespaces).isEmpty }
                if let line { return String(line).trimmingCharacters(in: .whitespaces) }
            case .thought(let m):
                let source = (ThoughtTranslator.shared.enabled ? m.translatedText : nil) ?? m.text
                let line = source.split(whereSeparator: \.isNewline).last { !$0.trimmingCharacters(in: .whitespaces).isEmpty }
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

extension View {
    /// A Team card's surface: raised, continuous corners, a hairline (or an attention edge).
    func iosTeamCard(radius: CGFloat = Theme.Radius.card, attention: Bool = false) -> some View {
        let shape = RoundedRectangle(cornerRadius: radius, style: .continuous)
        return self
            .background(Theme.bgRaised, in: shape)
            .clipShape(shape)
            .overlay { shape.strokeBorder(attention ? Theme.attention.opacity(0.45) : Theme.hairline, lineWidth: 1).allowsHitTesting(false) }
            .contentShape(shape)
    }

    /// Docked above a thread's composer: a Liquid Glass tray, with an optional edge.
    func iosTeamDockedTray(tint: Color = .clear, border: Color? = nil) -> some View {
        let shape = RoundedRectangle(cornerRadius: Theme.Radius.tray, style: .continuous)
        return self
            .glassEffect(.regular.tint(tint), in: .rect(cornerRadius: Theme.Radius.tray))
            .overlay {
                if let border { shape.strokeBorder(border, lineWidth: 1).allowsHitTesting(false) }
            }
    }

    /// A small glyph button's 44 pt hit area without growing the line it sits on (as ChatView's composer ×).
    func iosTeamHitArea() -> some View {
        padding(12).contentShape(Rectangle()).padding(-12)
    }
}

// MARK: - Thread card

/// One open thread on the board: its holder's tint on top, title, relay chain, what is happening now, and a footer
/// with how long it is held, the automatic hand-overs used and a one-tap Hand Over. Tapping it opens the thread;
/// the list adds swipes and a context menu.
struct IOSTeamThreadCard: View {
    let thread: TeamThread
    let board: TeamBoard
    /// A failure of an action taken from the board on this thread (a refused Mark as Done, a hand-over stop).
    var actionError: String? = nil
    var handOver: (_ to: String?) -> Void
    var stopHandOver: () -> Void
    var dismissError: () -> Void = {}

    private var t: TeamThread { thread }

    var body: some View {
        let flag = t.flag(now: Date())
        let attention = t.approval != nil || t.waiting || flag != nil
        let others = board.members.filter { $0.id != t.holder }
        VStack(alignment: .leading, spacing: 0) {
            Rectangle()
                .fill(t.holder.map { Theme.agentTint(for: $0) } ?? Theme.attention)
                .opacity(t.holder == nil ? 0.9 : (t.running || t.handoff != nil ? 0.9 : 0.45))
                .frame(height: 2.5)

            VStack(alignment: .leading, spacing: 10) {
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    if let ref = t.ref {
                        Text(verbatim: ref)
                            .font(.caption.weight(.semibold))
                            .monospacedDigit()
                            .foregroundStyle(t.holder.map { Theme.agentTint(for: $0) } ?? Theme.textSecondary)
                            .padding(.horizontal, 6).padding(.vertical, 1)
                            .background((t.holder.map { Theme.agentTint(for: $0) } ?? Theme.textTertiary).opacity(0.14), in: .capsule)
                    }
                    if t.scheduled {
                        Image(systemName: "clock")
                            .font(.caption)
                            .foregroundStyle(Theme.textTertiary)
                            .accessibilityLabel(Text("Started by a schedule"))
                    }
                    Text(verbatim: t.title)
                        .font(.body.weight(.semibold))
                        .foregroundStyle(Theme.textPrimary)
                        .lineLimit(2)
                    Spacer(minLength: 4)
                    if let flag { IOSTeamFlagBadge(flag: flag) }
                }

                IOSTeamRelayChain(thread: t, board: board)

                stepLine

                if let error = actionError ?? (t.handoff == nil ? t.error : nil) {
                    HStack(alignment: .firstTextBaseline, spacing: 6) {
                        Label(error, systemImage: "exclamationmark.triangle.fill")
                            .font(.footnote)
                            .foregroundStyle(Theme.danger)
                            .lineLimit(3)
                            .frame(maxWidth: .infinity, alignment: .leading)
                        if actionError != nil {
                            Button(action: dismissError) {
                                Image(systemName: "xmark").font(.caption2.weight(.bold)).foregroundStyle(Theme.textSecondary)
                                    .frame(width: 20, height: 20)
                                    .iosTeamHitArea()
                            }
                            .buttonStyle(.pressable)
                            .accessibilityLabel("Dismiss")
                        }
                    }
                    .transition(Motion.reveal)
                }

                footer(others: others)
            }
            .padding(14)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .iosTeamCard(attention: attention)
        .animation(Motion.layout, value: t.handoff)
        .animation(Motion.layout, value: actionError)
    }

    @ViewBuilder private var stepLine: some View {
        if case .writing(let from, _)? = t.handoff {
            HStack(spacing: 6) {
                Image(systemName: "doc.text.fill").font(.caption).foregroundStyle(Theme.agentTint(for: from))
                Text("Writing handoff note (\(board.name(from)))…")
                    .font(Theme.mono)
                    .foregroundStyle(Theme.textPrimary)
                    .lineLimit(1)
                    .shimmer()
                Spacer(minLength: 4)
                Button("Stop", action: stopHandOver)
                    .font(.footnote.weight(.semibold))
                    .foregroundStyle(Theme.danger)
                    .frame(minWidth: 44, minHeight: 32)
                    .contentShape(Rectangle())
                    .buttonStyle(.pressable)
            }
            .padding(.leading, 10).padding(.trailing, 4).padding(.vertical, 4)
            .background(Theme.codeBg, in: RoundedRectangle(cornerRadius: Theme.Radius.inset, style: .continuous))
        } else if let a = t.approval {
            Label("Hand-over to \(board.name(a.to)) awaits approval", systemImage: "hand.raised.fill")
                .font(.footnote.weight(.medium))
                .foregroundStyle(Theme.attention)
                .padding(.horizontal, 10).padding(.vertical, 8)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(Theme.attention.opacity(0.09), in: RoundedRectangle(cornerRadius: Theme.Radius.inset, style: .continuous))
        } else if t.running, let holder = t.holder {
            IOSTeamCardLiveLine(sessionID: t.sessions[holder], agent: holder, fallback: t.step.isEmpty ? String(localized: "Working…") : t.step)
                .padding(.horizontal, 10).padding(.vertical, 8)
                .background(Theme.codeBg, in: RoundedRectangle(cornerRadius: Theme.Radius.inset, style: .continuous))
        } else if case .handOver(let to)? = t.next {
            Label("Hands to \(board.name(to)) when this turn ends", systemImage: "arrow.turn.down.right")
                .font(.subheadline)
                .foregroundStyle(Theme.textSecondary)
        } else if t.next == .finish {
            Label("Finishes when this turn ends", systemImage: "checkmark.circle")
                .font(.subheadline)
                .foregroundStyle(Theme.textSecondary)
        } else if t.step.isEmpty {
            Text("Waiting for you")
                .font(.subheadline)
                .foregroundStyle(Theme.textSecondary)
        } else {
            Text(verbatim: t.step)
                .font(.subheadline)
                .foregroundStyle(Theme.textSecondary)
                .lineLimit(2)
        }
    }

    private func footer(others: [TeamMember]) -> some View {
        HStack(spacing: 8) {
            if let home = t.borrowedFrom, t.handoff == nil {
                Button { handOver(home) } label: {
                    Label("Return to \(board.name(home))", systemImage: "arrow.uturn.backward")
                        .font(.caption.weight(.medium))
                        .foregroundStyle(Theme.accent)
                        .lineLimit(1)
                        .frame(minHeight: 30)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.pressable)
                Text(verbatim: "·").foregroundStyle(Theme.textTertiary)
            }
            TimelineView(.periodic(from: .now, by: 30)) { tl in
                Text("held \(heldText(t.heldSince, now: tl.date))")
                    .monospacedDigit()
                    .foregroundStyle(Theme.textTertiary)
                    .lineLimit(1)
            }
            if t.auto > 0 && board.autoLimit > 0 {
                IOSTeamAutoDots(used: t.auto, limit: board.autoLimit)
            }
            Spacer(minLength: 4)
            if !others.isEmpty && t.handoff == nil {
                Button { handOver(nil) } label: {
                    Label("Hand Over", systemImage: "arrow.triangle.swap")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(Theme.accent)
                        .lineLimit(1)
                        .padding(.horizontal, 10)
                        .frame(minHeight: 30)
                        .background(Theme.accent.opacity(0.12), in: .capsule)
                        .padding(.vertical, 7)
                        .contentShape(Rectangle())
                        .padding(.vertical, -7)
                }
                .buttonStyle(.pressable)
            }
        }
        .font(.caption)
    }
}

// MARK: - Needs You cards

/// A permission prompt (Allow / Deny in place) or a question an agent is stopped on (opened where it is asked).
struct IOSTeamPromptCard: View {
    let prompt: TeamPrompt
    let board: TeamBoard
    /// Opens its thread, or its conversation when it is not in one.
    var open: () -> Void
    var docked = false

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Button(action: open) {
                HStack(alignment: .top, spacing: 10) {
                    AgentIcon(agent: prompt.agent, size: 18)
                        .frame(width: 32, height: 32)
                        .background(Theme.bgSunken, in: .circle)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(verbatim: board.name(prompt.agent))
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(Theme.textPrimary)
                        HStack(spacing: 4) {
                            if let t = board.thread(prompt.thread) { Text(verbatim: t.label + " ·") }
                            else if let c = prompt.conversation { Text(verbatim: c + " ·") }
                            TimelineView(.periodic(from: .now, by: 30)) { tl in Text("Waiting \(heldText(prompt.since, now: tl.date))") }
                        }
                        .font(.caption)
                        .foregroundStyle(Theme.textSecondary)
                        .lineLimit(1)
                    }
                    Spacer(minLength: 4)
                    Image(systemName: "chevron.right").font(.caption.weight(.semibold)).foregroundStyle(Theme.textTertiary)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.pressable(scale: 0.98))

            Text(verbatim: prompt.text)
                .font(.subheadline)
                .foregroundStyle(Theme.textPrimary)
                .lineLimit(3)
                .padding(.horizontal, 10).padding(.vertical, 8)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(Theme.bgSunken, in: RoundedRectangle(cornerRadius: Theme.Radius.inset, style: .continuous))

            // side by side when they fit, stacked (prominent first) at large text sizes, as PendingCard
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 8) { buttons(prominentFirst: false) }
                VStack(spacing: 8) { buttons(prominentFirst: true) }
            }
            .controlSize(.large)
        }
        .padding(14)
        .modifier(IOSTeamAttentionSurface(docked: docked))
    }

    @ViewBuilder private func buttons(prominentFirst: Bool) -> some View {
        if prompt.isPermission {
            if prominentFirst { allow }
            Button { Haptics.impact(.soft); TeamModel.shared.answer(prompt.id, allow: false) } label: {
                Text("Deny").lineLimit(1).frame(maxWidth: .infinity)
            }
            .buttonStyle(.glass)
            if !prominentFirst { allow }
        } else {
            Button(action: open) { Text("Open").bold().lineLimit(1).frame(maxWidth: .infinity) }
                .buttonStyle(.glassProminent)
        }
    }

    private var allow: some View {
        Button { Haptics.impact(.medium); TeamModel.shared.answer(prompt.id, allow: true) } label: {
            Text("Allow").bold().lineLimit(1).frame(maxWidth: .infinity)
        }
        .buttonStyle(.glassProminent)
    }
}

/// Something waiting for you: a raised card with an attention edge on the board; docked in a thread, a glass tray.
struct IOSTeamAttentionSurface: ViewModifier {
    var docked: Bool
    func body(content: Content) -> some View {
        if docked {
            content.iosTeamDockedTray(border: Theme.attention.opacity(0.45))
        } else {
            content.iosTeamCard(attention: true)
        }
    }
}

/// A remote-folder prompt hoisted out of a List row (IOSTeamHomeView) so List recycling never dismisses its sheet.
struct IOSTeamApprovalFolderRequest: Identifiable, Hashable {
    let threadID: String
    let member: TeamMember
    let overrideTarget: String?
    var id: String { threadID + "|" + member.id }
}

/// A hand-over an agent asked for that waits for you: Approve (to the agent it named), Keep (the agent that asked
/// keeps it and waits for you), or hand it to someone else. The handoff note can be read first. An agent on another
/// computer whose folder is not known yet asks for it in a sheet.
struct IOSTeamApprovalCard: View {
    let thread: TeamThread
    let board: TeamBoard
    var openThread: (() -> Void)? = nil
    var docked = false
    /// When presented inside a List row, the parent hosts the remote-folder sheet so row recycling cannot drop it.
    var requestRemoteFolder: ((IOSTeamApprovalFolderRequest) -> Void)? = nil

    @State private var busy = false
    @State private var error: String?
    @State private var showNote = false
    @State private var folderFor: TeamMember?
    private var team: TeamModel { .shared }

    var body: some View {
        if let a = thread.approval {
            VStack(alignment: .leading, spacing: 10) {
                HStack(alignment: .top, spacing: 10) {
                    HStack(spacing: 4) {
                        AgentIcon(agent: a.from, size: 18)
                        Image(systemName: "arrow.right").font(.caption2.weight(.bold)).foregroundStyle(Theme.attention)
                        AgentIcon(agent: a.to, size: 18)
                    }
                    .padding(.top, 2)
                    VStack(alignment: .leading, spacing: 2) {
                        Group {
                            if let openThread {
                                Button(action: openThread) {
                                    Text(verbatim: thread.label).font(.subheadline.weight(.semibold)).foregroundStyle(Theme.textPrimary)
                                        .lineLimit(2).multilineTextAlignment(.leading)
                                }
                                .buttonStyle(.pressable(scale: 0.98))
                            } else {
                                Text(verbatim: thread.label).font(.subheadline.weight(.semibold)).lineLimit(2)
                            }
                        }
                        reason(a)
                            .font(.caption)
                            .foregroundStyle(Theme.textSecondary)
                            .lineLimit(2)
                    }
                    Spacer(minLength: 0)
                }
                if !a.question.isEmpty {
                    Text(verbatim: a.question)
                        .font(.subheadline)
                        .foregroundStyle(Theme.textSecondary)
                        .lineLimit(3)
                }
                if !a.note.isEmpty {
                    DisclosureGroup(isExpanded: $showNote) {
                        ScrollView {
                            MarkdownView(text: a.note)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .padding(10)
                        }
                        .frame(maxHeight: 240)
                        .background(Theme.bgSunken, in: RoundedRectangle(cornerRadius: Theme.Radius.inset, style: .continuous))
                        .messageMenu(a.note, markdown: true)
                        .transition(Motion.reveal)
                    } label: {
                        Text("Handoff Note").font(.footnote.weight(.medium)).foregroundStyle(Theme.textSecondary)
                    }
                    .tint(Theme.textSecondary)
                }
                if let error {
                    Label(error, systemImage: "exclamationmark.triangle.fill")
                        .font(.footnote)
                        .foregroundStyle(Theme.danger)
                        .transition(Motion.reveal)
                }
                // side by side when they fit, stacked (prominent first) at large text sizes, as PendingCard
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 8) {
                        keepButton
                        approveButton(a)
                        otherMenu(a)
                    }
                    VStack(spacing: 8) {
                        approveButton(a)
                        HStack(spacing: 8) {
                            keepButton
                            otherMenu(a)
                        }
                    }
                }
                .controlSize(.large)
                .disabled(busy)
            }
            .padding(14)
            .modifier(IOSTeamAttentionSurface(docked: docked))
            .animation(Motion.layout, value: error)
            .animation(Motion.disclose, value: showNote)
            .sheet(item: $folderFor) { m in
                IOSTeamRemoteFolderSheet(member: m, confirmTitle: "Approve") { folder in
                    let other = m.id == thread.approval?.to ? nil : m.id
                    try await team.approve(thread.id, to: other, folder: folder)
                }
            }
        }
    }

    private func reason(_ a: TeamApproval) -> Text {
        switch a.reason {
        case .limit: board.autoLimit == 0 ? Text("You approve every automatic hand-over") : Text("\(board.autoLimit) automatic hand-overs in a row")
        case .offline: Text("\(board.name(a.to)) is not running")
        case .folder: Text("First hand-over to \(board.name(a.to))’s computer: Approve asks for the folder there once")
        }
    }

    private var keepButton: some View {
        Button { run { try await team.decline(thread.id) } } label: {
            Text("Keep").lineLimit(1).frame(maxWidth: .infinity)
        }
        .buttonStyle(.glass)
    }

    private func approveButton(_ a: TeamApproval) -> some View {
        Button { approve(a.to) } label: {
            HStack(spacing: 6) {
                if busy { ProgressView().controlSize(.small).tint(.white) }
                Text("Approve").bold().lineLimit(1)
            }
            .frame(maxWidth: .infinity)
        }
        .buttonStyle(.glassProminent)
    }

    @ViewBuilder private func otherMenu(_ a: TeamApproval) -> some View {
        let others = board.members.filter { $0.id != a.to }
        if !others.isEmpty {
            Menu {
                ForEach(others) { m in
                    Button("Hand to \(m.name) Instead") { approve(m.id) }
                }
            } label: {
                Image(systemName: "ellipsis")
                    .frame(width: 22, height: 22)
            }
            .buttonStyle(.glass)
            .accessibilityLabel("More")
        }
    }

    private func approve(_ agent: String) {
        let other = agent == thread.approval?.to ? nil : agent
        run {
            do {
                try await team.approve(thread.id, to: other)
                Haptics.success()
            } catch let e as BridgeError where e.code == BridgeError.needsFolder {
                if let member = board.member(agent) {
                    if let requestRemoteFolder {
                        requestRemoteFolder(IOSTeamApprovalFolderRequest(threadID: thread.id, member: member, overrideTarget: other))
                    } else {
                        folderFor = member
                    }
                }
            }
        }
    }

    private func run(_ work: @escaping () async throws -> Void) {
        guard !busy else { return }
        busy = true
        error = nil
        Task {
            defer { busy = false }
            do { try await work() } catch { self.error = error.localizedDescription; Haptics.error() }
        }
    }
}

/// A thread whose holder stopped while nobody drives it (it moved on its own, or a schedule started it).
struct IOSTeamStoppedCard: View {
    let thread: TeamThread
    let board: TeamBoard
    var open: () -> Void

    var body: some View {
        HStack(spacing: 12) {
            if let h = thread.holder {
                AgentIcon(agent: h, size: 18)
                    .frame(width: 32, height: 32)
                    .background(Theme.bgSunken, in: .circle)
            }
            VStack(alignment: .leading, spacing: 2) {
                Text(verbatim: thread.label).font(.subheadline.weight(.semibold)).foregroundStyle(Theme.textPrimary).lineLimit(2)
                Text("\(board.name(thread.holder)) stopped and waits for you")
                    .font(.caption).foregroundStyle(Theme.textSecondary).lineLimit(2)
            }
            Spacer(minLength: 8)
            Button("Inspect", action: open)
                .buttonStyle(.glassProminent)
                .controlSize(.small)
                .frame(minHeight: 44)
        }
        .padding(12)
        .iosTeamCard(attention: true)
        .onTapGesture(perform: open)
    }
}

/// A thread nobody holds yet: give it to the agent its flow suggests, or pick one.
struct IOSTeamUnassignedCard: View {
    let thread: TeamThread
    let board: TeamBoard
    var open: () -> Void
    var assign: (_ to: String?) -> Void

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: "tray")
                .font(.body)
                .foregroundStyle(Theme.textSecondary)
                .frame(width: 32, height: 32)
                .background(Theme.bgSunken, in: .circle)
            VStack(alignment: .leading, spacing: 2) {
                Text(verbatim: thread.label).font(.subheadline.weight(.semibold)).foregroundStyle(Theme.textPrimary).lineLimit(2)
                Group {
                    if let u = thread.usual { Text("Unassigned · suggested \(board.name(u))") } else { Text("Unassigned") }
                }
                .font(.caption).foregroundStyle(Theme.textSecondary).lineLimit(1)
            }
            Spacer(minLength: 8)
            Group {
                if let u = thread.usual {
                    Button("Give to \(board.name(u))") { assign(u) }
                } else {
                    Button("Assign") { assign(nil) }
                }
            }
            .buttonStyle(.glassProminent)
            .controlSize(.small)
            .frame(minHeight: 44)
        }
        .padding(12)
        .iosTeamCard(attention: true)
        .onTapGesture(perform: open)
    }
}
// MARK: - Standalone conversation ↔ Team

/// Above a conversation that is one agent's part of a Team thread: the thread, its relay, and Open in Team. Its own
/// view, so a streaming conversation does not re-read the board on every change.
struct IOSChatTeamStrip: View {
    let sessionId: String
    var openThread: ((String) -> Void)?
    @Environment(AppModel.self) private var model

    var body: some View {
        let b = TeamModel.shared.board
        let threadId = model.sessions.first { $0.id == sessionId }?.threadId
        if let openThread, let t = b.thread(forSession: sessionId) ?? threadId.flatMap({ b.thread($0) }) {
            Button { openThread(t.id) } label: {
                HStack(spacing: 8) {
                    Image(systemName: "person.3.fill").font(.footnote).foregroundStyle(Theme.accent)
                    Text(verbatim: t.label).font(.footnote.weight(.semibold)).foregroundStyle(Theme.textPrimary).lineLimit(1)
                    IOSTeamRelayChain(thread: t, board: b, compact: true).fixedSize()
                    Spacer(minLength: 4)
                    Text("Open in Team").font(.footnote.weight(.semibold)).foregroundStyle(Theme.accent).lineLimit(1)
                    Image(systemName: "chevron.right").font(.caption.weight(.semibold)).foregroundStyle(Theme.textTertiary)
                }
                .padding(.horizontal, 16).frame(minHeight: 44)
                .contentShape(Capsule())
            }
            .buttonStyle(.plain)
            .glassEffect(.regular.interactive(), in: .capsule)
            .padding(.horizontal, 16).padding(.bottom, 4)
            .transition(Motion.banner)
        }
    }
}

/// The conversation menu's "Hand Over to Team…": a standalone conversation becomes a thread handed to another agent.
struct IOSChatTeamMenuItem: View {
    let sessionId: String
    let agent: String
    let title: String
    var escalate: (IOSTeamHandoverMode) -> Void
    @Environment(AppModel.self) private var model

    var body: some View {
        let team = TeamModel.shared
        let b = team.board
        let inThread = b.thread(forSession: sessionId) != nil || model.sessions.first { $0.id == sessionId }?.threadId != nil
        if (model.teamSupported || team.forcesSample) && !inThread && b.members.contains(where: { $0.id != agent }) {
            Divider()
            Button { escalate(.escalate(sessionId: sessionId, fromAgent: agent, title: title, to: nil)) } label: {
                Label("Hand Over to Team…", systemImage: "arrow.triangle.swap")
            }
        }
    }
}
#endif
