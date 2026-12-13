import SwiftUI

// Brand color auras and the live "Orbit" topology canvas for the Mac Team board.
// Every agent gets a restrained signature tint (Claude terracotta, Antigravity Gemini blue-violet, Codex emerald-teal),
// and active/pending/hovered thread flows draw glowing Bézier arcs between the agent nodes.

enum AgentAura {
    static func color(for agent: String) -> Color {
        switch agent {
        case "claude": Color(red: 0.87, green: 0.49, blue: 0.34)
        case "codex": Color(red: 0.19, green: 0.75, blue: 0.59)
        case "agy": Color(red: 0.46, green: 0.58, blue: 0.99)
        default: Theme.accent
        }
    }

    static func secondary(for agent: String) -> Color {
        switch agent {
        case "claude": Color(red: 0.95, green: 0.67, blue: 0.45)
        case "codex": Color(red: 0.42, green: 0.88, blue: 0.78)
        case "agy": Color(red: 0.69, green: 0.44, blue: 0.99)
        default: Theme.accent.opacity(0.7)
        }
    }

    static func gradient(for agent: String) -> LinearGradient {
        LinearGradient(colors: [color(for: agent), secondary(for: agent)], startPoint: .leading, endPoint: .trailing)
    }
}

/// One directed link visualized on the Orbit topology stage.
struct OrbitLink: Identifiable, Hashable {
    enum Style: Hashable {
        /// Active handoff note being written right now (bright animated energy stream).
        case handingOff
        /// Pending user approval to hand over (amber pulsing arc).
        case approval
        /// Next hop scheduled when the current turn ends, or hover preview of a quick hand-over button.
        case nextHop
        /// Recent relay (from -> holder) or historical path of the focused thread.
        case activeRelay
    }

    let id: String
    let from: String
    let to: String
    let style: Style
    let label: String?
    let emphasized: Bool
}

/// Top instrument stage showing all agents as glowing orbital nodes connected by live relay arcs.
/// Supports dragging thread cards onto any node to hand over, clicking a node to filter tasks, and
/// live path previews when hovering cards or quick hand-over buttons below.
struct TeamOrbitStage: View {
    let board: TeamBoard
    let focusedThread: TeamThread?
    /// Preview link when the user hovers a quick hand-over target button on a card (from -> to).
    let previewLink: (from: String, to: String)?
    @Binding var filterAgent: String?
    @Binding var targetedAgent: String?
    var onDropThread: (String, String) -> Void
    var onNewThread: (String) -> Void
    var onNewSchedule: (String) -> Void
    var onEditRole: (TeamMember) -> Void
    var onOpenSchedules: () -> Void
    var popoverBinding: (String) -> Binding<TeamHandover?>
    var popoverContent: (TeamMember, TeamHandover) -> AnyView
    var rolePopoverBinding: (String) -> Binding<Bool>
    var rolePopoverContent: (TeamMember) -> AnyView

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var links: [OrbitLink] {
        var result: [OrbitLink] = []
        var seen = Set<String>()

        // 1. Hover preview from a card's quick hand-over button takes highest visual priority
        if let p = previewLink, p.from != p.to {
            let key = "preview:\(p.from)>\(p.to)"
            seen.insert(key)
            result.append(OrbitLink(id: key, from: p.from, to: p.to, style: .nextHop, label: String(localized: "Hand Over"), emphasized: true))
        }

        // 2. Real board flows across open threads
        for t in board.open {
            let isFocused = focusedThread?.id == t.id

            if case .writing(let from, _)? = t.handoff, let to = t.holder, from != to {
                let key = "handoff:\(from)>\(to)"
                if seen.insert(key).inserted {
                    result.append(OrbitLink(id: key, from: from, to: to, style: .handingOff, label: String(localized: "Handing Off…"), emphasized: true))
                }
            } else if let a = t.approval, a.from != a.to {
                let key = "approval:\(a.from)>\(a.to)"
                if seen.insert(key).inserted {
                    result.append(OrbitLink(id: key, from: a.from, to: a.to, style: .approval, label: String(localized: "Approve"), emphasized: isFocused || focusedThread == nil))
                }
            } else if case .handOver(let to)? = t.next, let from = t.holder, from != to {
                let key = "next:\(from)>\(to)"
                if seen.insert(key).inserted {
                    result.append(OrbitLink(id: key, from: from, to: to, style: .nextHop, label: t.ref ?? String(localized: "Next"), emphasized: isFocused || focusedThread == nil))
                }
            }

            if let from = t.from, let to = t.holder, from != to {
                let key = "relay:\(from)>\(to)"
                if seen.insert(key).inserted {
                    let lbl: String? = isFocused ? (t.round > 1 ? "↻ R\(t.round)" : t.ref) : nil
                    result.append(OrbitLink(id: key, from: from, to: to, style: .activeRelay, label: lbl, emphasized: isFocused))
                }
            }
        }
        return result
    }

    private func shouldAnimateArcs(_ currentLinks: [OrbitLink]) -> Bool {
        guard !reduceMotion, !currentLinks.isEmpty else { return false }
        if previewLink != nil { return true }
        return currentLinks.contains { $0.style == .handingOff || $0.style == .nextHop || $0.style == .approval || $0.emphasized }
    }

    var body: some View {
        let currentLinks = links
        let members = board.members
        let activeWorking = board.open.filter(\.running).count

        VStack(alignment: .leading, spacing: 10) {
            // Subtle instrument header inside the Orbit deck
            HStack(spacing: 8) {
                HStack(spacing: 5) {
                    Circle()
                        .fill(activeWorking > 0 ? Theme.running : Theme.textTertiary.opacity(0.6))
                        .frame(width: 6, height: 6)
                    Text("Team Orbit")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(Theme.textSecondary)
                }
                if let f = filterAgent {
                    Button {
                        withAnimation(Motion.quick) { filterAgent = nil }
                    } label: {
                        HStack(spacing: 4) {
                            Text("Filtered: \(board.name(f))")
                            Image(systemName: "xmark.circle.fill")
                        }
                        .font(.caption2.weight(.medium))
                        .foregroundStyle(AgentAura.color(for: f))
                        .padding(.horizontal, 7).padding(.vertical, 2)
                        .background(AgentAura.color(for: f).opacity(0.14), in: .capsule)
                    }
                    .buttonStyle(.plain)
                    .transition(Motion.pop)
                }
                Spacer()
                Text(activeWorking > 0
                     ? String(localized: "\(activeWorking) active · Drag a card onto any node to hand over")
                     : String(localized: "Drag a card onto any node to hand over · Click a node to filter"))
                    .font(.caption2)
                    .foregroundStyle(Theme.textTertiary)
                    .lineLimit(1)
            }
            .padding(.horizontal, 4)

            // Interactive Topology Canvas + Agent Nodes
            ZStack {
                OrbitArcsLayer(
                    members: members,
                    links: currentLinks,
                    animate: shouldAnimateArcs(currentLinks)
                )

                HStack(spacing: 14) {
                    ForEach(members) { m in
                        let items = board.lane(m.id)
                        let isSelected = filterAgent == m.id
                        let isHot = targetedAgent == m.id
                        let isFocusedHolder = focusedThread?.holder == m.id
                        let isFocusedParticipant = focusedThread != nil && !isFocusedHolder && (focusedThread?.participants.contains(m.id) == true)
                        let isPreviewTarget = previewLink?.to == m.id || focusedThread?.next == .handOver(to: m.id) || focusedThread?.approval?.to == m.id

                        TeamOrbitNode(
                            member: m,
                            board: board,
                            threadCount: items.count,
                            runningCount: items.filter(\.running).count,
                            isSelected: isSelected,
                            isHot: isHot,
                            isFocusedHolder: isFocusedHolder,
                            isFocusedParticipant: isFocusedParticipant,
                            isIncomingTarget: isPreviewTarget,
                            onTap: {
                                withAnimation(Motion.quick) {
                                    filterAgent = (filterAgent == m.id) ? nil : m.id
                                }
                            },
                            onNewThread: { onNewThread(m.id) },
                            onNewSchedule: { onNewSchedule(m.id) },
                            onEditRole: { onEditRole(m) },
                            onOpenSchedules: onOpenSchedules
                        )
                        .dropDestination(for: String.self) { ids, _ in
                            guard let id = ids.first, let t = board.thread(id), t.holder != m.id, t.handoff == nil else { return false }
                            onDropThread(id, m.id)
                            return true
                        } isTargeted: { inside in
                            withAnimation(Motion.quick) {
                                if inside { targetedAgent = m.id } else if targetedAgent == m.id { targetedAgent = nil }
                            }
                        }
                        .popover(item: popoverBinding(m.id), arrowEdge: .bottom) { h in
                            popoverContent(m, h)
                        }
                        .popover(isPresented: rolePopoverBinding(m.id), arrowEdge: .bottom) {
                            rolePopoverContent(m)
                        }
                    }
                }
                .padding(.top, 24)
                .padding(.bottom, 6)
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 14)
        .background {
            ZStack {
                RoundedRectangle(cornerRadius: 20, style: .continuous)
                    .fill(Theme.bgRaised.opacity(0.62))
                // Subtle ambient glow from currently working agents
                LinearGradient(
                    colors: [
                        ambientGlowColor.opacity(0.11),
                        Color.clear
                    ],
                    startPoint: .top,
                    endPoint: .bottom
                )
                .clipShape(RoundedRectangle(cornerRadius: 20, style: .continuous))
            }
        }
        .overlay {
            RoundedRectangle(cornerRadius: 20, style: .continuous)
                .strokeBorder(Theme.hairline)
        }
    }

    private var ambientGlowColor: Color {
        if let f = filterAgent { return AgentAura.color(for: f) }
        if let p = previewLink { return AgentAura.color(for: p.to) }
        if let h = focusedThread?.holder { return AgentAura.color(for: h) }
        if let running = board.open.first(where: \.running)?.holder { return AgentAura.color(for: running) }
        return Theme.accent
    }
}
