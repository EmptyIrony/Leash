import SwiftUI

// MARK: - Changes & Activity Tab (Zero duplication — strictly session artifacts: Diffs, Plan, Subagents, compact turn metrics)

struct MacInspectorChangesTab: View {
    let store: ChatStore
    let isWide: Bool
    let onInspectChanges: (TurnChanges) -> Void
    let onOpenFiles: () -> Void
    var onCommitChanges: ((TurnChanges) -> Void)?

    private var allTurnChanges: [TurnChanges] {
        store.displayItems().compactMap {
            if case .changes(let c) = $0 { return c }
            return nil
        }
    }

    private var latestStats: TurnStats? {
        for e in store.entries.reversed() {
            if case .stats(let s) = e { return s }
        }
        return nil
    }

    private var activePlan: PlanItem? {
        for e in store.entries.reversed() {
            if case .plan(let p) = e, !p.entries.isEmpty { return p }
        }
        return nil
    }

    var body: some View {
        let hasArtifacts = !allTurnChanges.isEmpty || activePlan != nil || !store.runningSubagents.isEmpty
        if !hasArtifacts && latestStats == nil {
            ContentUnavailableView {
                Label("暂无改动", systemImage: "plus.forwardslash.minus")
            } description: {
                Text("本轮代码改动、执行计划与子任务会直接汇集在这里。")
            } actions: {
                if store.cwd != nil {
                    Button("浏览项目文件", action: onOpenFiles)
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                }
            }
        } else {
            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    if let stats = latestStats {
                        compactTelemetryBar(stats)
                    }

                    if isWide && !allTurnChanges.isEmpty && (activePlan != nil || !store.runningSubagents.isEmpty) {
                        HStack(alignment: .top, spacing: 12) {
                            changesCard.frame(maxWidth: .infinity)
                            VStack(alignment: .leading, spacing: 12) {
                                if let plan = activePlan { planCard(plan) }
                                if !store.runningSubagents.isEmpty { subagentsCard }
                            }
                            .frame(maxWidth: .infinity)
                        }
                    } else {
                        if !allTurnChanges.isEmpty { changesCard }
                        if let plan = activePlan { planCard(plan) }
                        if !store.runningSubagents.isEmpty { subagentsCard }
                    }
                }
                .padding(12)
            }
            .scrollEdgeEffectStyle(.soft, for: [.top, .bottom])
        }
    }

    private func compactTelemetryBar(_ s: TurnStats) -> some View {
        HStack(spacing: 12) {
            if let tps = s.tokensPerSecond {
                metricInline(label: "速率", value: String(format: "%.0f tok/s", tps), tint: Theme.accent)
            }
            if let ttft = s.ttftMs {
                metricInline(label: "首字", value: ttft >= 1000 ? String(format: "%.1fs", Double(ttft) / 1000) : "\(ttft)ms", tint: Theme.textPrimary)
            }
            if let out = s.outputTokens {
                metricInline(label: "输出", value: compactNumber(out), tint: Theme.textPrimary)
            }
            if let ms = s.durationMs {
                metricInline(label: "耗时", value: ms >= 1000 ? String(format: "%.1fs", Double(ms) / 1000) : "\(ms)ms", tint: Theme.textSecondary)
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 11)
        .padding(.vertical, 7)
        .background(Theme.macSunkenBg, in: RoundedRectangle(cornerRadius: 9, style: .continuous))
        .overlay { RoundedRectangle(cornerRadius: 9, style: .continuous).strokeBorder(Theme.macSunkenBorder) }
    }

    private func metricInline(label: String, value: String, tint: Color) -> some View {
        HStack(spacing: 4) {
            Text(verbatim: label)
                .font(.system(size: 11))
                .foregroundStyle(Theme.textTertiary)
            Text(verbatim: value)
                .font(.system(size: 11.5, weight: .semibold).monospacedDigit())
                .foregroundStyle(tint)
        }
    }

    private func planCard(_ plan: PlanItem) -> some View {
        let doneCount = plan.entries.filter { $0.status == "completed" }.count
        return VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("执行计划")
                    .font(Theme.MacFont.sidebarSection)
                    .foregroundStyle(Theme.textSecondary)
                Spacer()
                Text("\(doneCount)/\(plan.entries.count)")
                    .font(.system(size: 11, weight: .semibold).monospacedDigit())
                    .foregroundStyle(Theme.accent)
            }
            VStack(alignment: .leading, spacing: 6) {
                ForEach(plan.entries) { entry in
                    HStack(alignment: .top, spacing: 7) {
                        Image(systemName: entry.status == "completed" ? "checkmark.circle.fill" : (entry.status == "in_progress" ? "circle.dashed.inset.filled" : "circle"))
                            .font(.system(size: 12))
                            .foregroundStyle(entry.status == "completed" ? Theme.success : (entry.status == "in_progress" ? Theme.accent : Theme.textTertiary))
                            .padding(.top, 1)
                        Text(verbatim: entry.content)
                            .font(.system(size: 12))
                            .foregroundStyle(entry.status == "completed" ? Theme.textTertiary : Theme.textPrimary)
                            .strikethrough(entry.status == "completed")
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
            }
            .padding(10)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Theme.macSunkenBg, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
            .overlay { RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(Theme.macSunkenBorder) }
        }
    }

    private var changesCard: some View {
        let latest = allTurnChanges.last!
        return VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                Text("已改动 \(latest.files.count) 个文件")
                    .font(Theme.MacFont.sidebarSection)
                    .foregroundStyle(Theme.textSecondary)
                ChangeCounts(adds: latest.adds, dels: latest.dels)
                Spacer()
                if latest.canCommit, let onCommitChanges {
                    Button("Commit") { onCommitChanges(latest) }
                        .buttonStyle(.bordered)
                        .controlSize(.mini)
                }
                Button("查看 Diff") { onInspectChanges(latest) }
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(Theme.accent)
                    .buttonStyle(.plain)
            }

            VStack(spacing: 2) {
                ForEach(latest.files.prefix(12)) { f in
                    let rel = f.relative(to: store.cwd)
                    Button { onInspectChanges(latest) } label: {
                        HStack(spacing: 8) {
                            Image(systemName: f.deleted ? "trash" : (f.created ? "doc.badge.plus" : "doc.text"))
                                .font(.system(size: 11.5))
                                .foregroundStyle(f.deleted ? Theme.danger : (f.created ? Theme.success : Theme.textSecondary))
                            Text(verbatim: (rel as NSString).lastPathComponent)
                                .font(.system(size: 12, weight: .medium))
                                .foregroundStyle(Theme.textPrimary)
                                .lineLimit(1)
                            Spacer(minLength: 4)
                            if f.adds + f.dels > 0 { ChangeCounts(adds: f.adds, dels: f.dels) }
                        }
                        .padding(.horizontal, 9)
                        .padding(.vertical, 5.5)
                        .macHover(cornerRadius: 7)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(6)
            .background(Theme.macSunkenBg, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
            .overlay { RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(Theme.macSunkenBorder) }
        }
    }

    private var subagentsCard: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("子 Agent 运行中")
                .font(Theme.MacFont.sidebarSection)
                .foregroundStyle(Theme.textSecondary)
            ForEach(store.runningSubagents) { sub in
                HStack(spacing: 8) {
                    MacLiveEqualizer(tint: Theme.accent, height: 11)
                    VStack(alignment: .leading, spacing: 1) {
                        Text(verbatim: sub.displayTitle)
                            .font(.system(size: 12, weight: .semibold))
                            .foregroundStyle(Theme.textPrimary)
                            .lineLimit(1)
                        Text(verbatim: sub.secondaryLine)
                            .font(.system(size: 11))
                            .foregroundStyle(Theme.textSecondary)
                            .lineLimit(1)
                    }
                    Spacer()
                }
                .padding(10)
                .background(Theme.macSunkenBg, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                .overlay { RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(Theme.accent.opacity(0.28)) }
            }
        }
    }
}
