import SwiftUI

struct MacNewSessionAgentPod: View {
    enum Liveness { case ready, starting, offline }

    let id: String
    let name: String
    let liveness: Liveness
    let remote: Bool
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
                        Text(verbatim: name)
                            .font(.callout.weight(.semibold))
                            .foregroundStyle(Theme.textPrimary)
                            .lineLimit(1)
                            .minimumScaleFactor(0.9)
                        if remote {
                            Image(systemName: "server.rack")
                                .font(.system(size: 10))
                                .foregroundStyle(Theme.textTertiary)
                                .help(Text("\(name) runs on another computer"))
                        }
                    }
                    HStack(spacing: 4) {
                        Circle()
                            .fill(tint)
                            .frame(width: 5.5, height: 5.5)
                        status
                            .foregroundStyle(liveness == .offline ? Theme.textTertiary : Theme.textSecondary)
                            .lineLimit(1)
                    }
                    .font(.system(size: 11.5))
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
            Circle()
                .strokeBorder(selected ? Theme.accent.opacity(0.55) : Theme.hairline, lineWidth: 1)
            AgentIcon(agent: id, size: 17)
        }
        .frame(width: 32, height: 32)
    }

    private var tint: Color {
        switch liveness {
        case .ready: Theme.success
        case .starting: Theme.running
        case .offline: Theme.textTertiary
        }
    }

    private var status: Text {
        switch liveness {
        case .ready: Text("Ready")
        case .starting: Text("Starting")
        case .offline: Text("Offline")
        }
    }
}

/// A recent folder: its name over its short path. One click picks it, a double click starts there.
struct MacRecentFolderRow: View {
    let name: String
    let path: String
    let selected: Bool
    let busy: Bool
    let onSelect: () -> Void
    let onConfirm: () -> Void
    @State private var hovered = false

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 7, style: .continuous)
        Button(action: onSelect) {
            HStack(spacing: 9) {
                Image(systemName: selected ? "checkmark.circle.fill" : "folder")
                    .font(.system(size: 13))
                    .foregroundStyle(selected ? Theme.accent : Theme.textSecondary)
                    .frame(width: 16)
                VStack(alignment: .leading, spacing: 1.5) {
                    Text(verbatim: name)
                        .font(.system(size: 13, weight: selected ? .semibold : .medium))
                        .foregroundStyle(Theme.textPrimary)
                        .lineLimit(1)
                    Text(verbatim: path)
                        .font(.system(size: 11.5))
                        .foregroundStyle(Theme.textTertiary)
                        .lineLimit(1)
                        .truncationMode(.head)
                }
                Spacer(minLength: 8)
                if busy {
                    ProgressView().controlSize(.small)
                } else if hovered || selected {
                    Image(systemName: "return")
                        .font(.system(size: 11))
                        .foregroundStyle(Theme.textTertiary)
                        .transition(.opacity)
                }
            }
            .padding(.horizontal, 9)
            .padding(.vertical, 6)
            .background(selected ? Theme.accent.opacity(0.12) : (hovered ? Theme.bgRaised.opacity(0.65) : Color.clear), in: shape)
            .contentShape(shape)
        }
        .buttonStyle(.pressable(scale: 0.98))
        .simultaneousGesture(TapGesture(count: 2).onEnded { onConfirm() })
        .onHover { hovered = $0 }
        .animation(Motion.quick, value: hovered)
        .animation(Motion.quick, value: selected)
        .help(Text(verbatim: path))
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}
