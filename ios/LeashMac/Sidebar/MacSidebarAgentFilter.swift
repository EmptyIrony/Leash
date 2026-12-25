import SwiftUI

/// Narrows the folders below to one agent: "All" and the agents' icons beside the section's name, or a menu where they
/// do not fit.
struct MacSidebarAgentFilter: View {
    let agents: [AgentInfo]
    /// nil: every agent.
    let active: String?
    let onPick: (String?) -> Void
    @Namespace private var fill

    var body: some View {
        ViewThatFits(in: .horizontal) {
            strip
            menu
        }
        .padding(.trailing, -6)
    }

    private var strip: some View {
        HStack(spacing: 1) {
            cell(nil, name: Text("All Agents")) {
                Text("All")
                    .font(.system(size: 11.5, weight: active == nil ? .semibold : .medium))
                    .foregroundStyle(active == nil ? Theme.textPrimary : Theme.textSecondary)
                    .padding(.horizontal, 5)
            }
            ForEach(agents) { agent in
                cell(agent.id, name: Text(verbatim: agent.label)) {
                    AgentIcon(agent: agent.id, size: 14)
                        .opacity(active == nil || active == agent.id ? 1 : 0.55)
                        .saturation(agent.isReady ? 1 : 0)
                }
            }
        }
        .fixedSize()
        .animation(Motion.quick, value: active)
        .accessibilityElement(children: .contain)
        .accessibilityLabel(Text("Filter by Agent"))
    }

    private func cell(_ id: String?, name: Text, @ViewBuilder label: () -> some View) -> some View {
        let shape = RoundedRectangle(cornerRadius: 7, style: .continuous)
        return Button { onPick(id) } label: {
            label()
                .frame(minWidth: 26, minHeight: 22)
                .background {
                    if active == id {
                        shape.fill(Theme.macSelectedBg)
                            .matchedGeometryEffect(id: "sidebar.filter", in: fill)
                    }
                }
                .contentShape(shape)
        }
        .buttonStyle(.plain)
        .help(name)
        .accessibilityLabel(name)
        .accessibilityAddTraits(active == id ? .isSelected : [])
    }

    private var menu: some View {
        let current = agents.first { $0.id == active }
        return Menu {
            Picker("Filter by Agent", selection: Binding(get: { active }, set: onPick)) {
                Text("All Agents").tag(String?.none)
                ForEach(agents) { Text(verbatim: $0.label).tag(String?.some($0.id)) }
            }
            .pickerStyle(.inline)
            .labelsHidden()
        } label: {
            HStack(spacing: 4) {
                if let current { AgentIcon(agent: current.id, size: 14) } else { Text("All").font(.system(size: 11.5, weight: .medium)) }
                Image(systemName: "chevron.up.chevron.down").font(.system(size: 8.5, weight: .semibold))
            }
            .foregroundStyle(Theme.textSecondary)
            .padding(.horizontal, 5)
            .frame(height: 22)
            .contentShape(Rectangle())
        }
        .menuStyle(.button)
        .buttonStyle(.plain)
        .menuIndicator(.hidden)
        .fixedSize()
        .help(Text("Filter by Agent"))
        .accessibilityLabel(Text("Filter by Agent"))
    }
}
