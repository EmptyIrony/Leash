import SwiftUI

/// The Projects window's list of projects, beside a wide workspace: rows with a search field, or a rail of marks.
struct MacProjectListColumn: View {
    let state: MacProjectsState
    let rail: Bool

    @Environment(\.projectRouter) private var router
    @State private var search = ""
    private var projects: ProjectsModel { .shared }

    private var found: [Project] {
        let q = search.trimmed
        guard !q.isEmpty else { return projects.projects }
        return projects.projects.filter { p in
            p.name.localizedCaseInsensitiveContains(q) || p.tasks.contains { $0.title.localizedCaseInsensitiveContains(q) }
        }
    }

    var body: some View {
        Group {
            if rail { railContent } else { fullContent }
        }
        .frame(maxHeight: .infinity, alignment: .top)
        .background { Theme.macSunkenBg.ignoresSafeArea() }
    }

    private var fullContent: some View {
        VStack(spacing: 0) {
            VStack(spacing: 6) {
                searchField
                MacAllProjectsRow { withAnimation(Motion.layout) { state.show(nil) } }
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 8)
            ScrollView {
                VStack(spacing: 2) {
                    ForEach(found) { p in
                        MacProjectListRow(project: p, selected: p.id == state.projectId) { router.openProject(p.id) }
                            .contextMenu { MacProjectMenuItems(project: p, state: state) }
                    }
                }
                .padding(.horizontal, 10)
                .padding(.bottom, 10)
                .animation(Motion.layout, value: found.map(\.id))
            }
            MacNewProjectRow { state.sheet = .newProject }
                .padding(10)
        }
    }

    private var searchField: some View {
        HStack(spacing: 6) {
            Image(systemName: "magnifyingglass")
                .font(.system(size: 11.5))
                .foregroundStyle(Theme.textTertiary)
            TextField("Search projects and tasks", text: $search)
                .textFieldStyle(.plain)
                .font(Theme.MacFont.trayDetail)
            if !search.isEmpty {
                Button { search = "" } label: {
                    Image(systemName: "xmark.circle.fill")
                        .font(.system(size: 11.5))
                        .foregroundStyle(Theme.textTertiary)
                }
                .buttonStyle(.plain)
                .accessibilityLabel(Text("Clear"))
            }
        }
        .padding(.horizontal, 8)
        .frame(height: 28)
        .background(Theme.bgRaised, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
        .overlay { RoundedRectangle(cornerRadius: 8, style: .continuous).strokeBorder(Theme.macHairline) }
    }

    private var railContent: some View {
        ScrollView {
            VStack(spacing: 6) {
                ForEach(projects.projects) { p in
                    MacProjectRailTile(project: p, selected: p.id == state.projectId) { router.openProject(p.id) }
                        .contextMenu { MacProjectMenuItems(project: p, state: state) }
                }
                Button { state.sheet = .newProject } label: {
                    Image(systemName: "plus")
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(Theme.textSecondary)
                        .frame(width: 40, height: 40)
                        .macHover(cornerRadius: 10)
                }
                .buttonStyle(.plain)
                .disabled(!projects.canCreate)
                .help(Text("New Project"))
                .accessibilityLabel(Text("New Project"))
            }
            .padding(.vertical, 8)
            .frame(maxWidth: .infinity)
        }
        .scrollIndicators(.hidden)
    }
}

private struct MacProjectRailTile: View {
    let project: Project
    let selected: Bool
    let open: () -> Void

    private var waiting: Bool { !ProjectsModel.shared.waiting(in: project).isEmpty }

    var body: some View {
        Button(action: open) {
            ProjectTintTile(tint: project.tint, name: project.name, size: 30)
                .overlay(alignment: .topTrailing) {
                    if waiting {
                        Circle().fill(Theme.attention)
                            .frame(width: 9, height: 9)
                            .overlay { Circle().stroke(Theme.macSunkenBg, lineWidth: 1.5) }
                            .offset(x: 3, y: -3)
                            .transition(Motion.pop)
                    }
                }
                .frame(width: 40, height: 40)
                .macHover(cornerRadius: 10, active: selected)
        }
        .buttonStyle(.plain)
        .animation(Motion.quick, value: waiting)
        .help(Text(verbatim: project.name))
        .accessibilityLabel(Text(verbatim: project.name))
        .accessibilityValue(waiting ? Text("Waiting on You") : Text(verbatim: ""))
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}

struct MacProjectListRow: View {
    let project: Project
    let selected: Bool
    let open: () -> Void

    var body: some View {
        Button(action: open) {
            ProjectCard(project: project, style: .compact, selected: selected)
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}

/// Back to all projects, with what waits over all of them.
struct MacAllProjectsRow: View {
    let open: () -> Void
    private var waiting: Int { ProjectsModel.shared.waitingCount }

    var body: some View {
        Button(action: open) {
            HStack(spacing: 8) {
                Image(systemName: waiting > 0 ? "hand.raised.fill" : "square.grid.2x2")
                    .font(.system(size: 12))
                    .foregroundStyle(waiting > 0 ? Theme.attention : Theme.textSecondary)
                    .frame(width: 18)
                Text("All Projects")
                    .font(Theme.MacFont.trayBody)
                    .foregroundStyle(Theme.textPrimary)
                Spacer(minLength: 6)
                if waiting > 0 { MacProjectWaitingCount(count: waiting) }
            }
            .padding(.horizontal, 8)
            .frame(height: 30)
            .contentShape(Rectangle())
            .macHover()
        }
        .buttonStyle(.plain)
    }
}

struct MacNewProjectRow: View {
    let create: () -> Void

    var body: some View {
        Button(action: create) {
            Label("New Project", systemImage: "plus")
                .font(Theme.MacFont.trayBody)
                .foregroundStyle(Theme.accent)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 8)
                .frame(height: 30)
                .contentShape(Rectangle())
                .macHover()
        }
        .buttonStyle(.plain)
        .disabled(!ProjectsModel.shared.canCreate)
    }
}
