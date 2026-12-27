#if os(macOS)
import SwiftUI

/// The lower edge of a task's page on the Mac: what can be done with the task now, in one row. Reply opens a field under
/// it, which stays while something is in it, so the coordinator's composer is otherwise the only one on screen. It has a
/// place of its own under the page, so neither ever covers the other.
struct MacProjectTaskDock: View {
    let project: Project
    let task: ProjectTask
    let reply: ProjectReplyState
    let style: MacProjectTaskPageStyle
    /// The page's own, so the actions stand under its text.
    let margin: CGFloat

    @Environment(\.projectRouter) private var router
    private var projects: ProjectsModel { .shared }
    private var commands: ProjectTaskCommands { ProjectTaskCommands(project: project, task: task) }

    /// Taking it in is the next step. Work that a finished task left in its worktree is easy to forget.
    private var takesIn: Bool { task.status == .readyForReview || (task.status == .done && task.hasOpenWorktree) }

    private var replying: Bool {
        reply.isOpen || reply.hasAttachments || reply.uploading || reply.error != nil || !(projects.replyDrafts[task.id] ?? "").trimmed.isEmpty
    }

    var body: some View {
        VStack(spacing: 8) {
            actions
            if replying {
                ProjectReplyField(project: project, task: task, reply: reply, maxLines: style.isShort ? 2 : 5) { byKey in
                    withAnimation(Motion.layout) { reply.isOpen = false }
                    if byKey { style.onReplyClosed() }
                }
                .transition(Motion.reveal)
            }
        }
        .padding(.horizontal, margin)
        .frame(maxWidth: Theme.readingWidth)
        .padding(.top, 8)
        .padding(.bottom, 10)
        .frame(maxWidth: .infinity)
        .fixedSize(horizontal: false, vertical: true)
        .background(Theme.macSunkenBg)
        .overlay(alignment: .top) {
            if style.isRuled { Rectangle().fill(Theme.macHairline).frame(height: 1) }
        }
        .animation(Motion.layout, value: takesIn)
        .animation(Motion.layout, value: replying)
        .onChange(of: replying) { _, now in
            // not when the user went elsewhere, whose keyboard this must not take
            if !now, reply.closesBySending { style.onReplyClosed() }
            reply.closesBySending = false
        }
    }

    private var actions: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 8) {
                if takesIn { stateBadge.fixedSize() }
                Spacer(minLength: 0)
                actionButtons
            }
            VStack(alignment: .leading, spacing: 6) {
                if takesIn { stateBadge }
                HStack(spacing: 8) {
                    Spacer(minLength: 0)
                    actionButtons
                }
            }
        }
        .frame(minHeight: 28)
        .animation(Motion.layout, value: task.running)
    }

    private var stateBadge: some View {
        HStack(spacing: 8) {
            Image(systemName: ProjectStatusStyle(task.status).symbol)
                .font(.system(size: 11.5))
                .foregroundStyle(ProjectStatusStyle(task.status).color)
                .accessibilityHidden(true)
            state
                .font(ProjectTaskFont.meta)
                .foregroundStyle(Theme.textSecondary)
                .lineLimit(1)
        }
        .transition(.opacity)
    }

    @ViewBuilder private var actionButtons: some View {
        more
        if task.running {
            Button { commands.stop() } label: { Text("Stop").lineLimit(1).fixedSize() }
                .buttonStyle(.glass)
                .disabled(!commands.canStop || commands.isBusy)
                .help(Text("Stop Task"))
                .transition(Motion.pop)
        }
        if !replying {
            Button { withAnimation(Motion.layout) { reply.write() } } label: { Text("Reply").lineLimit(1).fixedSize() }
                .buttonStyle(.glass)
                .disabled(!commands.canReply)
                .help(Text("Reply (R)"))
                .transition(Motion.pop)
        }
        if takesIn {
            MacProjectTaskNextButton(project: project, task: task, prominent: true).transition(Motion.pop)
        }
    }

    private var state: Text {
        if let w = task.worktree, w.state == .active { return Text("Can be merged into \(w.base)") }
        return Text("Ready to be marked as done")
    }

    private var more: some View {
        Menu {
            ProjectTaskMenu(project: project, task: task, router: router)
        } label: {
            Image(systemName: "ellipsis").frame(width: 18, height: 16)
        }
        .menuStyle(.button)
        .menuIndicator(.hidden)
        .buttonStyle(.glass)
        .fixedSize()
        .disabled(commands.isBusy)
        .help(Text("More"))
        .accessibilityLabel(Text("More"))
    }
}

/// How a task's page stands in the workspace's pane, and what it tells it.
struct MacProjectTaskPageStyle {
    /// Little height to share between the page and its reply.
    var isShort = false
    /// Its dock has a line of its own.
    var isRuled = true
    /// The height that shows everything on it, dock included.
    var onHeight: (CGFloat) -> Void = { _ in }
    /// The keyboard goes back to the pane.
    var onReplyClosed: () -> Void = {}
}

/// A task's full conversation, in the bar that leads back to the list.
struct MacProjectConversationButton: View {
    let task: ProjectTask
    @Environment(\.projectRouter) private var router

    var body: some View {
        if let sid = task.sessionId {
            Button { router.openSession(sid) } label: {
                Image(systemName: "bubble.left.and.text.bubble.right")
                    .font(.system(size: 12.5))
                    .foregroundStyle(Theme.textSecondary)
                    .frame(width: 28, height: 28)
                    .macHover()
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help(Text("Open Full Conversation"))
            .accessibilityLabel(Text("Open Full Conversation"))
        }
    }
}
#endif
