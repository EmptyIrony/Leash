#if os(iOS)
import SwiftUI

// A project on the iPhone: its coordinator's conversation, its tasks and its notes, one at a time under a segmented
// control (in the navigation bar in landscape, where height is short). What waits on the user shows as a strip under it,
// except on Tasks, where it is on screen anyway.

struct IOSProjectView: View {
    let id: String
    let nav: IOSProjectsNavigator
    let zoom: Namespace.ID

    @Environment(AppModel.self) private var model
    @Environment(\.verticalSizeClass) private var verticalSizeClass
    @Environment(\.dynamicTypeSize) private var typeSize
    /// Waits whose strip the user closed: it comes back with the next new one.
    @State private var closedWaits: Set<String> = []
    @State private var showSettings = false
    @State private var confirmFresh = false
    @State private var archiving: Project?
    private var projects: ProjectsModel { .shared }

    private var segment: IOSProjectSegment { nav.segment(of: id) }
    private var landscape: Bool { verticalSizeClass == .compact }
    /// What the page's own menu reports its errors under.
    private var freshCard: String { "fresh." + id }

    var body: some View {
        if let p = projects.project(id) {
            page(p)
        } else {
            IOSProjectMissing(projectId: id)
        }
    }

    private func page(_ p: Project) -> some View {
        content(p)
            .safeAreaBar(edge: .top, spacing: 0) { topBar(p) }
            .navigationTitle(Text(verbatim: p.name))
            .navigationSubtitle(subtitle(p))
            .inlineNavigationTitle()
            .toolbar { toolbar(p) }
            .sheet(isPresented: $showSettings) {
                ProjectSettingsForm(project: p) { showSettings = false }
                    .sheetDetents([.large])
            }
            .confirmationDialog(Text("Start a fresh coordinator session?"), isPresented: $confirmFresh, titleVisibility: .visible) {
                Button("Start Fresh") { startFresh() }
                Button("Cancel", role: .cancel) {}
            } message: {
                Text("This conversation moves to Earlier Sessions. The new one starts from the notes and a summary of your tasks.")
            }
            .modifier(IOSProjectArchiveDialog(project: $archiving, nav: nav))
            .onChange(of: segment) { _, _ in Haptics.selection() }
    }

    // MARK: Content

    @ViewBuilder private func content(_ p: Project) -> some View {
        switch segment {
        case .coordinator:
            coordinator(p)
        case .tasks:
            IOSProjectTasksList(project: p, nav: nav, zoom: zoom, landscape: landscape)
                .projectTaskHost()
        case .notes:
            ProjectNotesView(projectId: p.id)
                .background { SpaceBackground(stars: false) }
        }
    }

    /// Only while its segment is on screen: leaving it is leaving the conversation (its draft is kept, it stops counting
    /// as the one in view, and what comes in is news again).
    @ViewBuilder private func coordinator(_ p: Project) -> some View {
        if let sid = p.coordinator.sessionId {
            ChatView(store: model.store(for: sid), openSession: { nav.path.append($0) }, embedded: true)
                .id(sid)
                .transition(.opacity.animation(Motion.quick))
        } else {
            ScrollView {
                ProjectCoordinatorPlaceholder(project: p)
                    .padding(.horizontal, 16)
                    .padding(.vertical, 24)
            }
            .scrollBounceBehavior(.basedOnSize)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background { SpaceBackground(stars: false) }
        }
    }

    // MARK: Bars

    private func topBar(_ p: Project) -> some View {
        // the coordinator's own request is in its conversation
        let waits = projects.waiting(in: p).filter { segment != .coordinator || $0.task != nil }
        let showsStrip = segment != .tasks && !Set(waits.map(\.id)).isSubset(of: closedWaits)
        return VStack(spacing: 0) {
            if !landscape {
                segmentPicker(p)
                    .padding(.horizontal, 16)
                    .padding(.bottom, 8)
            }
            if projects.isStale { IOSProjectsOfflineBanner() }
            if projects.cardErrors[freshCard] != nil {
                IOSProjectErrorLine(card: freshCard)
                    .padding(.horizontal, 16)
                    .padding(.bottom, 8)
            }
            if showsStrip {
                ProjectWaitingStrip(project: p, onReview: review, onDismiss: {
                    withAnimation(Motion.layout) { closedWaits.formUnion(waits.map(\.id)) }
                })
                .padding(.horizontal, 16)
                .padding(.bottom, 8)
                .transition(Motion.banner)
            }
        }
        .animation(Motion.layout, value: showsStrip)
        .animation(Motion.layout, value: projects.isStale)
    }

    private var selection: Binding<IOSProjectSegment> {
        Binding(get: { nav.segment(of: id) }, set: { s in withAnimation(Motion.quick) { nav.show(s, of: id) } })
    }

    @ViewBuilder private func segmentPicker(_ p: Project) -> some View {
        let picker = Picker("View", selection: selection) {
            Text("Coordinator").tag(IOSProjectSegment.coordinator)
            tasksLabel(p).tag(IOSProjectSegment.tasks)
            Text("Notes").tag(IOSProjectSegment.notes)
        }
        .labelsHidden()
        // segments do not grow with the type size: at the largest ones a menu does
        if typeSize.isAccessibilitySize {
            picker.pickerStyle(.menu).frame(maxWidth: .infinity, alignment: .leading)
        } else {
            picker.pickerStyle(.segmented)
        }
    }

    private func tasksLabel(_ p: Project) -> Text {
        let open = p.counts.total - p.counts.done
        return open > 0 ? Text("Tasks \(open)") : Text("Tasks")
    }

    private func subtitle(_ p: Project) -> String {
        let agent = projects.agentLabel(p.agent)
        return p.tasks.isEmpty ? agent : String(localized: "\(agent) · \(p.tasks.count) tasks")
    }

    @ToolbarContentBuilder private func toolbar(_ p: Project) -> some ToolbarContent {
        if landscape {
            ToolbarItem(placement: .principal) {
                segmentPicker(p).frame(maxWidth: 380)
            }
        }
        if segment == .coordinator, p.coordinator.sessionId != nil {
            ToolbarItem(placement: .topBarTrailing) { ProjectFreshCoordinatorButton(project: p) }
        }
        ToolbarItem(placement: .topBarTrailing) {
            Menu { menu(p) } label: { Label("More", systemImage: "ellipsis") }
                .menuOrder(.fixed)
        }
    }

    @ViewBuilder private func menu(_ p: Project) -> some View {
        Button { confirmFresh = true } label: {
            Label("New Coordinator Session", systemImage: "plus.bubble")
            if p.coordinator.running { Text("Wait for the coordinator to finish, or stop it first") }
        }
        .disabled(p.coordinator.running || p.coordinator.sessionId == nil || projects.isStale || projects.busy.contains(freshCard))
        Button { nav.push(.reports(p.id)) } label: { Label("Reports", systemImage: "chart.bar.doc.horizontal") }
        if !p.coordinator.earlier.isEmpty {
            Menu {
                ForEach(Array(p.coordinator.earlier.reversed())) { s in
                    Button { nav.path.append(s.sessionId) } label: { Text(verbatim: Self.dates(s)) }
                }
            } label: {
                Label("Earlier Sessions", systemImage: "clock.arrow.circlepath")
            }
        }
        Divider()
        Button { showSettings = true } label: { Label("Project Settings…", systemImage: "slider.horizontal.3") }
            .disabled(projects.isStale)
        Button(role: .destructive) { archiving = p } label: { Label("Archive Project", systemImage: "archivebox") }
            .disabled(projects.isStale)
    }

    private static func dates(_ s: ProjectPastSession) -> String {
        let from = Date(ms: s.since)
        return (from..<max(from, Date(ms: s.until))).formatted(date: .abbreviated, time: .shortened)
    }

    // MARK: Actions

    private func review(_ item: ProjectWaitingItem) {
        guard let task = item.task else {
            withAnimation(Motion.quick) { nav.show(.coordinator, of: id) }
            return
        }
        nav.show(.tasks, of: id)
        nav.openTask(id, task.id)
    }

    private func startFresh() {
        let model = projects, project = id
        Task {
            if await model.perform(freshCard, { try await model.freshCoordinator(project) }) {
                withAnimation(Motion.quick) { nav.show(.coordinator, of: project) }
            }
        }
    }
}

/// What the coordinator's conversation says above its composer (ChatView's dock). It looks its project up itself, so a
/// change on the board redraws this and not the transcript.
struct IOSCoordinatorTrays: View {
    let sessionId: String

    var body: some View {
        if let owner = ProjectsModel.shared.owner(ofSession: sessionId), owner.task == nil {
            ProjectCoordinatorTrays(project: owner.project)
        }
    }
}
#endif
