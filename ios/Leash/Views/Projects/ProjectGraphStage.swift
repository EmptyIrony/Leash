import SwiftUI
#if os(macOS)
import AppKit
#else
import UIKit
#endif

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
    @Environment(\.isWindowVisible) private var windowVisible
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

    private var canAnimate: Bool {
        guard visible, windowVisible, scenePhase == .active, !reduceMotion, staleSince == nil else { return false }
        #if os(iOS)
        if IOSPowerPolicy.shared.pauseAmbientAnimations { return false }
        #endif
        return true
    }

    /// Short geometry transitions (0.7s grow / finish / lane shift) drive the full canvas; steady-state running breath
    /// runs on Core Animation GPU layers over a static canvas updated only on the 15s/30s layout clock.
    private var isTransitioning: Bool { canAnimate && !events.isEmpty }
    private var shouldBreathe: Bool { canAnimate && events.isEmpty && hasRunning }

    private var frameInterval: Double? {
        #if os(iOS)
        return IOSPowerPolicy.shared.isEcoMode ? IOSPowerPolicy.shared.ambientFrameInterval : nil
        #else
        return nil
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
        if isTransitioning {
            TimelineView(.animation(minimumInterval: frameInterval, paused: false)) { tl in
                canvas(tl.date, live: true, omitBreathingHeads: false)
            }
        } else {
            let breathe = shouldBreathe
            TimelineView(.periodic(from: .now, by: hasRunning ? 15 : 30)) { tl in
                let at = staleSince ?? tl.date
                canvas(at, live: false, omitBreathingHeads: breathe)
                    .overlay {
                        if breathe {
                            ProjectGraphBreathingHeads(
                                project: project, metrics: metrics, cache: cache, now: at, focused: focused,
                                dark: colorScheme == .dark, highContrast: colorSchemeContrast == .increased,
                                differentiateWithoutColor: differentiateWithoutColor
                            )
                            .allowsHitTesting(false)
                        }
                    }
            }
        }
    }

    private func canvas(_ now: Date, live: Bool, omitBreathingHeads: Bool) -> some View {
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
                highContrast: highContrast, differentiateWithoutColor: differentiateWithoutColor, focused: focused,
                omitBreathingHeads: omitBreathingHeads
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

/// Core Animation GPU overlay for the breathing head ring (hero) or disc (compact) of actively running tasks.
/// Animates opacity directly on CAShapeLayers with zero per-frame SwiftUI layout, Canvas redraws, or CPU wakeups.
private struct ProjectGraphBreathingHeads {
    let project: Project
    let metrics: DispatchGraphLayout.Metrics
    let cache: ProjectGraphCache
    let now: Date
    let focused: String?
    let dark: Bool
    let highContrast: Bool
    let differentiateWithoutColor: Bool

    final class Coordinator {
        private struct Spec: Equatable {
            let lane: Int
            let lo: Float
            let hi: Float
        }

        private var layers: [String: CAShapeLayer] = [:]
        private var specs: [String: Spec] = [:]

        @MainActor func sync(in host: CALayer, size: CGSize, scale: CGFloat, model: ProjectGraphBreathingHeads) {
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            defer { CATransaction.commit() }

            guard size.width > 40, size.height > 20 else {
                for l in layers.values { l.removeFromSuperlayer() }
                layers.removeAll()
                specs.removeAll()
                return
            }

            let layout = model.cache.resolved(of: model.project.tasks, now: model.now, size: size, metrics: model.metrics,
                                              dark: model.dark, highContrast: model.highContrast, focused: model.focused)
            let isHero = model.metrics.hasTicks
            let r = model.metrics.headRadius
            let hex = model.dark ? LeashPalette.running.dark : LeashPalette.running.light
            let cgColor = CGColor(srgbRed: CGFloat((hex >> 16) & 0xFF) / 255,
                                  green: CGFloat((hex >> 8) & 0xFF) / 255,
                                  blue: CGFloat(hex & 0xFF) / 255, alpha: 1)

            var activeIds = Set<String>()
            for b in layout.branches.reversed() {
                guard let t = model.cache.tasks[b.id], t.status == .working, t.running else { continue }
                activeIds.insert(b.id)
                let layer = layers[b.id] ?? {
                    let s = CAShapeLayer()
                    s.contentsScale = scale
                    host.addSublayer(s)
                    layers[b.id] = s
                    return s
                }()
                if layer.contentsScale != scale { layer.contentsScale = scale }

                let selected = model.focused == b.id
                let dimmed = model.focused != nil && !selected
                let baseStrength = (selected ? 1.0 : ProjectGraphPainter.workStrength(t.status, highContrast: model.highContrast))
                    * (dimmed ? (model.highContrast ? 0.60 : 0.50) : 1.0)
                let at = CGPoint(x: b.head, y: b.y)

                if isHero {
                    let rw: CGFloat = (selected || model.differentiateWithoutColor) ? 1.85 : 1.4
                    let rad = r - rw / 2
                    layer.path = CGPath(ellipseIn: CGRect(x: at.x - rad, y: at.y - rad, width: rad * 2, height: rad * 2), transform: nil)
                    layer.fillColor = nil
                    layer.strokeColor = cgColor
                    layer.lineWidth = rw
                    layer.lineDashPattern = t.handoff == nil ? nil : [2.5, 2]
                } else {
                    layer.path = CGPath(ellipseIn: CGRect(x: at.x - r, y: at.y - r, width: r * 2, height: r * 2), transform: nil)
                    layer.fillColor = cgColor
                    layer.strokeColor = nil
                    layer.lineWidth = 0
                    layer.lineDashPattern = nil
                }

                let hi = Float(baseStrength)
                let lo = Float(baseStrength * 0.86)
                layer.opacity = hi
                let spec = Spec(lane: b.lane, lo: lo, hi: hi)
                if specs[b.id] != spec || layer.animation(forKey: "leash.breath") == nil {
                    specs[b.id] = spec
                    let anim = CABasicAnimation(keyPath: "opacity")
                    anim.fromValue = lo
                    anim.toValue = hi
                    anim.duration = Double.pi / 2.4
                    anim.autoreverses = true
                    anim.repeatCount = .infinity
                    anim.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
                    anim.beginTime = CACurrentMediaTime() - Double(b.lane) * 0.9 / 2.4
                    anim.isRemovedOnCompletion = false
                    layer.add(anim, forKey: "leash.breath")
                }
            }

            for id in Array(layers.keys) where !activeIds.contains(id) {
                layers.removeValue(forKey: id)?.removeFromSuperlayer()
                specs.removeValue(forKey: id)
            }
        }
    }

    func makeCoordinator() -> Coordinator { Coordinator() }
}

#if os(macOS)
extension ProjectGraphBreathingHeads: NSViewRepresentable {
    final class HostView: NSView {
        var onLayout: (() -> Void)?
        override var isFlipped: Bool { true }
        override func hitTest(_ point: NSPoint) -> NSView? { nil }
        override init(frame: NSRect) {
            super.init(frame: frame)
            wantsLayer = true
        }
        required init?(coder: NSCoder) { nil }
        override func layout() {
            super.layout()
            onLayout?()
        }
        override func viewDidChangeBackingProperties() {
            super.viewDidChangeBackingProperties()
            onLayout?()
        }
    }

    func makeNSView(context: Context) -> HostView { HostView(frame: .zero) }

    func updateNSView(_ nsView: HostView, context: Context) {
        let coord = context.coordinator
        let snapshot = self
        nsView.onLayout = { [weak nsView] in
            guard let nsView, let host = nsView.layer else { return }
            let scale = nsView.window?.backingScaleFactor ?? NSScreen.main?.backingScaleFactor ?? 2
            coord.sync(in: host, size: nsView.bounds.size, scale: scale, model: snapshot)
        }
        if let host = nsView.layer {
            let scale = nsView.window?.backingScaleFactor ?? NSScreen.main?.backingScaleFactor ?? 2
            coord.sync(in: host, size: nsView.bounds.size, scale: scale, model: self)
        }
    }
}
#else
extension ProjectGraphBreathingHeads: UIViewRepresentable {
    final class HostView: UIView {
        var onLayout: (() -> Void)?
        override init(frame: CGRect) {
            super.init(frame: frame)
            isUserInteractionEnabled = false
            backgroundColor = .clear
        }
        required init?(coder: NSCoder) { nil }
        override func layoutSubviews() {
            super.layoutSubviews()
            onLayout?()
        }
    }

    func makeUIView(context: Context) -> HostView { HostView(frame: .zero) }

    func updateUIView(_ uiView: HostView, context: Context) {
        let coord = context.coordinator
        let snapshot = self
        uiView.onLayout = { [weak uiView] in
            guard let uiView else { return }
            let scale = uiView.traitCollection.displayScale > 0 ? uiView.traitCollection.displayScale : 2
            coord.sync(in: uiView.layer, size: uiView.bounds.size, scale: scale, model: snapshot)
        }
        let scale = uiView.traitCollection.displayScale > 0 ? uiView.traitCollection.displayScale : 2
        coord.sync(in: uiView.layer, size: uiView.bounds.size, scale: scale, model: self)
    }
}
#endif
