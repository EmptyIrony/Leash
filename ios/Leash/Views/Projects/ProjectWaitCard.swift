import SwiftUI

/// Something that waits on the user, with its answer in place: a task, or a request in the coordinator's conversation.
struct ProjectWaitCard: View {
    // the coordinator's own wait when item.task is nil
    let item: ProjectWaitingItem
    var showsProject = true

    var body: some View {
        if let task = item.task {
            ProjectTaskCardContent(project: item.project, task: task, request: item.request, showsProject: showsProject)
        } else {
            ProjectCoordinatorWaitCard(item: item)
        }
    }
}

/// One permission is answered here. A question or several requests are read where they were asked.
private struct ProjectCoordinatorWaitCard: View {
    let item: ProjectWaitingItem
    @Environment(AppModel.self) private var model
    @Environment(\.projectRouter) private var router
    private var projects: ProjectsModel { .shared }

    private var project: Project { item.project }

    /// What its conversation holds now: the board's own count follows a moment later.
    private var count: Int {
        max(1, project.coordinator.sessionId.map { model.pendingFor($0).count } ?? project.coordinator.pending)
    }

    private var permission: PendingRequest? {
        guard count == 1, let r = item.request, r.isPermission else { return nil }
        return r
    }

    var body: some View {
        VStack(alignment: .leading, spacing: ProjectTaskMetrics.spacing) {
            Button(action: open) { head }
                .buttonStyle(.pressable(scale: 0.98))
            words
            ProjectWaitingSince(since: item.since)
            if let permission {
                ProjectPermissionButtons(request: permission)
            } else {
                ProjectTaskButtons { } primary: {
                    Button(action: open) { Text("Open").bold().lineLimit(1).trayButtonWidth() }
                        .buttonStyle(.glassProminent)
                }
            }
        }
        .projectCard(attention: true)
        .contentShape(RoundedRectangle(cornerRadius: Theme.Radius.card, style: .continuous))
        .onTapGesture(perform: open)
    }

    private var head: some View {
        HStack(alignment: .top, spacing: 10) {
            ProjectTintTile(tint: project.tint, name: project.name, size: ProjectTaskMetrics.iconDisc)
            VStack(alignment: .leading, spacing: 2) {
                Text(verbatim: project.name)
                    .font(ProjectTaskFont.title)
                    .foregroundStyle(Theme.textPrimary)
                    .lineLimit(2)
                    .multilineTextAlignment(.leading)
                HStack(spacing: 4) {
                    Text("Coordinator")
                    Text(verbatim: "· " + projects.agentLabel(project.agent))
                }
                .font(ProjectTaskFont.meta)
                .foregroundStyle(Theme.textSecondary)
                .lineLimit(1)
            }
            Spacer(minLength: 4)
            Image(systemName: "hand.raised.fill").foregroundStyle(Theme.attention).accessibilityHidden(true)
        }
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isButton)
    }

    @ViewBuilder private var words: some View {
        if count == 1, let r = item.request {
            Text(verbatim: r.toolTitle)
                .font(r.isPermission ? Theme.mono : ProjectTaskFont.text)
                .foregroundStyle(Theme.textPrimary)
                .lineLimit(3)
                .projectSunkenBox()
        } else {
            Text("\(count) requests are waiting in the coordinator's conversation")
                .font(ProjectTaskFont.text)
                .foregroundStyle(Theme.textPrimary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private func open() {
        if let sid = project.coordinator.sessionId { router.openSession(sid) } else { router.openProject(project.id) }
    }
}
