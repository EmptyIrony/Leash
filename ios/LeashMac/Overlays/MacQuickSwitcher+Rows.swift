import AppKit
import SwiftUI

extension MacQuickSwitcher {
    func row(_ entry: Entry, selected: Bool) -> some View {
        HStack(spacing: 11) {
            switch entry.kind {
            case .session(let s):
                AgentIcon(agent: s.agent, size: 18)
                    .frame(width: 24, height: 24)
                    .background(Theme.bgSunken, in: RoundedRectangle(cornerRadius: 6, style: .continuous))
                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 6) {
                        Text(s.displayTitle)
                            .font(.system(size: 13.5, weight: selected ? .semibold : .medium))
                            .foregroundStyle(Theme.textPrimary)
                            .lineLimit(1)
                        if s.pendingCount > 0 {
                            Text("Needs you")
                                .font(.system(size: 10.5, weight: .semibold))
                                .foregroundStyle(Theme.attention)
                                .padding(.horizontal, 6).padding(.vertical, 1)
                                .background(Theme.attention.opacity(0.14), in: .capsule)
                        } else if s.running {
                            Text("Working")
                                .font(.system(size: 10.5, weight: .semibold))
                                .foregroundStyle(Theme.running)
                                .padding(.horizontal, 6).padding(.vertical, 1)
                                .background(Theme.running.opacity(0.14), in: .capsule)
                        }
                    }
                    Text(verbatim: "\(model.agentLabel(s.agent)) · \(model.shortPath(s.cwd, agent: s.agent))")
                        .font(.system(size: 11.5))
                        .foregroundStyle(Theme.textTertiary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                }
                Spacer(minLength: 8)
                if let d = s.updatedAt {
                    Text(d, format: .relative(presentation: .named))
                        .font(.system(size: 11))
                        .foregroundStyle(Theme.textTertiary)
                }

            case .thread(let t):
                Image(systemName: "arrow.triangle.branch")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(Theme.accent)
                    .frame(width: 24, height: 24)
                    .background(Theme.accent.opacity(0.12), in: RoundedRectangle(cornerRadius: 6, style: .continuous))
                VStack(alignment: .leading, spacing: 2) {
                    Text(verbatim: t.label)
                        .font(.system(size: 13.5, weight: selected ? .semibold : .medium))
                        .foregroundStyle(Theme.textPrimary)
                        .lineLimit(1)
                    Text("Team Thread · \(team.board.name(t.holder))")
                        .font(.system(size: 11.5))
                        .foregroundStyle(Theme.textTertiary)
                        .lineLimit(1)
                }
                Spacer(minLength: 8)
                Text("Thread")
                    .font(.system(size: 10.5, weight: .medium))
                    .foregroundStyle(Theme.accent)
                    .padding(.horizontal, 6).padding(.vertical, 2)
                    .background(Theme.accent.opacity(0.10), in: .capsule)

            case .project(let p, let task):
                projectRow(p, task: task, selected: selected)

            case .action(let act):
                Image(systemName: act.symbol)
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(act.tint)
                    .frame(width: 24, height: 24)
                    .background(act.tint.opacity(0.12), in: RoundedRectangle(cornerRadius: 6, style: .continuous))
                VStack(alignment: .leading, spacing: 2) {
                    Text(verbatim: act.title)
                        .font(.system(size: 13.5, weight: selected ? .semibold : .medium))
                        .foregroundStyle(Theme.textPrimary)
                        .lineLimit(1)
                    Text(verbatim: act.subtitle)
                        .font(.system(size: 11.5))
                        .foregroundStyle(Theme.textTertiary)
                        .lineLimit(1)
                }
                Spacer(minLength: 8)
                if let sc = act.shortcut {
                    Text(verbatim: sc)
                        .font(.system(size: 11, weight: .medium, design: .monospaced))
                        .foregroundStyle(Theme.textSecondary)
                        .padding(.horizontal, 6).padding(.vertical, 2)
                        .background(Theme.bgSunken, in: RoundedRectangle(cornerRadius: 5, style: .continuous))
                        .overlay { RoundedRectangle(cornerRadius: 5, style: .continuous).strokeBorder(Theme.macHairline) }
                }
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 8)
        .background {
            if selected {
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .fill(Theme.macSelectedBg)
                    .matchedGeometryEffect(id: "switcherSelection", in: highlightNS)
            }
        }
        .contentShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
    }

    func keyHint(_ key: String, _ label: String) -> some View {
        HStack(spacing: 4) {
            Text(verbatim: key)
                .font(.system(size: 10.5, weight: .semibold, design: .monospaced))
                .foregroundStyle(Theme.textSecondary)
                .padding(.horizontal, 5).padding(.vertical, 1.5)
                .background(Theme.bgRaised, in: RoundedRectangle(cornerRadius: 4, style: .continuous))
                .overlay { RoundedRectangle(cornerRadius: 4, style: .continuous).strokeBorder(Theme.macHairline) }
            Text(verbatim: label)
                .font(.system(size: 11))
                .foregroundStyle(Theme.textTertiary)
        }
    }

    func move(_ delta: Int, count: Int) {
        guard count > 0 else { return }
        withAnimation(Motion.quick) {
            selectedIndex = (selectedIndex + delta + count) % count
        }
    }

    func executeSelected(_ items: [Entry]) {
        guard !items.isEmpty else { return }
        let idx = min(max(selectedIndex, 0), items.count - 1)
        execute(items[idx])
    }

    func execute(_ entry: Entry) {
        close()
        switch entry.kind {
        case .session(let s): navigation.openConversation(s.id)
        case .thread(let t): navigation.openThread(t.id)
        case .project(let p, let task): navigation.openProject(p.id, task: task?.id)
        case .action(let act): act.run()
        }
    }

    func close() {
        withAnimation(Motion.quick) { isPresented = false }
    }

    /// Lightweight subsequence + prefix fuzzy scorer (microseconds per item, zero regex).
    func fuzzyScore(query: String, in target: String) -> Int? {
        let lower = target.lowercased()
        if lower.hasPrefix(query) { return 300 }
        if lower.contains(query) { return 200 - min(lower.count, 100) }
        var idx = lower.startIndex
        var matched = 0
        var streak = 0
        var score = 0
        for ch in query {
            guard let found = lower[idx...].firstIndex(of: ch) else { return nil }
            if found == idx { streak += 1; score += 10 + streak * 4 } else { streak = 0; score += 4 }
            idx = lower.index(after: found)
            matched += 1
        }
        return matched > 0 ? score : nil
    }
}
