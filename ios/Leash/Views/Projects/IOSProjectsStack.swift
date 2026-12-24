#if os(iOS)
import SwiftUI

/// The Projects tab: Home, the projects, tasks and reports pushed over it, and conversations opened from them. A pushed
/// page hides the tabs, as in Chats and Team: its composer or reply field sits at the bottom edge.
struct IOSProjectsStack: View {
    @Bindable var nav: IOSProjectsNavigator
    @Binding var showSettings: Bool
    let openChats: () -> Void
    /// Set while the Team tab is there (ChatView.openTeamThread).
    let openTeamThread: ((String) -> Void)?

    @Environment(AppModel.self) private var model
    /// A report grows out of its card.
    @Namespace private var zoom

    var body: some View {
        NavigationStack(path: $nav.path) {
            IOSProjectsHomeView(nav: nav, showSettings: $showSettings, openChats: openChats)
                .navigationDestination(for: IOSProjectRoute.self) { route in
                    page(route)
                        .toolbar(.hidden, for: .tabBar)
                }
                .navigationDestination(for: String.self) { id in
                    ChatView(store: model.store(for: id), openSession: { nav.path.append($0) }, openTeamThread: openTeamThread)
                        .id(id)
                        .toolbar(.hidden, for: .tabBar)
                }
        }
        .environment(\.projectRouter, nav.router)
    }

    // The ids keep a page's state its own when a notification swaps the stack's pages for others.
    @ViewBuilder private func page(_ route: IOSProjectRoute) -> some View {
        switch route {
        case .project(let id):
            IOSProjectView(id: id, nav: nav, zoom: zoom).id(id)
        case .task(let project, let task):
            IOSProjectTaskPage(projectId: project, taskId: task).id(task)
        case .report(let project, let report):
            IOSProjectReportPage(projectId: project, reportId: report)
                .id(report)
                .zoomTransition(sourceID: report, in: zoom)
        case .reports(let id):
            IOSProjectReportsPage(projectId: id)
        case .archived:
            IOSArchivedProjectsPage()
        }
    }
}

/// Every report of a project.
private struct IOSProjectReportsPage: View {
    let projectId: String

    var body: some View {
        Group {
            if let p = ProjectsModel.shared.project(projectId) {
                ScrollView {
                    LazyVStack(spacing: 10) { ProjectReportsList(project: p) }
                        .padding(.horizontal, 16)
                        .padding(.vertical, 12)
                }
                .background { SpaceBackground() }
                .scrollEdgeEffectStyle(.soft, for: [.top, .bottom])
                .refreshable { await ProjectsModel.shared.refresh() }
                .navigationSubtitle(Text(verbatim: p.name))
            } else {
                IOSProjectMissing(projectId: projectId)
            }
        }
        .navigationTitle("Reports")
        .inlineNavigationTitle()
    }
}

private struct IOSProjectReportPage: View {
    let projectId: String
    let reportId: String

    var body: some View {
        Group {
            if let p = ProjectsModel.shared.project(projectId) {
                ProjectReportView(projectId: projectId, reportId: reportId)
                    .navigationSubtitle(Text(verbatim: p.name))
                    .toolbar {
                        ToolbarItem(placement: .topBarTrailing) { ProjectReportMenu(projectId: projectId, reportId: reportId) }
                    }
            } else {
                IOSProjectMissing(projectId: projectId)
            }
        }
        .background { SpaceBackground(stars: false) }
        .navigationTitle("Report")
        .inlineNavigationTitle()
    }
}

private struct IOSArchivedProjectsPage: View {
    var body: some View {
        Group {
            if ProjectsModel.shared.board.archived.isEmpty {
                ContentUnavailableView("No Archived Projects", systemImage: "archivebox")
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollView {
                    LazyVStack(spacing: 10) { ArchivedProjectsList() }
                        .padding(.horizontal, 16)
                        .padding(.vertical, 12)
                }
                .scrollEdgeEffectStyle(.soft, for: [.top, .bottom])
                .refreshable { await ProjectsModel.shared.refresh() }
            }
        }
        .background { SpaceBackground() }
        .navigationTitle("Archived Projects")
        .inlineNavigationTitle()
    }
}
#endif
