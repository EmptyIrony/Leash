import SwiftUI

extension MacQuickSwitcher {
    /// Projects, and with a query their tasks; what waits on the user comes first.
    func projectEntries(_ q: String) -> [Entry] {
        var out: [Entry] = []
        for (i, p) in ProjectsModel.shared.projects.enumerated() {
            let waits = p.counts.waiting > 0 || p.coordinator.pending > 0
            if q.isEmpty {
                if i < 4 { out.append(Entry(id: "prj:\(p.id)", kind: .project(p, nil), score: (waits ? 480 : 200) - i)) }
                continue
            }
            if let score = fuzzyScore(query: q, in: "\(p.name) project 项目 \(p.agent)") {
                out.append(Entry(id: "prj:\(p.id)", kind: .project(p, nil), score: score + (waits ? 40 : 25)))
            }
            for t in p.tasks {
                guard let score = fuzzyScore(query: q, in: t.title) else { continue }
                out.append(Entry(id: "prj:\(p.id):\(t.id)", kind: .project(p, t), score: score + (t.needsYou ? 30 : 5)))
            }
        }
        return out
    }

    func projectActions() -> [ActionItem] {
        let projects = ActionItem(
            id: "projects",
            title: String(localized: "Projects"),
            subtitle: String(localized: "One coordinator per project, its tasks and what waits on you"),
            symbol: "point.3.filled.connected.trianglepath.dotted",
            tint: Theme.accent,
            shortcut: "⌘1",
            keywords: "projects coordinator tasks 项目 大管家 任务"
        ) {
            navigation.openProjects()
        }
        guard ProjectsModel.shared.canCreate else { return [projects] }
        let new = ActionItem(
            id: "new-project",
            title: String(localized: "New Project…"),
            subtitle: String(localized: "Talk to one coordinator that hands the work to agents"),
            symbol: "plus.square.on.square",
            tint: Theme.accent,
            shortcut: "⌃⌘N",
            keywords: "new project coordinator create 新建 项目"
        ) {
            navigation.projects.sheet = .newProject
        }
        return [projects, new]
    }

    @ViewBuilder func projectRow(_ p: Project, task: ProjectTask?, selected: Bool) -> some View {
        ProjectTintTile(tint: p.tint, name: p.name, size: 24)
        VStack(alignment: .leading, spacing: 2) {
            Text(verbatim: task?.title ?? p.name)
                .font(.system(size: 13.5, weight: selected ? .semibold : .medium))
                .foregroundStyle(Theme.textPrimary)
                .lineLimit(1)
            Text(verbatim: task == nil ? ProjectsModel.shared.agentLabel(p.agent) + " · " + p.folderName : p.name)
                .font(.system(size: 11.5))
                .foregroundStyle(Theme.textTertiary)
                .lineLimit(1)
        }
        Spacer(minLength: 8)
        if let task {
            ProjectStatusPill(task: task)
        } else {
            ProjectCountChips(counts: p.counts, paused: p.wakes.held, compact: true)
        }
    }
}
