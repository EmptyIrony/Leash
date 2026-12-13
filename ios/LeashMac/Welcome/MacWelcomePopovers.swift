import SwiftUI

// MARK: - Aggregated 3-Agent Model & Effort Popover

struct MacAggregatedModelPopover: View {
    @Environment(AppModel.self) private var model
    @Binding var selectedAgent: String
    @Binding var selectedModelValue: String
    @Binding var selectedModelName: String
    @Binding var selectedEffort: String?
    let onPicked: () -> Void

    private var catalog: MacModelCatalog { .shared }
    private var agentOrder: [String] {
        if model.agents.isEmpty { return ["agy", "claude", "codex"] }
        return model.agents.map(\.id)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            // Top effort strip for currently selected agent (if supported)
            let efforts = catalog.efforts(for: selectedAgent)
            if !efforts.isEmpty {
                HStack(spacing: 8) {
                    Text("思考深度")
                        .font(.system(size: 11.5, weight: .semibold))
                        .foregroundStyle(Theme.textSecondary)
                    Spacer()
                    HStack(spacing: 3) {
                        ForEach(efforts) { e in
                            let on = (selectedEffort ?? efforts.first?.value) == e.value
                            Button {
                                withAnimation(Motion.quick) { selectedEffort = e.value }
                            } label: {
                                Text(verbatim: EffortNames.name(e.value, fallback: e.name))
                                    .font(.system(size: 11, weight: on ? .semibold : .medium))
                                    .foregroundStyle(on ? .white : Theme.textSecondary)
                                    .padding(.horizontal, 8)
                                    .frame(height: 22)
                                    .background(on ? AgentAura.color(for: selectedAgent) : Theme.macSunkenBg, in: Capsule())
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 10)
                Divider().overlay(Theme.hairline)
            }

            // Aggregated models grouped by Agent (Antigravity / Claude Code / Codex)
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    ForEach(agentOrder, id: \.self) { agentId in
                        let info = model.agent(agentId)
                        let ready = model.isReady(agentId)
                        let aura = AgentAura.color(for: agentId)
                        let models = catalog.models(for: agentId, orchestratorEnabled: info?.orchestrator)
                        let tightQuota = model.quotas[agentId]?.mostConstrained?.minFraction

                        VStack(alignment: .leading, spacing: 5) {
                            HStack(spacing: 7) {
                                AgentIcon(agent: agentId, size: 14)
                                Text(verbatim: model.agentLabel(agentId))
                                    .font(.system(size: 12, weight: .semibold))
                                    .foregroundStyle(Theme.textPrimary)
                                Circle()
                                    .fill(ready ? Theme.success : Theme.textTertiary.opacity(0.45))
                                    .frame(width: 6, height: 6)
                                Spacer()
                                if let f = tightQuota {
                                    Text(verbatim: "\(Int((f * 100).rounded()))%")
                                        .font(.system(size: 10.5, weight: .medium).monospacedDigit())
                                        .foregroundStyle(f < 0.4 ? quotaTint(f) : Theme.textTertiary)
                                }
                                if let orch = info?.orchestrator {
                                    Toggle("Orchestrator", isOn: Binding(
                                        get: { orch },
                                        set: { model.setOrchestrator($0, agent: agentId) }
                                    ))
                                    .toggleStyle(.switch)
                                    .controlSize(.mini)
                                    .font(.system(size: 10.5))
                                    .foregroundStyle(Theme.textSecondary)
                                }
                            }
                            .padding(.horizontal, 4)

                            ForEach(models) { choice in
                                let picked = selectedAgent == agentId && selectedModelValue == choice.value
                                let prov: Provider = agentId == "claude" ? .anthropic : (agentId == "codex" ? .openai : Provider.of(choice.value))
                                Button {
                                    selectedAgent = agentId
                                    selectedModelValue = choice.value
                                    selectedModelName = choice.name
                                    let nextEfforts = catalog.efforts(for: agentId)
                                    if let cur = selectedEffort, !nextEfforts.contains(where: { $0.value == cur }) {
                                        selectedEffort = catalog.profiles[agentId]?.defaultEffort ?? nextEfforts.first?.value
                                    }
                                    onPicked()
                                } label: {
                                    HStack(spacing: 8) {
                                        ProviderIcon(provider: prov, size: 14)
                                        VStack(alignment: .leading, spacing: 1) {
                                            Text(verbatim: ModelEffortPopover.conciseModelName(choice.name))
                                                .font(.system(size: 12.5, weight: picked ? .semibold : .medium))
                                                .foregroundStyle(ready ? Theme.textPrimary : Theme.textTertiary)
                                                .lineLimit(1)
                                            if let desc = choice.description, !desc.isEmpty {
                                                Text(verbatim: desc)
                                                    .font(.system(size: 10.5))
                                                    .foregroundStyle(Theme.textTertiary)
                                                    .lineLimit(1)
                                            }
                                        }
                                        Spacer(minLength: 4)
                                        if picked {
                                            Image(systemName: "checkmark")
                                                .font(.system(size: 11, weight: .bold))
                                                .foregroundStyle(aura)
                                        }
                                    }
                                    .padding(.horizontal, 8)
                                    .padding(.vertical, 6)
                                    .background(picked ? aura.opacity(0.11) : Color.clear, in: RoundedRectangle(cornerRadius: 7, style: .continuous))
                                    .macHover(cornerRadius: 7)
                                    .contentShape(Rectangle())
                                }
                                .buttonStyle(.plain)
                                .opacity(ready ? 1 : 0.55)
                            }
                        }
                    }
                }
                .padding(12)
            }
            .frame(height: 370)
        }
        .frame(width: 340)
    }
}

// MARK: - Unified Workspace Picker Popover (with transparent Claude Code container mapping)

struct MacWorkspacePopover: View {
    @Environment(AppModel.self) private var model
    let selectedAgent: String
    @Binding var selectedCanonical: String
    let onChooseMacFolder: () -> Void
    let onBrowseRemote: () -> Void
    let onPicked: () -> Void

    @State private var search = ""

    private var isCC: Bool { MacWorkspaceMapper.isContainerizedCC(selectedAgent, in: model) }

    private var workspaces: [MacWorkspaceMapper.CanonicalWorkspace] {
        var list = MacWorkspaceMapper.unifiedRecentWorkspaces(in: model)
        if !list.contains(where: \.isGeneral) {
            list.append(MacWorkspaceMapper.CanonicalWorkspace(canonicalPath: "~", title: String(localized: "General"), isGeneral: true))
        }
        let q = search.trimmingCharacters(in: .whitespaces)
        guard !q.isEmpty else { return list }
        return list.filter { $0.title.localizedCaseInsensitiveContains(q) || $0.canonicalPath.localizedCaseInsensitiveContains(q) }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 6) {
                Image(systemName: "magnifyingglass").font(.system(size: 11.5)).foregroundStyle(Theme.textTertiary)
                TextField("搜索项目目录…", text: $search)
                    .textFieldStyle(.plain)
                    .font(.system(size: 12.5))
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 10)

            Divider().overlay(Theme.hairline)

            if isCC {
                HStack(spacing: 6) {
                    Image(systemName: "shippingbox.fill")
                        .font(.system(size: 10.5))
                        .foregroundStyle(AgentAura.color(for: "claude"))
                    Text("Claude Code 自动映射：~/workspace → /config/workspace")
                        .font(.system(size: 10.5))
                        .foregroundStyle(Theme.textSecondary)
                        .lineLimit(1)
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 6)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(AgentAura.color(for: "claude").opacity(0.08))
                Divider().overlay(Theme.hairline)
            }

            ScrollView {
                LazyVStack(spacing: 2) {
                    ForEach(workspaces) { ws in
                        let picked = ws.canonicalPath == selectedCanonical
                        let resolution = MacWorkspaceMapper.resolve(ws.canonicalPath, for: selectedAgent, in: model)
                        let unmounted: Bool = { if case .unmountedInCC = resolution { return true }; return false }()
                        let containerNote: String? = { if case .mapped(_, let c) = resolution { return c }; return nil }()

                        Button {
                            selectedCanonical = ws.canonicalPath
                            onPicked()
                        } label: {
                            HStack(spacing: 8) {
                                Image(systemName: ws.isGeneral ? "tray.fill" : "folder.fill")
                                    .font(.system(size: 12.5))
                                    .foregroundStyle(unmounted ? Theme.attention : (picked ? Theme.accent : Theme.textSecondary))
                                VStack(alignment: .leading, spacing: 1) {
                                    Text(verbatim: ws.title)
                                        .font(.system(size: 12.5, weight: picked ? .semibold : .medium))
                                        .foregroundStyle(unmounted ? Theme.textSecondary : Theme.textPrimary)
                                        .lineLimit(1)
                                    if let containerNote {
                                        Text(verbatim: "\(ws.canonicalPath) → \(containerNote)")
                                            .font(.system(size: 10, design: .monospaced))
                                            .foregroundStyle(Theme.textTertiary)
                                            .lineLimit(1)
                                            .truncationMode(.middle)
                                    } else if unmounted {
                                        Text("CC 容器未挂载此目录")
                                            .font(.system(size: 10))
                                            .foregroundStyle(Theme.attention)
                                    } else {
                                        Text(verbatim: ws.canonicalPath)
                                            .font(.system(size: 10.5))
                                            .foregroundStyle(Theme.textTertiary)
                                            .lineLimit(1)
                                            .truncationMode(.middle)
                                    }
                                }
                                Spacer(minLength: 4)
                                if picked {
                                    Image(systemName: "checkmark")
                                        .font(.system(size: 11, weight: .bold))
                                        .foregroundStyle(Theme.accent)
                                }
                            }
                            .padding(.horizontal, 8)
                            .padding(.vertical, 6)
                            .background(picked ? Theme.macSelectedBg : Color.clear, in: RoundedRectangle(cornerRadius: 7, style: .continuous))
                            .macHover(cornerRadius: 7)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(8)
            }
            .frame(height: 250)

            Divider().overlay(Theme.hairline)

            HStack(spacing: 8) {
                Button(action: onChooseMacFolder) {
                    Label("本机选择…", systemImage: "folder.badge.plus")
                        .font(.system(size: 11.5, weight: .medium))
                }
                .buttonStyle(.bordered)
                .controlSize(.small)

                Spacer()

                Button(action: onBrowseRemote) {
                    Label("浏览主机…", systemImage: "server.rack")
                        .font(.system(size: 11.5, weight: .medium))
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
                .disabled(!model.isReady(selectedAgent))
            }
            .padding(10)
        }
        .frame(width: 340)
    }
}
