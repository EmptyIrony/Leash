import SwiftUI

extension MacSidebarView {
    private var projects: ProjectsModel { .shared }

    /// The deck's first row: the landing page, with what waits over all projects.
    var projectsPill: some View {
        navPill(
            title: "Projects",
            symbol: "point.3.filled.connected.trianglepath.dotted",
            tint: Theme.accent,
            selected: MacNavigation.isProjects(navigation.selection),
            badge: projects.waitingCount > 0 ? projects.waitingCount : nil,
            height: 34
        ) {
            select(MacNavigation.projectsTag)
        }
        .contextMenu {
            Button("New Project…", systemImage: "plus") { navigation.projects.sheet = .newProject }
                .disabled(!projects.canCreate)
        }
        .id(ScrollID.projects)
    }

    /// The projects under way, those that a search finds by their name or a task's.
    var sidebarProjects: [Project] {
        let q = search.trimmed
        guard !q.isEmpty else { return projects.projects }
        return projects.projects.filter { p in
            p.name.localizedCaseInsensitiveContains(q) || p.tasks.contains { $0.title.localizedCaseInsensitiveContains(q) }
        }
    }

    @ViewBuilder var projectsSection: some View {
        let shown = sidebarProjects
        if !shown.isEmpty {
            sectionHeader(title: Text("Projects"), systemImage: "point.3.filled.connected.trianglepath.dotted", count: shown.count,
                          open: projectsExpanded || searching) {
                withAnimation(Motion.disclose) { projectsExpanded.toggle() }
            }
            if projectsExpanded || searching {
                ForEach(shown) { p in
                    let tag = MacNavigation.projectTag(p.id)
                    MacSidebarRow(selected: navigation.selection == tag, selectionNS: selectionNS, action: { select(tag) }) {
                        MacSidebarProjectRow(project: p, waiting: projects.waiting(in: p).count)
                    }
                    .contextMenu { MacProjectMenuItems(project: p, state: navigation.projects) }
                    .id(ScrollID.project(p.id))
                }
            }
        }
    }
}

/// A project in the sidebar: its colour, its name, and what waits on the user or that it is at work.
private struct MacSidebarProjectRow: View {
    let project: Project
    let waiting: Int

    var body: some View {
        HStack(spacing: 8) {
            Circle()
                .fill(project.tint.color)
                .frame(width: 8, height: 8)
                .frame(width: 14)
            Text(verbatim: project.name)
                .font(Theme.MacFont.sidebarTitle)
                .foregroundStyle(Theme.textPrimary)
                .lineLimit(1)
            Spacer(minLength: 4)
            if waiting > 0 {
                MacProjectWaitingCount(count: waiting)
                    .transition(Motion.pop)
            } else if project.counts.working > 0 || project.coordinator.running {
                MacLiveEqualizer(tint: Theme.running, height: 10)
                    .accessibilityLabel(Text("Working"))
            }
        }
        .frame(height: 18)
        .animation(Motion.quick, value: waiting)
        .accessibilityElement(children: .combine)
    }
}
