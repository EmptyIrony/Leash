#if os(iOS)
import SwiftUI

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

#endif
