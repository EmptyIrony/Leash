import SwiftUI

/// The last layout, kept while its second, size and tasks are the same: between them only pulses and halos move.
final class ProjectGraphCache {
    private struct Key: Equatable {
        let second: Double
        let size: CGSize
        let metrics: DispatchGraphLayout.Metrics
        let tasks: [ProjectTask]
    }

    private var key: Key?
    private(set) var layout: DispatchGraphLayout?
    private(set) var tasks: [String: ProjectTask] = [:]

    func layout(of all: [ProjectTask], now: Date, size: CGSize, metrics: DispatchGraphLayout.Metrics) -> DispatchGraphLayout {
        let second = now.timeIntervalSince1970.rounded(.down)
        let new = Key(second: second, size: size, metrics: metrics, tasks: all)
        if let layout, key == new { return layout }
        let made = DispatchGraphLayout.make(tasks: all, now: Date(timeIntervalSince1970: second), size: size, metrics: metrics)
        key = new
        layout = made
        tasks = Dictionary(all.map { ($0.id, $0) }, uniquingKeysWith: { _, b in b })
        return made
    }
}

/// The graph's drawing and its clock. Frames run only while it is on screen, in front, and something works or waits;
/// otherwise it stands still and is drawn again every half minute.
struct ProjectGraphStage: View {
    let project: Project
    let metrics: DispatchGraphLayout.Metrics
    let cache: ProjectGraphCache
    /// The others step back behind this task.
    var focused: String? = nil

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.scenePhase) private var scenePhase
    @State private var visible = true
    @State private var events = ProjectGraphEvents()
    @State private var played = 0
    /// Offline, time stops where the board does.
    @State private var staleSince: Date?

    /// Halos and glows reach past the lanes.
    private var bleed: CGFloat { metrics.hasTicks ? 12 : 4 }

    private struct Marks: Equatable {
        let project: String
        let open: Set<String>
        let done: Set<String>
        let report: String?
    }

    private var marks: Marks {
        let done = project.tasks.filter { $0.status == .done }.map(\.id)
        let open = project.tasks.filter { $0.status != .done }.map(\.id)
        return Marks(project: project.id, open: Set(open), done: Set(done), report: project.reports.first?.id)
    }

    private var live: Bool {
        guard visible, scenePhase == .active, !reduceMotion, staleSince == nil else { return false }
        #if os(iOS)
        if IOSPowerPolicy.shared.pauseAmbientAnimations { return false }
        #endif
        let c = project.coordinator
        return !events.isEmpty || c.running || c.pending > 0 || project.tasks.contains { $0.status == .waitingOnYou || ($0.status == .working && $0.running) }
    }

    private var frameInterval: Double {
        let wanted: Double = metrics.hasTicks ? 1.0 / 30 : 1.0 / 20
        #if os(iOS)
        return max(wanted, IOSPowerPolicy.shared.ambientFrameInterval)
        #else
        return wanted
        #endif
    }

    var body: some View {
        let stale = ProjectsModel.shared.isStale
        clocked
            .saturation(stale ? 0.3 : 1)
            .onAppear { visible = true }
            .onDisappear { visible = false }
            .onScrollVisibilityChange(threshold: 0.01) { visible = $0 }
            .onChange(of: stale, initial: true) { _, now in staleSince = now ? Date() : nil }
            .onChange(of: marks) { old, new in play(old, new) }
            .task(id: played) {
                guard played > 0 else { return }
                try? await Task.sleep(for: .seconds(Shimmer.period + 0.1))
                if !Task.isCancelled { events = ProjectGraphEvents() }
            }
    }

    @ViewBuilder private var clocked: some View {
        if live {
            TimelineView(.animation(minimumInterval: frameInterval, paused: false)) { tl in layers(tl.date, live: true) }
        } else {
            TimelineView(.periodic(from: .now, by: 30)) { tl in layers(staleSince ?? tl.date, live: false) }
        }
    }

    private func layers(_ now: Date, live: Bool) -> some View {
        ZStack {
            canvas(now, live: live, only: nil)
                .opacity(focused == nil ? 1 : 0.4)
            if let focused {
                canvas(now, live: live, only: focused)
                    .transition(.opacity)
            }
        }
        .animation(Motion.quick, value: focused)
    }

    private func canvas(_ now: Date, live: Bool, only: String?) -> some View {
        let bleed = self.bleed
        let icons: [String] = metrics.hasTicks ? Array(Set(project.tasks.map(\.agent))).sorted() : []
        return Canvas { ctx, size in
            let inner = CGSize(width: size.width - bleed * 2, height: size.height - bleed * 2)
            guard inner.width > 40, inner.height > 20 else { return }
            let layout = cache.layout(of: project.tasks, now: now, size: inner, metrics: metrics)
            ctx.translateBy(x: bleed, y: bleed)
            ProjectGraphPainter(project: project, tasks: cache.tasks, layout: layout, now: now, events: events, live: live,
                                reduceMotion: reduceMotion, only: only).paint(ctx)
        } symbols: {
            ForEach(icons, id: \.self) { agent in AgentIcon(agent: agent, size: 10).tag(agent) }
        }
        .padding(-bleed)
        .allowsHitTesting(false)
    }

    private func play(_ old: Marks, _ new: Marks) {
        guard old.project == new.project else { events = ProjectGraphEvents(); return }
        guard visible, !reduceMotion else { return }
        var next = events
        let now = Date()
        for id in new.open.subtracting(old.open).subtracting(old.done) { next.grown[id] = now }
        for id in new.done.intersection(old.open) { next.merged[id] = now }
        if let report = new.report, report != old.report { next.reported = now }
        if new.open.isEmpty, !old.open.isEmpty, !new.done.isEmpty { next.finished = now }
        guard next != events else { return }
        events = next
        played += 1
    }
}
