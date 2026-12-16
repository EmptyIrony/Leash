#if os(iOS)
import SwiftUI

extension SessionListView {
    @ViewBuilder var iosComposeControl: some View {
        if multiAgent && model.isConnected {
            Menu {
                Button {
                    Haptics.selection()
                    showNew = true
                } label: {
                    Label("New Conversation", systemImage: "square.and.pencil")
                }
                Button {
                    Haptics.selection()
                    showRace = true
                } label: {
                    Label("Parallel Race", systemImage: "flag.checkered")
                }
            } label: {
                Label("New Conversation", systemImage: "square.and.pencil")
            } primaryAction: {
                Haptics.selection()
                showNew = true
            }
            .disabled(!model.agentReady)
            .accessibilityLabel("New Conversation")
        } else {
            Button { showNew = true } label: { Label("New Conversation", systemImage: "square.and.pencil") }
                .disabled(!model.agentReady)
                .accessibilityLabel("New Conversation")
        }
    }

    var iosAgentFilterChips: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                iosFilterChip(title: String(localized: "All"), id: "all", showIcon: false)
                ForEach(model.agents) { a in
                    iosFilterChip(title: a.label, id: a.id, showIcon: true)
                }
            }
            .padding(.horizontal, 4)
            .padding(.vertical, 4)
        }
    }

    func iosFilterChip(title: String, id: String, showIcon: Bool) -> some View {
        let on = filter == id
        let tint = showIcon ? Theme.agentTint(for: id) : Theme.accent
        return Button {
            guard filter != id else { return }
            Haptics.selection()
            withAnimation(Motion.quick) { filter = id }
        } label: {
            HStack(spacing: 5) {
                if showIcon { AgentIcon(agent: id, size: 13) }
                Text(verbatim: title)
                    .font(.subheadline.weight(on ? .semibold : .medium))
                    .lineLimit(1)
            }
            .foregroundStyle(on ? Theme.textPrimary : Theme.textSecondary)
            .padding(.horizontal, 12)
            .frame(minHeight: 34)
            .background(on ? tint.opacity(0.18) : Theme.bgRaised, in: Capsule())
            .overlay(Capsule().stroke(on ? tint.opacity(0.55) : Theme.hairline, lineWidth: 1))
            .contentShape(Capsule())
        }
        .buttonStyle(.pressable)
    }
}
#endif
