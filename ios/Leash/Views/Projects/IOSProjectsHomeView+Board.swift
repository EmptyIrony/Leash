#if os(iOS)
import SwiftUI

extension IOSProjectsHomeView {
    private static let waitingShown = 3

    var board: some View {
        let waiting = projects.waiting
        return List {
            connectionRow
            if searching {
                results
            } else {
                if !waiting.isEmpty { waitingGroup(waiting) }
                projectsGroup
                if !projects.board.archived.isEmpty { archivedRow }
            }
        }
        .projectCardList()
        .searchable(text: $search, placement: .navigationBarDrawer(displayMode: .automatic), prompt: Text("Search projects and tasks"))
        .refreshable { await projects.refresh() }
        .animation(Motion.layout, value: waiting.map(\.id))
        .animation(Motion.layout, value: projects.projects.map(\.id))
        .overlay {
            if searching, foundProjects.isEmpty, foundTasks.isEmpty { ContentUnavailableView.search(text: search) }
        }
    }

    @ViewBuilder private var connectionRow: some View {
        if !projects.isSample, case .failed(let message) = model.connection {
            Label(message, systemImage: "exclamationmark.triangle.fill")
                .font(.footnote)
                .foregroundStyle(Theme.danger)
                .projectCard(padding: 12)
                .projectCardRow()
        }
    }

    // MARK: Waiting on you

    @ViewBuilder private func waitingGroup(_ items: [ProjectWaitingItem]) -> some View {
        IOSProjectGroupHeader(title: ProjectTaskStatus.waitingOnYou.title, count: items.count, symbol: "hand.raised.fill",
                              color: Theme.attention, prominent: true, collapsed: $waitingCollapsed)
            .projectCardRow()
        if !waitingCollapsed {
            let shown = showsAllWaiting ? items : Array(items.prefix(Self.waitingShown))
            IOSProjectCardRows(items: shown, columns: columns) { item in
                ProjectWaitCard(item: item)
                    .modifier(IOSProjectTaskSwipes(project: item.project, task: item.task, enabled: columns == 1))
            }
            if items.count > shown.count {
                moreRow(Text("Show \(items.count - shown.count) More")) { showsAllWaiting = true }
            }
        }
    }

    private func moreRow(_ title: Text, action: @escaping () -> Void) -> some View {
        Button {
            Haptics.selection()
            withAnimation(Motion.layout) { action() }
        } label: {
            title
                .font(.subheadline.weight(.medium))
                .foregroundStyle(Theme.accent)
                .frame(maxWidth: .infinity, minHeight: 44)
                .contentShape(Rectangle())
        }
        .buttonStyle(.pressable(scale: 1))
        .projectCardRow()
    }

    // MARK: Projects

    @ViewBuilder private var projectsGroup: some View {
        let all = projects.projects
        if all.isEmpty {
            ContentUnavailableView("No Active Projects", systemImage: "archivebox",
                                   description: Text("Start a new one with +, or restore one below."))
                .projectCardRow()
        } else {
            IOSProjectGroupHeader(title: String(localized: "Projects"), count: all.count)
                .projectCardRow()
            projectRows(all)
        }
    }

    private func projectRows(_ items: [Project]) -> some View {
        IOSProjectCardRows(items: items, columns: columns) { p in projectCell(p) }
    }

    private func projectCell(_ p: Project) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Button { nav.go(to: p.id) } label: { ProjectCard(project: p, style: .row) }
                .buttonStyle(.pressable(scale: 0.98))
                .contextMenu { projectMenu(p) }
            ProjectCallError(card: IOSProjectsNavigator.archiveCard(p.id)).padding(.horizontal, 14)
        }
        .swipeActions(edge: .trailing, allowsFullSwipe: false) {
            if columns == 1, !projects.isStale {
                // no destructive role: that would take the row away before the question is answered
                Button { archiving = p } label: { Label("Archive", systemImage: "archivebox.fill") }
                    .tint(Theme.danger)
            }
        }
    }

    @ViewBuilder private func projectMenu(_ p: Project) -> some View {
        Button { nav.go(to: p.id, segment: .coordinator) } label: { Label("Coordinator", systemImage: "bubble.left.and.text.bubble.right") }
        Button { nav.go(to: p.id, segment: .tasks) } label: { Label("Tasks", systemImage: "checklist") }
        Button { nav.go(to: p.id, segment: .notes) } label: { Label("Notes", systemImage: "note.text") }
        Divider()
        Button { openSettings(of: p) } label: { Label("Project Settings…", systemImage: "slider.horizontal.3") }
            .disabled(projects.isStale)
        Button(role: .destructive) { archiving = p } label: { Label("Archive Project", systemImage: "archivebox") }
            .disabled(projects.isStale)
    }

    private var archivedRow: some View {
        Button { nav.push(.archived) } label: {
            HStack(spacing: 10) {
                Image(systemName: "archivebox").foregroundStyle(Theme.textTertiary).accessibilityHidden(true)
                Text("Archived (\(projects.board.archived.count))").foregroundStyle(Theme.textSecondary)
                Spacer(minLength: 8)
                Image(systemName: "chevron.right").font(.footnote.weight(.semibold)).foregroundStyle(Theme.textTertiary)
            }
            .font(.subheadline)
            .frame(minHeight: 44)
            .contentShape(Rectangle())
        }
        .buttonStyle(.pressable(scale: 1))
        .projectCardRow()
    }

    // MARK: Search

    private struct Hit: Identifiable {
        let project: Project
        let task: ProjectTask
        var id: String { project.id + "." + task.id }
    }

    private var foundProjects: [Project] { projects.projects.filter { $0.name.localizedCaseInsensitiveContains(search.trimmed) } }
    private var foundTasks: [Hit] {
        let words = search.trimmed
        return projects.projects.flatMap { p in
            p.tasks.filter { $0.title.localizedCaseInsensitiveContains(words) }.map { Hit(project: p, task: $0) }
        }
    }

    @ViewBuilder private var results: some View {
        let hits = foundTasks
        projectRows(foundProjects)
        if !hits.isEmpty {
            IOSProjectGroupHeader(title: String(localized: "Tasks"), count: hits.count)
                .projectCardRow()
            IOSProjectCardRows(items: hits, columns: columns) { hit in
                VStack(alignment: .leading, spacing: 4) {
                    HStack(spacing: 6) {
                        Circle().fill(hit.project.tint.color).frame(width: 8, height: 8).accessibilityHidden(true)
                        Text(verbatim: hit.project.name).font(.caption).foregroundStyle(Theme.textSecondary).lineLimit(1)
                    }
                    ProjectTaskCard(project: hit.project, task: hit.task, showsFooter: false)
                }
            }
        }
    }
}

/// Home before the first board: two cards' worth of nothing, still.
struct IOSProjectsPlaceholder: View {
    let columns: Int

    private struct Blank: Identifiable { let id: Int }

    var body: some View {
        List {
            IOSProjectCardRows(items: [Blank(id: 0), Blank(id: 1)], columns: columns) { _ in
                ProjectCard(project: Self.blank, style: .row)
                    .redacted(reason: .placeholder)
            }
        }
        .projectCardList()
        .scrollDisabled(true)
        .allowsHitTesting(false)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Connecting…")
    }

    /// Never read: only its lines' lengths show.
    private static let blank = Project(
        id: "placeholder", name: "Project name", tint: .indigo, agent: "claude", cwd: "/project", workspace: nil,
        coordinator: ProjectCoordinator(sessionId: nil, since: 0, running: false, pending: 0, step: "What the coordinator said last, in a line",
                                        contextUsed: nil, contextSize: nil, crowded: false, earlier: [], error: nil),
        tasks: [], counts: ProjectCounts(working: 0, waiting: 0, review: 0, done: 2),
        stats: ProjectStats(turns: 0, tools: 0, activeMs: 0, files: 0, adds: 0, dels: 0, commits: 0, checksPassed: 0, checksFailed: 0),
        context: ProjectContextInfo(revision: 0, chars: 0, preview: "", updatedAt: nil, by: nil), reports: [],
        wakes: ProjectWakes(enabled: true, used: 0, limit: 12, held: false), createdAt: 0, updatedAt: 0)
}
#endif
