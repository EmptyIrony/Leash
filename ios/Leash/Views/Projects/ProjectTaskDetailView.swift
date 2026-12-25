import SwiftUI

/// A task, whole: why it waits and the answer, what came of it, its worktree and outputs, its record, and a line back to
/// its agent docked underneath.
struct ProjectTaskDetailView: View {
    // scroll content and the reply dock; no navigation title or toolbar
    let projectId: String
    let taskId: String
    #if os(macOS)
    var style = MacProjectTaskPageStyle()
    #endif
    private var projects: ProjectsModel { .shared }

    var body: some View {
        if let project = projects.project(projectId), let task = projects.task(taskId, in: projectId) {
            page(project, task)
                .id(taskId)
        } else {
            ProjectTaskGoneView()
        }
    }

    private func page(_ project: Project, _ task: ProjectTask) -> some View {
        #if os(macOS)
        ProjectTaskPage(project: project, task: task, style: style)
        #else
        ProjectTaskPage(project: project, task: task)
        #endif
    }
}

private struct ProjectTaskPage: View {
    let project: Project
    let task: ProjectTask
    @State private var reply: ProjectReplyState
    @State private var width: CGFloat = 0
    #if os(macOS)
    let style: MacProjectTaskPageStyle
    @State private var contentHeight: CGFloat = 0
    @State private var dockHeight: CGFloat = 0

    init(project: Project, task: ProjectTask, style: MacProjectTaskPageStyle) {
        (self.project, self.task, self.style) = (project, task, style)
        _reply = State(initialValue: MacProjectReplies.shared[task.id])
    }
    #else
    init(project: Project, task: ProjectTask) {
        (self.project, self.task) = (project, task)
        _reply = State(initialValue: ProjectReplyState())
    }
    #endif
    @State private var loadError: String?
    @State private var loadedAt = Date.distantPast
    /// Try Again after the record failed to load.
    @State private var attempt = 0
    private var projects: ProjectsModel { .shared }
    private var presenter: ProjectTaskPresenter { .shared }

    private var entries: [ProjectEntry]? { projects.details[task.id]?.entries }

    var body: some View {
        docked
            .environment(\.embedAgent, task.agent)
            .environment(\.transcriptSession, task.sessionId)
            .task(id: LoadKey(updatedAt: task.updatedAt, live: !projects.isStale, attempt: attempt)) { await load() }
            .onAppear(perform: takeReplyRequest)
            .onChange(of: presenter.replyTo) { _, _ in takeReplyRequest() }
            .onChange(of: entries, initial: true) { _, now in
                if let now { withAnimation(Motion.layout) { reply.settle(now) } }
            }
    }

    private var docked: some View {
        #if os(macOS)
        // under the page, not over it: whatever the reply grows to, neither covers the other
        VStack(spacing: 0) {
            page.frame(minHeight: 0)
            MacProjectTaskDock(project: project, task: task, reply: reply, style: style, margin: margin)
                .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { dockHeight = $0 }
                .layoutPriority(1)
        }
        .onChange(of: contentHeight + dockHeight) { _, height in
            if contentHeight > 0, dockHeight > 0 { style.onHeight(height) }
        }
        .onAppear { MacProjectReplies.shared.enter(task.id) }
        .onDisappear { MacProjectReplies.shared.leave(task.id) }
        #else
        page.safeAreaBar(edge: .bottom, spacing: 0) { dock }
        #endif
    }

    private var page: some View {
        ScrollView {
            content
                .padding(.horizontal, margin)
                .padding(.top, 12)
                .padding(.bottom, 20)
                .frame(maxWidth: readingWidth, alignment: .leading)
                .frame(maxWidth: .infinity)
                #if os(macOS)
                .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { contentHeight = $0 }
                #endif
        }
        #if os(iOS)
        .scrollDismissesKeyboard(.interactively)
        #endif
        .scrollEdgeEffectStyle(.soft, for: .bottom)
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width = $0 }
        .projectTaskHost()
    }

    // MARK: layout

    #if os(macOS)
    private let isWide = false
    private var margin: CGFloat { width < 560 ? 16 : 20 }
    /// The conversation's own column.
    private var readingWidth: CGFloat { Theme.readingWidth }
    #else
    @Environment(\.verticalSizeClass) private var verticalSize
    private var isWide: Bool { verticalSize == .compact && width >= 700 }
    private var margin: CGFloat { 16 }
    private var readingWidth: CGFloat { isWide ? 1120 : 760 }
    #endif

    @ViewBuilder private var content: some View {
        if isWide {
            HStack(alignment: .top, spacing: 24) {
                VStack(alignment: .leading, spacing: 18) { standing }.frame(maxWidth: .infinity)
                VStack(alignment: .leading, spacing: 18) { past }.frame(maxWidth: .infinity)
            }
        } else {
            VStack(alignment: .leading, spacing: 18) {
                standing
                past
            }
        }
    }

    /// Where it stands and what it has made.
    @ViewBuilder private var standing: some View {
        header
        waiting
        ProjectTaskErrors(keys: [task.id])
        result
        if task.worktree != nil {
            #if os(macOS)
            ProjectTaskSection(title: "Worktree") { ProjectWorktreeStrip(project: project, task: task) }
            #else
            ProjectWorktreeStrip(project: project, task: task, showsMerge: task.status != .readyForReview)
            #endif
        }
        ProjectOutputsSection(outputs: task.outputs, agent: task.agent, sessionId: task.sessionId)
    }

    private var header: some View {
        ProjectTaskHeader(task: task)
    }

    /// How it got there.
    @ViewBuilder private var past: some View {
        record
        ProjectTaskConversations(project: project, task: task)
    }

    @ViewBuilder private var waiting: some View {
        if task.needsYou {
            ProjectWaitBlock(project: project, task: task, request: projects.request(for: task), place: .page) { reply.write() }
                .projectCard(attention: true)
                .transition(Motion.reveal)
        }
    }

    @ViewBuilder private var result: some View {
        let summary = (task.summary ?? "").trimmed
        #if os(macOS)
        // what can be done with it is in the dock
        if !summary.isEmpty {
            ProjectTaskSection(title: "Result") {
                MarkdownView(text: summary)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .messageMenu(summary, markdown: true)
            }
        }
        #else
        if !summary.isEmpty || task.status == .readyForReview {
            ProjectTaskSection(title: "Result") {
                VStack(alignment: .leading, spacing: 14) {
                    if !summary.isEmpty {
                        MarkdownView(text: summary)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .messageMenu(summary, markdown: true)
                    }
                    if task.status == .readyForReview {
                        ProjectReviewActions(project: project, task: task) { reply.write() }
                    }
                }
                .projectCard()
            }
        }
        #endif
    }

    @ViewBuilder private var record: some View {
        ProjectTaskSection(title: "Record") {
            VStack(alignment: .leading, spacing: 12) {
                if let entries, !entries.isEmpty || !reply.sent.isEmpty {
                    ProjectRecordTimeline(project: project, entries: entries, sent: reply.sent)
                } else if entries != nil {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Nothing recorded yet")
                        Text("The record starts when its first turn ends.")
                    }
                    .font(ProjectTaskFont.text)
                    .foregroundStyle(Theme.textTertiary)
                } else {
                    if loadError == nil {
                        ActivitySpinner(size: 16).frame(maxWidth: .infinity, minHeight: 44)
                    }
                    if !reply.sent.isEmpty { ProjectRecordTimeline(project: project, entries: [], sent: reply.sent) }
                }
                if let loadError { loadFailed(loadError) }
            }
            .projectPageBlock()
        }
    }

    private func loadFailed(_ message: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(Theme.danger).accessibilityHidden(true)
            Text(verbatim: message)
                .foregroundStyle(Theme.textPrimary)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
            Button("Try Again") { attempt += 1 }
                .buttonStyle(.glass)
                .disabled(projects.isStale)
        }
        .font(ProjectTaskFont.detail)
        .transition(Motion.reveal)
    }

    #if os(iOS)
    private var dock: some View {
        ProjectReplyField(project: project, task: task, reply: reply)
            .frame(maxWidth: 760)
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
            .frame(maxWidth: .infinity)
    }
    #endif

    // MARK: loading

    private struct LoadKey: Equatable {
        let updatedAt: Double
        let live: Bool
        let attempt: Int
    }

    /// A working task changes often: its record is asked for once a second at most, and what is here stays meanwhile.
    private func load() async {
        guard !projects.isStale else { return }
        let rest = 1 - Date().timeIntervalSince(loadedAt)
        if rest > 0 { try? await Task.sleep(for: .seconds(rest)) }
        guard !Task.isCancelled else { return }
        loadedAt = Date()
        do {
            try await projects.loadDetail(task.id, in: project.id)
            withAnimation(Motion.quick) { loadError = nil }
        } catch {
            withAnimation(Motion.disclose) { loadError = error.localizedDescription }
        }
    }

    private func takeReplyRequest() {
        guard presenter.replyTo == task.id else { return }
        presenter.replyTo = nil
        Task {
            // a field in a page that is still sliding in does not keep the cursor
            try? await Task.sleep(for: .milliseconds(400))
            withAnimation(Motion.layout) { reply.write() }
        }
    }
}

/// Title, status, and what it has taken so far.
private struct ProjectTaskHeader: View {
    let task: ProjectTask
    private var projects: ProjectsModel { .shared }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(verbatim: task.title)
                .font(ProjectTaskFont.pageTitle)
                .foregroundStyle(Theme.textPrimary)
                .fixedSize(horizontal: false, vertical: true)
                .textSelection(.enabled)
                .accessibilityAddTraits(.isHeader)
            #if os(macOS)
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 8) {
                    ProjectStatusPill(task: task)
                    about.fixedSize()
                }
                VStack(alignment: .leading, spacing: 8) {
                    ProjectStatusPill(task: task)
                    about
                }
            }
            #else
            ProjectStatusPill(task: task)
            about
            #endif
            if task.status == .working { ProjectTaskStepLine(step: task.step, live: task.running && task.handoff == nil) }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var about: some View {
        HStack(alignment: .firstTextBaseline, spacing: 6) {
            AgentIcon(agent: task.agent, size: ProjectTaskMetrics.icon - 2)
                .alignmentGuide(.firstTextBaseline) { $0[.bottom] - 2 }
            TimelineView(.periodic(from: .now, by: 30)) { tl in
                Text(verbatim: facts(tl.date))
                    .font(ProjectTaskFont.meta)
                    .foregroundStyle(Theme.textSecondary)
                    .monospacedDigit()
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .accessibilityElement(children: .combine)
    }

    private func facts(_ now: Date) -> String {
        let active = task.activeSeconds(until: now)
        let started = min(task.createdDate, now).formatted(.relative(presentation: .named))
        var parts = [projects.agentLabel(task.agent), String(localized: "started \(started)")]
        if active >= 1 { parts.append(String(localized: "\(ProjectTaskTime.active(active)) active")) }
        if task.stats.turns > 0 { parts.append(String(localized: "\(task.stats.turns) turns")) }
        if task.stats.tools > 0 { parts.append(String(localized: "\(task.stats.tools) tools")) }
        return parts.joined(separator: " · ")
    }
}

/// The conversations behind a task, and giving it to someone else.
private struct ProjectTaskConversations: View {
    let project: Project
    let task: ProjectTask
    @Environment(\.projectRouter) private var router
    private var projects: ProjectsModel { .shared }

    var body: some View {
        #if os(iOS)
        let commands = ProjectTaskCommands(project: project, task: task)
        #endif
        if !task.earlier.isEmpty {
            ProjectTaskSection(title: "Earlier Conversations") {
                VStack(spacing: 0) {
                    ForEach(task.earlier.reversed()) { s in
                        row(action: { router.openSession(s.sessionId) }) {
                            AgentIcon(agent: s.agent, size: ProjectTaskMetrics.icon - 2).frame(width: 22)
                            Text(verbatim: projects.agentLabel(s.agent) + " · " + dates(s))
                                .foregroundStyle(Theme.textPrimary)
                        }
                    }
                }
                .projectPageBlock(padding: 6, outset: 8)
            }
        }
        #if os(iOS)
        // the Mac has both beside the title
        if task.sessionId != nil || task.status != .done { links(commands) }
        #endif
    }

    #if os(iOS)
    private func links(_ commands: ProjectTaskCommands) -> some View {
        VStack(spacing: 0) {
            if task.sessionId != nil {
                row(action: { commands.openConversation(router) }) {
                    Image(systemName: "bubble.left.and.text.bubble.right").foregroundStyle(Theme.accent).frame(width: 22)
                    Text("Open Full Conversation").foregroundStyle(Theme.textPrimary)
                }
            }
            if task.status != .done {
                row(action: { commands.handOff() }, leaves: false) {
                    Image(systemName: "arrow.triangle.swap").foregroundStyle(Theme.accent).frame(width: 22)
                    Text("Hand to Another Agent…").foregroundStyle(Theme.textPrimary)
                }
                .disabled(!commands.canHandOff)
                .opacity(commands.canHandOff ? 1 : 0.5)
            }
        }
        .projectCard(padding: 6)
    }
    #endif

    private func row<Content: View>(action: @escaping () -> Void, leaves: Bool = true, @ViewBuilder content: () -> Content) -> some View {
        Button(action: action) {
            HStack(spacing: 10) {
                content()
                Spacer(minLength: 4)
                if leaves { Image(systemName: "chevron.right").font(.caption.weight(.semibold)).foregroundStyle(Theme.textTertiary) }
            }
            .font(ProjectTaskFont.text)
            .padding(.horizontal, 8)
            .frame(maxWidth: .infinity, minHeight: ProjectTaskMetrics.row, alignment: .leading)
            .contentShape(Rectangle())
        }
        .buttonStyle(.pressable(scale: 0.98))
        #if os(macOS)
        .macHover(cornerRadius: 6)
        #endif
    }

    private func dates(_ s: ProjectPastSession) -> String {
        let from = Date(ms: s.since)
        return (from..<max(from.addingTimeInterval(60), Date(ms: s.until))).formatted(date: .abbreviated, time: .shortened)
    }
}
