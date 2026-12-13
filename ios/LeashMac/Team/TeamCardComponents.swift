import SwiftUI

// MARK: - Relay Chain, Live Telemetry & Auto Dots

/// Visualizes how a thread travels between agents: past participants → current holder (with live dot) ⇢ next hop.
struct TeamRelayChain: View {
    let thread: TeamThread
    let board: TeamBoard
    var compact = false

    /// Ordered trail ending at the current holder (if any).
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
                        .font(.system(size: 8, weight: .semibold))
                        .foregroundStyle(Theme.textTertiary)
                }
                HStack(spacing: 4) {
                    AgentIcon(agent: agent, size: isHolder ? 13 : 11)
                    if isHolder && !compact {
                        Text(verbatim: board.name(agent))
                            .font(.caption2.weight(.semibold))
                            .foregroundStyle(Theme.textPrimary)
                            .lineLimit(1)
                        if thread.running && thread.handoff == nil {
                            Circle().fill(Theme.running).frame(width: 5, height: 5)
                        } else if thread.waiting || thread.approval != nil {
                            Circle().fill(Theme.attention).frame(width: 5, height: 5)
                        }
                    }
                }
                .padding(.horizontal, isHolder ? 7 : 3)
                .padding(.vertical, 2.5)
                .background {
                    if isHolder {
                        Capsule().fill(AgentAura.color(for: agent).opacity(0.16))
                    } else {
                        Capsule().fill(Theme.bgSunken.opacity(0.75))
                    }
                }
                .overlay {
                    if isHolder {
                        Capsule().strokeBorder(AgentAura.color(for: agent).opacity(0.45), lineWidth: 0.75)
                    }
                }
                .opacity(isHolder ? 1 : 0.68)
                .help(Text(isHolder ? "\(board.name(agent)) (holding)" : "\(board.name(agent)) (participated)"))
            }

            if let a = thread.approval {
                Image(systemName: "arrow.right")
                    .font(.system(size: 8, weight: .bold))
                    .foregroundStyle(Theme.attention)
                HStack(spacing: 3) {
                    AgentIcon(agent: a.to, size: 11)
                    Image(systemName: "hand.raised.fill").font(.system(size: 8)).foregroundStyle(Theme.attention)
                }
                .padding(.horizontal, 5).padding(.vertical, 2)
                .background(Theme.attention.opacity(0.14), in: .capsule)
                .help(Text("Awaiting approval to hand over to \(board.name(a.to))"))
            } else if case .handOver(let to)? = thread.next {
                Image(systemName: "arrow.right")
                    .font(.system(size: 8, weight: .semibold))
                    .foregroundStyle(Theme.accent)
                AgentIcon(agent: to, size: 11)
                    .padding(.horizontal, 5).padding(.vertical, 2)
                    .overlay {
                        Capsule().strokeBorder(Theme.accent.opacity(0.7), style: StrokeStyle(lineWidth: 1, dash: [3, 2]))
                    }
                    .help(Text("Will hand over to \(board.name(to)) when this turn ends"))
            } else if thread.next == .finish {
                Image(systemName: "arrow.right")
                    .font(.system(size: 8, weight: .semibold))
                    .foregroundStyle(Theme.textTertiary)
                Image(systemName: "checkmark.circle.fill")
                    .font(.system(size: 10))
                    .foregroundStyle(Theme.success)
                    .help(Text("Will finish when this turn ends"))
            }

            Spacer(minLength: 4)

            if thread.round > 1 {
                Text("↻ R\(thread.round)")
                    .font(.caption2.weight(.semibold))
                    .monospacedDigit()
                    .foregroundStyle(thread.round >= 3 ? Theme.attention : Theme.textSecondary)
                    .padding(.horizontal, 5).padding(.vertical, 1)
                    .background((thread.round >= 3 ? Theme.attention : Theme.textTertiary).opacity(0.14), in: .capsule)
                    .help(Text("Review round \(thread.round)"))
            }
        }
    }
}

/// Tiny dot gauge showing automatic hand-overs used out of the board's limit (e.g., ●●○○○○ 2/6).
struct TeamAutoDots: View {
    let used: Int
    let limit: Int

    var body: some View {
        let slots = min(limit, 8)
        let warn = used >= max(1, limit - 1)
        HStack(spacing: 2.5) {
            ForEach(0..<slots, id: \.self) { i in
                Circle()
                    .fill(i < used ? (warn ? Theme.attention : Theme.accent) : Theme.textTertiary.opacity(0.3))
                    .frame(width: 4.5, height: 4.5)
            }
            Text("\(used)/\(limit)")
                .font(.caption2)
                .monospacedDigit()
                .foregroundStyle(warn ? Theme.attention : Theme.textTertiary)
        }
        .help(Text("\(used) of \(limit) automatic hand-overs in a row before asking for approval"))
    }
}

/// Live telemetry line on a running board card: follows the active conversation's live step and timer.
struct TeamCardLiveLine: View {
    let sessionID: String?
    let agent: String
    let fallback: String

    @Environment(AppModel.self) private var model
    @State private var followed: ChatStore?

    var body: some View {
        let store = sessionID.flatMap { model.existingStore($0) }
        let live = store.flatMap(Self.liveLine)
        let started = sessionID.flatMap { model.turnStarts[$0] } ?? store?.turnStartedAt

        let aura = AgentAura.color(for: agent)
        HStack(spacing: 6) {
            Text(verbatim: "❯")
                .font(Theme.mono.weight(.bold))
                .foregroundStyle(aura)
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
                ActivitySpinner(size: 10, color: aura)
            }
        }
        .task(id: sessionID) {
            if let f = followed { model.unwatch(f); followed = nil }
            guard let sid = sessionID else { return }
            let s = model.store(for: sid)
            if !s.attached, s.entries.isEmpty, !model.sessions.contains(where: { $0.id == sid }) { s.agent = agent }
            followed = s
            model.watch(s)
            if !s.attached { await model.attach(s) }
        }
        .onDisappear {
            if let f = followed { model.unwatch(f); followed = nil }
        }
    }

    private static func liveLine(_ s: ChatStore) -> String? {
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

/// Inline popover to set a local custom role label for an agent (e.g., "Backend & API", "Design & SFX").
struct TeamMemberRolePopover: View {
    let member: TeamMember
    var dismiss: () -> Void
    @State private var text = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 6) {
                AgentIcon(agent: member.id, size: 16)
                Text("Role for \(member.name)").font(.headline)
            }
            TextField("e.g. Backend, Review, UI & SFX", text: $text)
                .textFieldStyle(.roundedBorder)
                .onSubmit(save)
            HStack {
                if !TeamModel.shared.customRoles[member.id, default: ""].isEmpty {
                    Button("Clear") {
                        TeamModel.shared.setRole("", for: member.id)
                        dismiss()
                    }
                }
                Spacer()
                Button("Cancel", role: .cancel, action: dismiss)
                Button("Save", action: save)
                    .keyboardShortcut(.defaultAction)
                    .buttonStyle(.glassProminent)
            }
        }
        .padding(14)
        .frame(width: 280)
        .onAppear { text = TeamModel.shared.role(for: member) }
    }

    private func save() {
        TeamModel.shared.setRole(text, for: member.id)
        dismiss()
    }
}

/// A thread keeps its identity across lanes, so moving it slides it there (a cross-fade with Reduce Motion).
struct CardMotion: ViewModifier {
    let id: String
    let namespace: Namespace.ID
    let enabled: Bool
    func body(content: Content) -> some View {
        if enabled { content.matchedGeometryEffect(id: id, in: namespace) } else { content }
    }
}

/// An agent's state as a symbol and a word.
struct TeamPresenceLabel: View {
    let presence: TeamPresence

    var body: some View {
        HStack(spacing: 4) {
            Image(systemName: symbol).contentTransition(.symbolEffect(.replace))
            text.lineLimit(1)
        }
        .font(.caption.weight(.medium))
        .foregroundStyle(tint)
        .animation(Motion.quick, value: presence)
    }

    private var symbol: String {
        switch presence {
        case .working: "circle.fill"
        case .idle: "moon"
        case .waitingForYou: "hand.raised.fill"
        case .nextRun: "clock"
        case .offline: "bolt.horizontal.circle"
        }
    }

    private var tint: Color {
        switch presence {
        case .working: Theme.running
        case .waitingForYou: Theme.attention
        case .offline: Theme.textTertiary
        default: Theme.textSecondary
        }
    }

    private var text: Text {
        switch presence {
        case .working: Text("Working")
        case .idle: Text("Idle")
        case .waitingForYou: Text("Waiting")
        case .nextRun(let d): Text("Next \(d.formatted(date: .omitted, time: .shortened))")
        case .offline: Text("Offline")
        }
    }
}

struct TeamFlagBadge: View {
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
        .padding(.horizontal, 6).padding(.vertical, 1)
        .background(Theme.attention.opacity(0.12), in: .capsule)
    }
}
