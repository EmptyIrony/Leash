import SwiftUI

/// A project as a live branch graph: the coordinator is the trunk, a task forks off when it is handed out, stalls where
/// it began waiting on the user, and merges back when it is done; now is at the right edge.
///
/// `.compact` is the bare drawing for a card (44 pt), hidden behind the card's own words for VoiceOver if the card says
/// so. `.hero` is a whole card with its counts and a collapse button. `.placeholder` fills the frame it is given.
struct ProjectDispatchGraph: View {
    enum Style { case compact, hero, placeholder }
    var project: Project? = nil          // nil only for .placeholder
    var style: Style = .compact
    var onOpenTask: ((String) -> Void)? = nil   // a task id (.hero)
    /// .hero where height is short: it starts collapsed whatever the user chose elsewhere.
    var tight = false

    @Environment(\.projectRouter) private var router
    @State private var cache = ProjectGraphCache()

    var body: some View {
        if let project, style != .placeholder {
            if style == .hero {
                ProjectGraphHero(project: project, tight: tight) { id in
                    if let onOpenTask { onOpenTask(id) } else { router.openTask(project.id, id) }
                }
            } else {
                ProjectGraphStage(project: project, metrics: .compact, cache: cache)
                    .frame(height: DispatchGraphLayout.Metrics.compactHeight)
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel("Dispatch graph")
                    .accessibilityValue(Text(verbatim: project.counts.spoken))
            }
        } else {
            ProjectGraphPlaceholder()
        }
    }
}

// MARK: - hero

/// The graph at the top of a project's tasks. The pointer (a tap on the iPhone) picks a task; its caption takes the
/// place of the counts on the Mac, and is a row that opens the task on the iPhone.
struct ProjectGraphHero: View {
    let project: Project
    let tight: Bool
    let open: (String) -> Void

    @AppStorage("projects.heroCollapsed") private var stored = false
    /// The user's choice while `tight`, which is not kept.
    @State private var chosen: Bool?
    @State private var picked: String?
    @State private var cache = ProjectGraphCache()

    private var collapsed: Bool { tight ? (chosen ?? true) : stored }
    private var pickedTask: ProjectTask? { picked.flatMap { id in project.tasks.first { $0.id == id } } }

    var body: some View {
        let plan = DispatchGraphLayout.Plan(tasks: project.tasks, now: Date(), metrics: .hero)
        VStack(alignment: .leading, spacing: 8) {
            header(hidden: plan.hidden)
            if !collapsed {
                graph(plan)
                    .transition(Motion.reveal)
                #if os(iOS)
                if let task = pickedTask { pickedRow(task).transition(Motion.reveal) }
                #endif
            }
        }
        .projectCard(padding: 12)
        .animation(Motion.layout, value: plan.lanes)
        .onChange(of: tight) { chosen = nil }
        .onChange(of: project.id) { picked = nil }
    }

    private func header(hidden: Int) -> some View {
        HStack(spacing: 8) {
            ZStack(alignment: .leading) {
                #if os(macOS)
                if let task = pickedTask, !collapsed {
                    ProjectGraphCaption(task: task).transition(.opacity)
                } else {
                    counts.transition(.opacity)
                }
                #else
                counts
                #endif
            }
            .animation(Motion.quick, value: picked)
            Spacer(minLength: 0)
            if hidden > 0, !collapsed {
                Text("+\(hidden) more")
                    .font(.caption)
                    .foregroundStyle(Theme.textTertiary)
                    .fixedSize()
            }
            collapseButton
        }
        .frame(minHeight: 28)
    }

    private var counts: some View { ProjectCountChips(counts: project.counts, paused: project.wakes.held) }

    private var collapseButton: some View {
        Button {
            withAnimation(Motion.layout) {
                if tight { chosen = !collapsed } else { stored.toggle() }
                picked = nil
            }
        } label: {
            Image(systemName: "chevron.up")
                .font(.caption.weight(.semibold))
                .foregroundStyle(Theme.textSecondary)
                .rotationEffect(.degrees(collapsed ? 180 : 0))
                .frame(width: 28, height: 28)
                .padding(8).contentShape(Rectangle()).padding(-8)
        }
        .buttonStyle(.pressable)
        .accessibilityLabel("Dispatch graph")
        .accessibilityValue(collapsed ? Text("Collapsed") : Text("Expanded"))
    }

    private func graph(_ plan: DispatchGraphLayout.Plan) -> some View {
        ProjectGraphStage(project: project, metrics: .hero, cache: cache, focused: pickedTask?.id)
            .frame(height: DispatchGraphLayout.Metrics.heroHeight(lanes: plan.lanes))
            .contentShape(Rectangle())
            .dynamicTypeSize(...DynamicTypeSize.xxxLarge)
            .gesture(SpatialTapGesture().onEnded { tapped($0.location) })
            #if os(macOS)
            .onContinuousHover(coordinateSpace: .local) { phase in
                switch phase {
                case .active(let at): pick(cache.layout?.branch(at: at)?.id)
                case .ended: pick(nil)
                }
            }
            .pointerStyle(picked == nil ? nil : .link)
            #endif
            .accessibilityLabel("Dispatch graph")
            .accessibilityValue(Text(verbatim: project.counts.spoken))
            .accessibilityChildren {
                VStack(spacing: 0) {
                    ForEach(plan.slots, id: \.task.id) { slot in lane(slot.task) }
                }
            }
    }

    private func lane(_ task: ProjectTask) -> some View {
        Rectangle()
            .accessibilityLabel(Text(verbatim: ProjectGraphCaption.spoken(task, now: Date())))
            .accessibilityAddTraits(.isButton)
            .accessibilityAction { open(task.id) }
    }

    private func pick(_ id: String?) {
        if picked != id { withAnimation(Motion.quick) { picked = id } }
    }

    private func tapped(_ at: CGPoint) {
        let id = cache.layout?.branch(at: at)?.id
        #if os(macOS)
        if let id { open(id) }
        #else
        withAnimation(Motion.disclose) { picked = id == picked ? nil : id }
        #endif
    }

    #if os(iOS)
    private func pickedRow(_ task: ProjectTask) -> some View {
        Button { open(task.id) } label: {
            HStack(spacing: 8) {
                ProjectGraphCaption(task: task)
                Spacer(minLength: 4)
                Image(systemName: "chevron.right").font(.caption.weight(.semibold)).foregroundStyle(Theme.textTertiary)
            }
            .padding(.horizontal, 12)
            .frame(minHeight: 44)
            .background(Theme.bgSunken, in: RoundedRectangle(cornerRadius: Theme.Radius.inset, style: .continuous))
            .contentShape(Rectangle())
        }
        .buttonStyle(.pressable(scale: 0.98))
    }
    #endif
}

/// The picked task in a line: who has it, what it is, where it stands and for how long.
struct ProjectGraphCaption: View {
    let task: ProjectTask

    #if os(macOS)
    private static let title = Theme.MacFont.trayTitle
    private static let meta = Theme.MacFont.meta
    #else
    private static let title = Font.subheadline.weight(.semibold)
    private static let meta = Font.caption
    #endif

    var body: some View {
        HStack(spacing: 6) {
            AgentIcon(agent: task.agent, size: 14)
            Text(verbatim: task.title).font(Self.title).foregroundStyle(Theme.textPrimary).lineLimit(1)
            Image(systemName: task.statusStyle.symbol).font(Self.meta).foregroundStyle(task.statusStyle.color)
            TimelineView(.periodic(from: .now, by: 30)) { tl in
                Text(verbatim: task.statusStyle.label + " · " + Self.elapsed(task, now: tl.date))
                    .font(Self.meta)
                    .monospacedDigit()
                    .foregroundStyle(Theme.textSecondary)
                    .lineLimit(1)
            }
            .layoutPriority(1)
        }
    }

    /// How long it works or waits; when it was through.
    private static func elapsed(_ t: ProjectTask, now: Date, wide: Bool = false) -> String {
        switch t.status {
        case .working: span(from: t.turnBegan ?? t.statusDate, to: now, wide: wide)
        case .waitingOnYou: span(from: t.wait.map { Date(ms: $0.at) } ?? t.statusDate, to: now, wide: wide)
        case .readyForReview, .done: t.statusDate.formatted(.relative(presentation: .named))
        }
    }

    private static func span(from: Date, to: Date, wide: Bool) -> String {
        let minutes = max(1, (to.timeIntervalSince(from) / 60).rounded(.down))
        return Duration.seconds(minutes * 60).formatted(.units(allowed: [.days, .hours, .minutes], width: wide ? .wide : .narrow, maximumUnitCount: 2))
    }

    @MainActor static func spoken(_ t: ProjectTask, now: Date) -> String {
        let time = elapsed(t, now: now, wide: true)
        let last = t.status == .waitingOnYou ? String(localized: "Waiting \(time)") : time
        return [t.title, ProjectsModel.shared.agentLabel(t.agent), t.statusStyle.label, last].joined(separator: ", ")
    }
}
