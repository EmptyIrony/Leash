import SwiftUI

/// Caches the pure layout and precomputed longitudinal gradient stops while minute/second bucket, size, tasks,
/// appearance, and selection stay unchanged, keeping scrolling in a List essentially free.
final class ProjectGraphCache {
    private struct Key: Equatable {
        let bucket: Double
        let size: CGSize
        let metrics: DispatchGraphLayout.Metrics
        let tasks: [ProjectTask]
        let dark: Bool
        let highContrast: Bool
        let focused: String?
    }

    private var key: Key?
    private(set) var layout: DispatchGraphLayout?
    private(set) var tasks: [String: ProjectTask] = [:]
    private(set) var stops: [String: [Gradient.Stop]] = [:]

    func resolved(of all: [ProjectTask], now: Date, size: CGSize, metrics: DispatchGraphLayout.Metrics,
                  dark: Bool, highContrast: Bool, focused: String?) -> DispatchGraphLayout {
        // Bucket to 15-second steps so scrolling / running breath never recomputes layout or gradient stops per frame.
        let bucket = (now.timeIntervalSince1970 / 15).rounded(.down) * 15
        let new = Key(bucket: bucket, size: size, metrics: metrics, tasks: all, dark: dark, highContrast: highContrast, focused: focused)
        if let layout, key == new { return layout }
        let made = DispatchGraphLayout.make(tasks: all, now: Date(timeIntervalSince1970: bucket), size: size, metrics: metrics)
        let map = Dictionary(all.map { ($0.id, $0) }, uniquingKeysWith: { _, b in b })
        var builtStops: [String: [Gradient.Stop]] = [:]
        builtStops.reserveCapacity(made.branches.count)
        for b in made.branches {
            guard let t = map[b.id] else { continue }
            let selected = focused == b.id
            let dimmed = focused != nil && !selected
            builtStops[b.id] = ProjectGraphPainter.makeStops(
                task: t, branch: b, axis: made.axis, dark: dark, highContrast: highContrast, dimmed: dimmed, selected: selected
            )
        }
        key = new
        layout = made
        tasks = map
        stops = builtStops
        return made
    }
}

/// The graph's drawing and its clock. Continuous animation runs ONLY when on screen, active, Reduce Motion is off,
/// and either a short transition is playing or a task is actively running; idle or scrolled-away graphs never redraw.
struct ProjectGraphStage: View {
    let project: Project
    let metrics: DispatchGraphLayout.Metrics
    let cache: ProjectGraphCache
    var focused: String? = nil

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.accessibilityDifferentiateWithoutColor) private var differentiateWithoutColor
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.colorSchemeContrast) private var colorSchemeContrast
    @Environment(\.scenePhase) private var scenePhase
    @State private var visible = true
    @State private var events = ProjectGraphEvents()
    @State private var played = 0
    /// Offline, time stops where the board does.
    @State private var staleSince: Date?

    private struct Marks: Equatable {
        let project: String
        let openOrder: [String]
        let done: Set<String>
    }

    private var marks: Marks {
        let plan = DispatchGraphLayout.Plan(tasks: project.tasks, now: Date(), metrics: metrics)
        return Marks(project: project.id, openOrder: plan.open.map(\.id), done: Set(plan.done.map(\.id)))
    }

    private var hasRunning: Bool {
        project.tasks.contains { $0.status == .working && $0.running }
    }

    private var live: Bool {
        guard visible, scenePhase == .active, !reduceMotion, staleSince == nil else { return false }
        #if os(iOS)
        if IOSPowerPolicy.shared.pauseAmbientAnimations { return false }
        #endif
        return !events.isEmpty || hasRunning
    }

    private var frameInterval: Double? {
        // Short geometry transitions run at the display's own rate; running breath uses the ambient 30 fps rate.
        #if os(iOS)
        if !events.isEmpty { return IOSPowerPolicy.shared.isEcoMode ? IOSPowerPolicy.shared.ambientFrameInterval : nil }
        return IOSPowerPolicy.shared.ambientFrameInterval
        #else
        return !events.isEmpty ? nil : (1.0 / 30)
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
                try? await Task.sleep(for: .seconds(ProjectGraphEvents.drawTime + 0.08))
                if !Task.isCancelled { events.prune(at: Date()) }
            }
    }

    @ViewBuilder private var clocked: some View {
        if live {
            TimelineView(.animation(minimumInterval: frameInterval, paused: false)) { tl in canvas(tl.date, live: true) }
        } else {
            TimelineView(.periodic(from: .now, by: 30)) { tl in canvas(staleSince ?? tl.date, live: false) }
        }
    }

    private func canvas(_ now: Date, live: Bool) -> some View {
        let dark = colorScheme == .dark
        let highContrast = colorSchemeContrast == .increased
        let icons: [String] = metrics.hasIcons ? Array(Set(project.tasks.map(\.agent))).sorted() : []
        return Canvas { ctx, size in
            guard size.width > 40, size.height > 20 else { return }
            let layout = cache.resolved(of: project.tasks, now: now, size: size, metrics: metrics,
                                        dark: dark, highContrast: highContrast, focused: focused)
            ProjectGraphPainter(
                project: project, tasks: cache.tasks, layout: layout, stops: cache.stops, now: now,
                events: events, live: live, reduceMotion: reduceMotion, dark: dark,
                highContrast: highContrast, differentiateWithoutColor: differentiateWithoutColor, focused: focused
            ).paint(ctx)
        } symbols: {
            ForEach(icons, id: \.self) { agent in AgentIcon(agent: agent, size: 8.5).tag("agent:" + agent) }
            if metrics.hasIcons {
                Image(systemName: "hand.raised.fill").font(.system(size: 9, weight: .semibold)).foregroundStyle(Theme.attention).tag("wait:permission")
                Image(systemName: "signpost.right.and.left.fill").font(.system(size: 9, weight: .semibold)).foregroundStyle(Theme.attention).tag("wait:decision")
                Image(systemName: "questionmark.bubble.fill").font(.system(size: 9, weight: .semibold)).foregroundStyle(Theme.attention).tag("wait:question")
                Image(systemName: "exclamationmark.triangle.fill").font(.system(size: 9, weight: .semibold)).foregroundStyle(Theme.danger).tag("wait:failed")
                Image(systemName: "bolt.slash.fill").font(.system(size: 9, weight: .semibold)).foregroundStyle(Theme.danger).tag("wait:agentDown")
                Image(systemName: "stop.circle.fill").font(.system(size: 9, weight: .semibold)).foregroundStyle(Theme.attention).tag("wait:stopped")
                Image(systemName: "exclamationmark.circle.fill").font(.system(size: 9, weight: .semibold)).foregroundStyle(Theme.attention).tag("wait:default")
                Image(systemName: "checkmark.circle").font(.system(size: 9, weight: .semibold)).foregroundStyle(Theme.success.opacity(0.75)).tag("review:check")
            }
        }
        .allowsHitTesting(false)
    }

    private func play(_ old: Marks, _ new: Marks) {
        guard old.project == new.project else { events = ProjectGraphEvents(); return }
        guard visible, !reduceMotion else { return }
        var next = events
        let now = Date()
        next.prune(at: now)
        let oldOpen = Set(old.openOrder)
        let newOpen = Set(new.openOrder)
        for id in newOpen.subtracting(oldOpen).subtracting(old.done) { next.grown[id] = now }
        for id in new.done.intersection(oldOpen) { next.finished[id] = now }
        // Capture previous Y for strands whose lane shifted when a new task arrived below them.
        if let prev = cache.layout {
            let prevY = Dictionary(uniqueKeysWithValues: prev.branches.map { ($0.id, $0.y) })
            for (idx, id) in new.openOrder.enumerated() where oldOpen.contains(id) {
                if let oldIdx = old.openOrder.firstIndex(of: id), oldIdx != idx, let y = prevY[id] {
                    next.shifted[id] = ProjectGraphEvents.Shift(fromY: y, at: now)
                }
            }
        }
        guard next != events else { return }
        events = next
        played += 1
    }
}
