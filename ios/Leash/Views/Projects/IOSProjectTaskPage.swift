#if os(iOS)
import SwiftUI

/// A task, pushed over its project.
struct IOSProjectTaskPage: View {
    let projectId: String
    let taskId: String

    @Environment(\.projectRouter) private var router
    private var projects: ProjectsModel { .shared }

    var body: some View {
        if let p = projects.project(projectId), let t = projects.task(taskId, in: projectId) {
            page(p, t)
        } else {
            IOSProjectMissing(projectId: projectId, taskId: taskId)
        }
    }

    private func page(_ p: Project, _ t: ProjectTask) -> some View {
        ProjectTaskDetailView(projectId: projectId, taskId: taskId)
            // files its agent names open from that agent's computer, relative paths from its conversation's folder
            .environment(\.embedAgent, t.agent)
            .environment(\.transcriptSession, t.sessionId)
            .safeAreaBar(edge: .top, spacing: 0) {
                VStack(spacing: 0) {
                    if projects.isStale { IOSProjectsOfflineBanner() }
                }
                .animation(Motion.layout, value: projects.isStale)
            }
            .background { SpaceBackground(stars: false) }
            // the page itself starts with the task's title
            .navigationTitle(Text(verbatim: p.name))
            .inlineNavigationTitle()
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Menu { ProjectTaskMenu(project: p, task: t, router: router) } label: { Label("More", systemImage: "ellipsis") }
                        .menuOrder(.fixed)
                }
            }
    }
}
#endif
