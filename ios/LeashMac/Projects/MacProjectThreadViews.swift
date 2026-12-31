import SwiftUI

/// Coordinate space shared by the thread host layer, task rows, and coordinator capsule inside `MacProjectColumns`.
enum MacProjectThreadSpace {
    static let name = "macProjectThreadStage"
}

/// Animatable collapsible wrapper for a newly dispatched task row: reports 0 height while the thread is in flight
/// (still measuring its child's natural height so target anchors resolve on Frame 0), then smoothly opens its gap
/// `0.22 s` before landing so the target row stands still when the thread arrives. Zero-overhead passthrough at rest.
struct MacThreadRevealLayout: Layout, Animatable {
    var progress: CGFloat

    var animatableData: CGFloat {
        get { progress }
        set { progress = newValue }
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        guard let child = subviews.first else { return .zero }
        let natural = child.sizeThatFits(proposal)
        if progress >= 0.999 { return natural }
        return CGSize(width: natural.width, height: natural.height * max(0, progress))
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        guard let child = subviews.first else { return }
        if progress >= 0.999 {
            child.place(at: bounds.origin, anchor: .topLeading, proposal: ProposedViewSize(width: bounds.width, height: bounds.height))
        } else {
            child.place(at: bounds.origin, anchor: .topLeading, proposal: ProposedViewSize(width: bounds.width, height: nil))
        }
    }
}

/// Wraps one task row in `MacProjectTaskList` or `MacProjectOverview` to report its anchor geometry, stage its
/// gap-opening and Reduce Motion wash, and stay zero-cost at rest.
struct MacProjectThreadRowSlot<Content: View>: View {
    let taskId: String
    let iconOffset: CGPoint
    @ViewBuilder let content: () -> Content

    @Environment(\.macProjectThreads) private var threads
    @Environment(\.colorScheme) private var scheme
    @State private var naturalHeight: CGFloat = 0
    @State private var lastSlotFrame: CGRect = .zero
    @State private var washOpacity: Double = 0
    @State private var washAgent: String = "claude"

    var body: some View {
        let entrance = threads?.taskEntrance(for: taskId)
        let departure = threads?.taskDeparture(for: taskId)
        let progress: CGFloat = entrance.map { $0.gapOpen ? 1 : 0 } ?? 1
        let isHidden = entrance != nil && entrance?.landed == false

        MacThreadRevealLayout(progress: progress) {
            content()
                .background {
                    if washOpacity > 0.001 {
                        RadialGradient(
                            colors: [AgentAura.color(for: washAgent), AgentAura.color(for: washAgent).opacity(0.55), .clear],
                            center: .leading,
                            startRadius: 2,
                            endRadius: 240
                        )
                        .opacity(washOpacity)
                        .allowsHitTesting(false)
                    }
                }
                .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { h in
                    if h > 1 {
                        naturalHeight = h
                        if let threads, lastSlotFrame.width > 1 {
                            threads.reportRowGeometry(
                                MacProjectThreadCoordinator.RowGeometry(slotFrame: lastSlotFrame, naturalHeight: h, iconOffset: iconOffset),
                                for: taskId
                            )
                        }
                    }
                }
        }
        .clipped(antialiased: false)
        .opacity(isHidden ? 0 : 1)
        .animation(entrance?.reduceMotion == true ? .easeOut(duration: MacProjectThreadSpec.Entrance.reduceMotionFade) : nil, value: isHidden)
        .allowsHitTesting(!isHidden)
        .onGeometryChange(for: CGRect.self) { $0.frame(in: .named(MacProjectThreadSpace.name)) } action: { rect in
            lastSlotFrame = rect
            guard let threads else { return }
            let h = naturalHeight > 1 ? naturalHeight : rect.height
            threads.reportRowGeometry(
                MacProjectThreadCoordinator.RowGeometry(slotFrame: rect, naturalHeight: h, iconOffset: iconOffset),
                for: taskId
            )
        }
        .onDisappear {
            threads?.reportRowGeometry(nil, for: taskId)
        }
        .onChange(of: entrance?.landed) { _, landed in
            guard let entrance, entrance.reduceMotion, landed == true else { return }
            triggerWash(agent: entrance.agent)
        }
        .onChange(of: departure?.id) { _, _ in
            guard let departure, departure.reduceMotion else { return }
            triggerWash(agent: departure.agent)
        }
    }

    private func triggerWash(agent: String) {
        washAgent = agent
        let peak = scheme == .dark ? 0.11 : 0.075
        withAnimation(.easeOut(duration: 0.14)) { washOpacity = peak }
        Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(220))
            withAnimation(.easeOut(duration: 0.42)) { washOpacity = 0 }
        }
    }
}

/// Applies the Variant A landing spring (`scale 0.35 -> 1`, `duration 0.42 s`, `bounce 0.06`) and return-departure
/// subtle `-2.2 pt` tug to a task row's leading `AgentIcon`. Identity passthrough at rest.
struct MacThreadIconEntranceModifier: ViewModifier {
    let taskId: String
    @Environment(\.macProjectThreads) private var threads
    @State private var appeared = false
    @State private var tugX: CGFloat = 0

    func body(content: Content) -> some View {
        let entrance = threads?.taskEntrance(for: taskId)
        let departure = threads?.taskDeparture(for: taskId)
        let activeScale: CGFloat = {
            guard let entrance, !entrance.reduceMotion else { return 1 }
            return appeared ? 1 : MacProjectThreadSpec.Entrance.iconStartScale
        }()
        let activeOpacity: Double = {
            guard let entrance else { return 1 }
            return appeared ? 1 : 0
        }()

        content
            .scaleEffect(activeScale)
            .opacity(activeOpacity)
            .offset(x: tugX)
            .onChange(of: entrance?.landed, initial: true) { _, landed in
                guard let entrance else { appeared = false; return }
                if landed == true {
                    if entrance.reduceMotion {
                        withAnimation(.easeOut(duration: MacProjectThreadSpec.Entrance.reduceMotionFade)) { appeared = true }
                    } else {
                        withAnimation(.spring(duration: MacProjectThreadSpec.Entrance.rowSpringDuration,
                                              bounce: MacProjectThreadSpec.Entrance.rowSpringBounce)) { appeared = true }
                    }
                } else {
                    appeared = false
                }
            }
            .onChange(of: departure?.id) { _, _ in
                guard let departure, !departure.reduceMotion else { return }
                withAnimation(.easeOut(duration: MacProjectThreadSpec.Returning.tugDuration * 0.45)) {
                    tugX = MacProjectThreadSpec.Returning.tugOffset
                }
                Task { @MainActor in
                    try? await Task.sleep(for: .milliseconds(110))
                    withAnimation(.easeInOut(duration: MacProjectThreadSpec.Returning.tugDuration * 0.55)) {
                        tugX = 0
                    }
                }
            }
    }
}

/// Applies the Variant A landing slide (`-9 pt -> 0`, staggered `0.04 + 0.035 * line`) to a task row's text block.
struct MacThreadWordsEntranceModifier: ViewModifier {
    let taskId: String
    let lineIndex: Int
    @Environment(\.macProjectThreads) private var threads
    @State private var appeared = false

    func body(content: Content) -> some View {
        let entrance = threads?.taskEntrance(for: taskId)
        let offsetX: CGFloat = {
            guard let entrance, !entrance.reduceMotion else { return 0 }
            return appeared ? 0 : MacProjectThreadSpec.Entrance.textSlideX
        }()
        let opacity: Double = {
            guard let entrance else { return 1 }
            return appeared ? 1 : 0
        }()

        content
            .offset(x: offsetX)
            .opacity(opacity)
            .onChange(of: entrance?.landed, initial: true) { _, landed in
                guard let entrance else { appeared = false; return }
                if landed == true {
                    if entrance.reduceMotion {
                        withAnimation(.easeOut(duration: MacProjectThreadSpec.Entrance.reduceMotionFade)) { appeared = true }
                    } else {
                        let delay = MacProjectThreadSpec.Entrance.textBaseDelay + Double(lineIndex) * MacProjectThreadSpec.Entrance.textLineStagger
                        withAnimation(.spring(duration: MacProjectThreadSpec.Entrance.rowSpringDuration,
                                              bounce: MacProjectThreadSpec.Entrance.rowSpringBounce * 0.6).delay(delay)) {
                            appeared = true
                        }
                    }
                } else {
                    appeared = false
                }
            }
    }
}

/// GPU-composited radial reveal mask for the 「任务动态」 card: animates a `Circle` scale from the landing edge so
/// Core Animation runs the reveal on the render server without per-frame SwiftUI `Shape` rebuilds.
private struct MacThreadCardRadialMask: View {
    let fraction: CGFloat
    let portrait: Bool

    var body: some View {
        GeometryReader { geo in
            let radius = hypot(geo.size.width, geo.size.height) + 24
            let diameter = max(1, radius * 2)
            let center = portrait
                ? CGPoint(x: min(20, geo.size.width * 0.25), y: 0)
                : CGPoint(x: geo.size.width, y: min(21, geo.size.height * 0.5))
            Circle()
                .fill(.white)
                .frame(width: diameter, height: diameter)
                .scaleEffect(max(0.001, fraction))
                .position(center)
        }
    }
}

/// Stages a live 「任务动态」 `ProjectNoteRow` until its return thread lands, then opens it from the landing edge.
/// Identity passthrough when not staged (or outside a Mac project workspace).
struct MacThreadCardEntranceModifier: ViewModifier {
    let messageId: UUID
    @Environment(\.macProjectThreads) private var threads
    @State private var clipFraction: CGFloat = 0
    @State private var scale: CGFloat = MacProjectThreadSpec.Entrance.cardScaleFrom
    @State private var opacity: Double = 0

    func body(content: Content) -> some View {
        if let entrance = threads?.cardEntrance(for: messageId) {
            Group {
                if entrance.reduceMotion {
                    content.opacity(opacity)
                } else {
                    content
                        .mask { MacThreadCardRadialMask(fraction: clipFraction, portrait: entrance.portrait) }
                        .scaleEffect(scale, anchor: entrance.portrait ? .topLeading : .trailing)
                        .opacity(opacity)
                }
            }
            .onChange(of: entrance.landed, initial: true) { _, landed in
                if landed {
                    if entrance.reduceMotion {
                        withAnimation(.easeOut(duration: MacProjectThreadSpec.Entrance.reduceMotionFade)) {
                            opacity = 1
                        }
                    } else {
                        withAnimation(.easeOut(duration: MacProjectThreadSpec.Entrance.cardFadeDuration)) {
                            opacity = 1
                        }
                        withAnimation(.spring(duration: MacProjectThreadSpec.Entrance.cardClipDuration,
                                              bounce: MacProjectThreadSpec.Entrance.cardClipBounce)) {
                            clipFraction = 1
                        }
                        withAnimation(.spring(duration: MacProjectThreadSpec.Entrance.rowSpringDuration,
                                              bounce: MacProjectThreadSpec.Entrance.cardScaleBounce)) {
                            scale = 1
                        }
                    }
                } else {
                    clipFraction = 0
                    scale = MacProjectThreadSpec.Entrance.cardScaleFrom
                    opacity = 0
                }
            }
        } else {
            content
        }
    }
}

/// Reports the live telemetry capsule anchor into the enclosing Mac project workspace (and shows the subtle Reduce Motion
/// capsule ring pulse when a task is dispatched with Reduce Motion enabled). Passthrough outside Mac project pages.
struct MacThreadCapsuleAnchorModifier: ViewModifier {
    let sessionId: String
    @Environment(\.macProjectThreads) private var threads
    @State private var tintOpacity: Double = 0
    @State private var tintAgent: String = "claude"

    func body(content: Content) -> some View {
        if let threads {
            content
                .overlay {
                    if tintOpacity > 0.001 {
                        Capsule()
                            .strokeBorder(AgentAura.color(for: tintAgent).opacity(tintOpacity), lineWidth: 1.25)
                            .allowsHitTesting(false)
                    }
                }
                .onGeometryChange(for: CGRect.self) { $0.frame(in: .named(MacProjectThreadSpace.name)) } action: { rect in
                    threads.reportCapsuleFrame(rect, for: sessionId)
                }
                .onDisappear {
                    threads.reportCapsuleFrame(nil, for: sessionId)
                }
                .onChange(of: threads.capsuleTint?.id) { _, _ in
                    guard let pulse = threads.capsuleTint else { return }
                    tintAgent = pulse.agent
                    withAnimation(.easeOut(duration: 0.12)) { tintOpacity = 0.62 }
                    Task { @MainActor in
                        try? await Task.sleep(for: .milliseconds(200))
                        withAnimation(.easeOut(duration: 0.35)) { tintOpacity = 0 }
                    }
                }
        } else {
            content
        }
    }
}

extension View {
    func macThreadRowIcon(_ taskId: String) -> some View {
        modifier(MacThreadIconEntranceModifier(taskId: taskId))
    }

    func macThreadRowWords(_ taskId: String, line: Int = 0) -> some View {
        modifier(MacThreadWordsEntranceModifier(taskId: taskId, lineIndex: line))
    }

    func macThreadCardEntrance(_ messageId: UUID) -> some View {
        modifier(MacThreadCardEntranceModifier(messageId: messageId))
    }

    func macThreadCapsuleAnchor(sessionId: String) -> some View {
        modifier(MacThreadCapsuleAnchorModifier(sessionId: sessionId))
    }
}
