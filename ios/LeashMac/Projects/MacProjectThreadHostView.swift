import AppKit
import QuartzCore
import SwiftUI

/// Single click-through Core Animation host layer that runs short-lived `CAShapeLayer` thread flights on the render
/// server. Zero timers, zero `TimelineView`, zero layers at rest.
struct MacProjectThreadOverlay: NSViewRepresentable {
    let coordinator: MacProjectThreadCoordinator

    func makeNSView(context: Context) -> MacProjectThreadHostView {
        let view = MacProjectThreadHostView()
        coordinator.attach(hostView: view)
        return view
    }

    func updateNSView(_ view: MacProjectThreadHostView, context: Context) {
        coordinator.attach(hostView: view)
    }

    static func dismantleNSView(_ view: MacProjectThreadHostView, coordinator: ()) {
        view.cancelAll()
    }
}

final class MacProjectThreadHostView: NSView {
    private static let noActions: [String: CAAction] = [
        "bounds": NSNull(),
        "position": NSNull(),
        "path": NSNull(),
        "fillColor": NSNull(),
        "opacity": NSNull(),
        "hidden": NSNull(),
    ]

    private struct ActiveFlight {
        let id: UUID
        let layer: CAShapeLayer
        let color: Color
    }

    private var active: [UUID: ActiveFlight] = [:]
    /// Test-only: keeps active flight layers attached when temporarily moved to an off-screen `CARenderer`.
    var preservesFlightsWhenDetached = false
    /// Test-only: overrides the flight animation's `beginTime` and `removeOnCompletion` for controlled-clock rendering.
    var testLaunchClock: (() -> CFTimeInterval)? = nil

    /// Matches SwiftUI's top-left origin so anchors and `tableView.rect(ofRow:)` convert without manual Y flips.
    override var isFlipped: Bool { true }

    /// Strictly click-through: never intercepts mouse events, drags, or scroll gestures.
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    /// Invisible to VoiceOver and accessibility navigation.
    override func isAccessibilityElement() -> Bool { false }

    /// Number of currently live `CAShapeLayer`s in the host tree (zero at rest).
    var activeFlightCount: Int { active.count }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        layer?.masksToBounds = true
        layer?.actions = Self.noActions
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { nil }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        guard let window else {
            if !preservesFlightsWhenDetached { cancelAll() }
            return
        }
        layer?.contentsScale = window.backingScaleFactor
        for entry in active.values {
            entry.layer.contentsScale = window.backingScaleFactor
        }
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        guard !active.isEmpty else { return }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        for entry in active.values {
            entry.layer.fillColor = resolvedCGColor(entry.color)
        }
        CATransaction.commit()
    }

    override func layout() {
        super.layout()
        guard !active.isEmpty else { return }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        for entry in active.values {
            entry.layer.frame = bounds
        }
        CATransaction.commit()
    }

    /// Adds one short-lived `CAShapeLayer` driven solely by GPU keyframe animations, then removes it on completion.
    /// `beginTime` defaults to `CACurrentMediaTime() + delay`; pass an explicit media time for deterministic rendering.
    @discardableResult
    func launch(
        flight: MacProjectThreadFlight,
        color: Color,
        delay: CFTimeInterval = 0,
        beginTime explicitBeginTime: CFTimeInterval? = nil,
        removeOnCompletion: Bool = true
    ) -> UUID? {
        guard let root = layer else { return nil }
        let keyframes = flight.makeKeyframes()
        let id = UUID()

        let shape = CAShapeLayer()
        shape.frame = bounds
        shape.contentsScale = window?.backingScaleFactor ?? NSScreen.main?.backingScaleFactor ?? 2
        shape.actions = Self.noActions
        shape.fillColor = resolvedCGColor(color)
        shape.strokeColor = nil
        shape.opacity = 0
        shape.path = keyframes.paths.first

        let pathAnim = CAKeyframeAnimation(keyPath: "path")
        pathAnim.values = keyframes.paths
        pathAnim.keyTimes = keyframes.keyTimes
        pathAnim.calculationMode = .linear

        let opacityAnim = CAKeyframeAnimation(keyPath: "opacity")
        opacityAnim.values = keyframes.alphas
        opacityAnim.keyTimes = keyframes.keyTimes
        opacityAnim.calculationMode = .linear

        let resolvedBeginTime = explicitBeginTime ?? ((testLaunchClock?() ?? CACurrentMediaTime()) + max(0, delay))
        let shouldAutoRemove = removeOnCompletion && testLaunchClock == nil

        let group = CAAnimationGroup()
        group.animations = [pathAnim, opacityAnim]
        group.duration = keyframes.duration
        group.beginTime = resolvedBeginTime
        group.fillMode = .both
        group.isRemovedOnCompletion = shouldAutoRemove

        if shouldAutoRemove {
            let delegate = FlightCleanupDelegate { [weak self] in
                MainActor.assumeIsolated {
                    self?.removeFlight(id: id)
                }
            }
            group.delegate = delegate
        }

        CATransaction.begin()
        CATransaction.setDisableActions(true)
        root.addSublayer(shape)
        shape.add(group, forKey: "leash.threadFlight")
        CATransaction.commit()

        active[id] = ActiveFlight(id: id, layer: shape, color: color)
        return id
    }

    /// Immediately cancels every active flight and leaves zero layers in the layer tree.
    func cancelAll() {
        guard !active.isEmpty else { return }
        let entries = Array(active.values)
        active.removeAll()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        for entry in entries {
            entry.layer.removeAllAnimations()
            entry.layer.removeFromSuperlayer()
        }
        CATransaction.commit()
    }

    private func removeFlight(id: UUID) {
        guard let entry = active.removeValue(forKey: id) else { return }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        entry.layer.removeAllAnimations()
        entry.layer.removeFromSuperlayer()
        CATransaction.commit()
    }

    private func resolvedCGColor(_ color: Color) -> CGColor {
        var cg = NSColor.controlAccentColor.cgColor
        effectiveAppearance.performAsCurrentDrawingAppearance {
            cg = NSColor(color).cgColor
        }
        return cg
    }
}

private final class FlightCleanupDelegate: NSObject, CAAnimationDelegate {
    private let onStop: @Sendable () -> Void

    init(onStop: @escaping @Sendable () -> Void) {
        self.onStop = onStop
    }

    func animationDidStop(_ anim: CAAnimation, finished flag: Bool) {
        onStop()
    }
}
