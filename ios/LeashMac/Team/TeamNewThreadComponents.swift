import SwiftUI

/// One standalone conversation row in Existing Conversation mode.
struct TeamNewThreadConversationRow: View {
    let session: SessionSummary
    let path: String
    let locked: Bool
    let selected: Bool
    let onSelect: () -> Void
    let onConfirm: () -> Void
    @State private var hovered = false

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 8, style: .continuous)
        Button(action: onSelect) {
            HStack(spacing: 8) {
                Image(systemName: locked ? "lock.fill" : selected ? "checkmark.circle.fill" : "circle")
                    .font(.callout)
                    .foregroundStyle(selected ? Theme.accent : Theme.textTertiary)
                    .frame(width: 16)
                VStack(alignment: .leading, spacing: 1) {
                    Text(verbatim: session.displayTitle)
                        .font(.callout.weight(selected ? .semibold : .regular))
                        .foregroundStyle(Theme.textPrimary)
                        .lineLimit(1)
                    Text(verbatim: path)
                        .font(.caption2)
                        .foregroundStyle(Theme.textTertiary)
                        .lineLimit(1)
                        .truncationMode(.head)
                }
                Spacer(minLength: 8)
                if session.running {
                    Circle()
                        .fill(Theme.running)
                        .frame(width: 5.5, height: 5.5)
                        .accessibilityLabel(Text("Working"))
                }
                if let updated = session.updatedAt {
                    Text(updated, format: .relative(presentation: .named))
                        .font(.caption2)
                        .foregroundStyle(Theme.textTertiary)
                        .lineLimit(1)
                }
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 5)
            .background(selected ? Theme.accent.opacity(0.12) : (hovered && !locked ? Theme.bgRaised.opacity(0.65) : Color.clear), in: shape)
            .contentShape(shape)
        }
        .buttonStyle(.pressable(scale: 0.98))
        .disabled(locked)
        .opacity(locked ? 0.55 : 1)
        .simultaneousGesture(TapGesture(count: 2).onEnded { if !locked { onConfirm() } })
        .onHover { hovered = $0 }
        .animation(Motion.quick, value: hovered)
        .animation(Motion.quick, value: selected)
        .help(locked ? Text("Open in another app right now") : Text(verbatim: session.displayTitle))
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}

/// One agent to give the thread to: icon, name, live state and role.
struct TeamNewThreadAgentPod: View {
    let member: TeamMember
    let presence: TeamPresence
    let role: String
    let selected: Bool
    let action: () -> Void
    @State private var hovered = false

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: Theme.Radius.row, style: .continuous)
        Button(action: action) {
            HStack(spacing: 9) {
                core
                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 4) {
                        Text(verbatim: member.name)
                            .font(.callout.weight(.semibold))
                            .foregroundStyle(Theme.textPrimary)
                            .lineLimit(1)
                            .minimumScaleFactor(0.9)
                        if member.isRemote {
                            Image(systemName: "server.rack")
                                .font(.caption2)
                                .foregroundStyle(Theme.textTertiary)
                                .help(Text("\(member.name) runs on another computer"))
                        }
                    }
                    HStack(spacing: 4) {
                        Circle()
                            .fill(tint)
                            .frame(width: 5.5, height: 5.5)
                        status
                            .foregroundStyle(tint)
                            .lineLimit(1)
                            .layoutPriority(1)
                        if !role.isEmpty {
                            Text(verbatim: "· " + role)
                                .foregroundStyle(Theme.textTertiary)
                                .lineLimit(1)
                        }
                    }
                    .font(.caption2)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 9)
            .background {
                if selected {
                    shape.fill(Theme.bgRaised)
                        .overlay { shape.fill(Theme.accent.opacity(0.08)) }
                } else {
                    shape.fill(Theme.bgRaised.opacity(hovered ? 0.9 : 0.6))
                }
            }
            .overlay(alignment: .topTrailing) {
                if selected {
                    Image(systemName: "checkmark.circle.fill")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(Theme.accent)
                        .padding(6)
                        .transition(.opacity)
                }
            }
            .overlay { shape.strokeBorder(selected ? Theme.accent.opacity(0.75) : Theme.hairline, lineWidth: selected ? 1.5 : 1) }
            .contentShape(shape)
        }
        .buttonStyle(.pressable(scale: 0.98))
        .onHover { hovered = $0 }
        .animation(Motion.quick, value: selected)
        .animation(Motion.quick, value: hovered)
        .accessibilityAddTraits(selected ? [.isButton, .isSelected] : [.isButton])
    }

    private var core: some View {
        ZStack {
            Circle()
                .fill(Theme.bgSunken)
                .frame(width: 32, height: 32)
            Circle()
                .strokeBorder(selected ? Theme.accent.opacity(0.55) : Theme.hairline, lineWidth: 1)
                .frame(width: 32, height: 32)
            AgentIcon(agent: member.id, size: 17)
        }
        .frame(width: 32, height: 32)
    }

    private var tint: Color {
        switch presence {
        case .working: Theme.running
        case .waitingForYou: Theme.attention
        case .offline: Theme.textTertiary
        case .idle, .nextRun: Theme.textSecondary
        }
    }

    private var status: Text {
        switch presence {
        case .working: Text("Working")
        case .idle: Text("Idle")
        case .waitingForYou: Text("Waiting")
        case .nextRun(let d): Text("Next \(d.formatted(date: .omitted, time: .shortened))")
        case .offline: Text("Offline")
        }
    }
}
