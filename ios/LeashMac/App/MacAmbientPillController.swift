import AppKit
import Observation
import QuartzCore
import SwiftUI

/// Controls the Alcove / Boring-Notch-inspired floating Ambient Pill panel for LeashMac.
/// Sits cleanly below the menu bar at top-center, never steals keyboard focus unless the user opens a session,
/// and observes `AppModel` state with zero idle polling.
@MainActor
@Observable
final class MacAmbientPillController {
    static let shared = MacAmbientPillController()

    static let enabledDefaultsKey = "leash.ambientPillEnabled"
    static let alwaysShowDefaultsKey = "leash.ambientPillAlwaysShow"

    var isEnabled: Bool {
        didSet {
            guard isEnabled != oldValue else { return }
            UserDefaults.standard.set(isEnabled, forKey: Self.enabledDefaultsKey)
            refreshVisibility()
        }
    }

    var alwaysShow: Bool {
        didSet {
            guard alwaysShow != oldValue else { return }
            UserDefaults.standard.set(alwaysShow, forKey: Self.alwaysShowDefaultsKey)
            refreshVisibility()
        }
    }

    private(set) var isVisible = false
    private(set) var isExpanded = false
    private(set) var isMainWindowActive = true

    @ObservationIgnored private weak var model: AppModel?
    @ObservationIgnored private var onOpenSession: ((String) -> Void)?
    @ObservationIgnored private var panel: AmbientPillPanel?
    @ObservationIgnored private var hostingView: AmbientPillHostingView<MacAmbientPillView>?
    @ObservationIgnored private var isBound = false
    @ObservationIgnored private var isObservingModel = false
    @ObservationIgnored private var observationGeneration = 0
    @ObservationIgnored private var observers: [NSObjectProtocol] = []
    @ObservationIgnored private var collapseTask: Task<Void, Never>?
    @ObservationIgnored private var shrinkPanelTask: Task<Void, Never>?
    @ObservationIgnored private var visibilityGeneration = 0

    static let expandedCardWidth: CGFloat = 336
    static let compactPillHeight: CGFloat = 32
    static let topShadowInset: CGFloat = 4
    static let bottomShadowInset: CGFloat = 18
    static let horizontalShadowInset: CGFloat = 14
    private static let topScreenMargin: CGFloat = 6
    private static let compactPanelSize = CGSize(width: 264, height: compactPillHeight + topShadowInset + bottomShadowInset)
    private static var isRunningTests: Bool { ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] != nil }

    private init() {
        let d = UserDefaults.standard
        self.isEnabled = d.object(forKey: Self.enabledDefaultsKey) == nil ? true : d.bool(forKey: Self.enabledDefaultsKey)
        self.alwaysShow = d.bool(forKey: Self.alwaysShowDefaultsKey)
    }

    /// True when the floating pill should currently be on screen given user preferences and live agent activity.
    var shouldShow: Bool {
        guard isEnabled, let model else { return false }
        if alwaysShow { return true }
        return (!model.pending.isEmpty || !model.running.isEmpty) && !isMainWindowActive
    }

    /// Binds the ambient pill to the shared `AppModel` and registers app/window focus listeners.
    func bind(model: AppModel, onOpenSession: @escaping (String) -> Void) {
        let modelChanged = self.model !== model
        self.model = model
        self.onOpenSession = onOpenSession
        self.isBound = true
        guard !Self.isRunningTests else { return }

        installWindowObserversIfNeeded()
        updateMainWindowActiveState()
        ensurePanel(for: model)
        if !isObservingModel || modelChanged {
            isObservingModel = true
            observationGeneration += 1
            observeModel(generation: observationGeneration)
        }
        refreshVisibility()
    }

    /// Toggles pinned (`alwaysShow`) mode (bound to ⌘⇧P). If the pill was disabled, enables and pins it immediately.
    @discardableResult
    func togglePinned() -> Bool {
        if !isEnabled {
            isEnabled = true
            alwaysShow = true
        } else {
            alwaysShow.toggle()
        }
        return alwaysShow
    }

    /// Deterministic state helper for visual snapshot and layout tests (never creates floating panels).
    func configureForSnapshot(visible: Bool, expanded: Bool) {
        isVisible = visible
        isExpanded = expanded
    }

    /// Updates hover expansion with a brief exit grace period so moving toward action buttons never flickers.
    func setExpanded(_ expanded: Bool, immediate: Bool = false) {
        collapseTask?.cancel()
        collapseTask = nil

        if expanded {
            guard isVisible else { return }
            shrinkPanelTask?.cancel()
            shrinkPanelTask = nil
            applyPanelFrame(expanded: true)
            hostingView?.isCompact = false
            if !isExpanded {
                withAnimation(expandAnimation) { isExpanded = true }
            }
            return
        }

        if immediate {
            shrinkPanelTask?.cancel()
            shrinkPanelTask = nil
            if isExpanded { isExpanded = false }
            hostingView?.isCompact = true
            applyPanelFrame(expanded: false)
            return
        }

        collapseTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(210))
            guard !Task.isCancelled, let self else { return }
            withAnimation(self.collapseAnimation) { self.isExpanded = false }
            self.schedulePanelShrink()
        }
    }

    /// Activates Leash, brings the main window forward, and routes to `sessionId` if provided.
    func openSession(_ sessionId: String?) {
        setExpanded(false, immediate: true)
        guard !Self.isRunningTests else {
            if let sessionId { onOpenSession?(sessionId) }
            return
        }
        if let mainWindow = NSApp.windows.first(where: { $0.canBecomeMain }) {
            if mainWindow.isMiniaturized { mainWindow.deminiaturize(nil) }
            mainWindow.makeKeyAndOrderFront(nil)
        } else {
            MacAppDelegate.openMainWindow?()
        }
        NSApp.activate(ignoringOtherApps: true)
        if let sessionId { onOpenSession?(sessionId) }
    }

    /// Recomputes visibility and frame geometry from current `AppModel` and focus state.
    func refreshVisibility() {
        guard !Self.isRunningTests else { return }
        if shouldShow {
            showPanelIfNeeded()
            if isExpanded { applyPanelFrame(expanded: true) }
        } else {
            hidePanelIfNeeded()
        }
    }

    // MARK: - Observation & Focus Tracking

    private func observeModel(generation: Int) {
        guard let model, isBound, observationGeneration == generation else {
            if observationGeneration == generation { isObservingModel = false }
            return
        }
        withObservationTracking {
            _ = model.running
            _ = model.pending
        } onChange: { [weak self] in
            Task { @MainActor [weak self] in
                guard let self, self.isBound, self.observationGeneration == generation else { return }
                self.observeModel(generation: generation)
                self.refreshVisibility()
            }
        }
    }

    private func installWindowObserversIfNeeded() {
        guard observers.isEmpty else { return }
        let center = NotificationCenter.default
        let focusEvents: [Notification.Name] = [
            NSApplication.didBecomeActiveNotification,
            NSApplication.didResignActiveNotification,
            NSWindow.didBecomeKeyNotification,
            NSWindow.didResignKeyNotification,
            NSWindow.didBecomeMainNotification,
            NSWindow.willCloseNotification,
            NSWindow.didMiniaturizeNotification,
            NSWindow.didDeminiaturizeNotification,
        ]
        for name in focusEvents {
            observers.append(center.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                Task { @MainActor [weak self] in self?.handleFocusNotification() }
            })
        }
        observers.append(center.addObserver(forName: NSApplication.didChangeScreenParametersNotification, object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self, self.isVisible else { return }
                self.applyPanelFrame(expanded: self.isExpanded)
            }
        })
    }

    private func handleFocusNotification() {
        let changed = updateMainWindowActiveState()
        if changed || isVisible != shouldShow { refreshVisibility() }
    }

    @discardableResult
    private func updateMainWindowActiveState() -> Bool {
        let active = NSApp.isActive && NSApp.windows.contains { $0.isVisible && $0.canBecomeMain && !$0.isMiniaturized }
        let changed = active != isMainWindowActive
        isMainWindowActive = active
        return changed
    }

    // MARK: - Panel Lifecycle & Geometry

    private func ensurePanel(for model: AppModel) {
        let rootView = MacAmbientPillView(controller: self, model: model)
        if let hostingView { hostingView.rootView = rootView; return }

        let panel = AmbientPillPanel(contentRect: anchoredFrame(expanded: false))
        let hosting = AmbientPillHostingView(rootView: rootView)
        hosting.autoresizingMask = [.width, .height]
        hosting.onHoverChanged = { [weak self] hovering in self?.setExpanded(hovering) }
        panel.contentView = hosting
        self.panel = panel
        self.hostingView = hosting
    }

    private func showPanelIfNeeded() {
        guard let model else { return }
        ensurePanel(for: model)
        guard let panel else { return }

        visibilityGeneration += 1
        guard !isVisible else { return }

        isVisible = true
        isExpanded = false
        hostingView?.isCompact = true

        let target = anchoredFrame(expanded: false, preferCurrentScreen: false)
        var start = target
        start.origin.y += Platform.reduceMotion ? 0 : 8
        panel.setFrame(start, display: true)
        panel.alphaValue = 0
        panel.orderFrontRegardless()

        NSAnimationContext.runAnimationGroup { ctx in
            ctx.duration = Platform.reduceMotion ? 0.14 : 0.24
            ctx.timingFunction = Self.magneticTiming
            panel.animator().alphaValue = 1
            panel.animator().setFrame(target, display: true)
        }
    }

    private func hidePanelIfNeeded() {
        guard isVisible, let panel else { return }
        collapseTask?.cancel(); collapseTask = nil
        shrinkPanelTask?.cancel(); shrinkPanelTask = nil

        isVisible = false
        isExpanded = false
        hostingView?.isCompact = true

        visibilityGeneration += 1
        let gen = visibilityGeneration
        var endFrame = panel.frame
        endFrame.origin.y += Platform.reduceMotion ? 0 : 8

        NSAnimationContext.runAnimationGroup { ctx in
            ctx.duration = Platform.reduceMotion ? 0.12 : 0.20
            ctx.timingFunction = Self.magneticTiming
            panel.animator().alphaValue = 0
            panel.animator().setFrame(endFrame, display: true)
        } completionHandler: { [weak self] in
            Task { @MainActor [weak self] in
                guard let self, self.visibilityGeneration == gen, !self.isVisible else { return }
                self.panel?.orderOut(nil)
            }
        }
    }

    private func schedulePanelShrink() {
        shrinkPanelTask?.cancel()
        shrinkPanelTask = Task { [weak self] in
            let delayMs = Platform.reduceMotion ? 140 : 480
            try? await Task.sleep(for: .milliseconds(delayMs))
            guard !Task.isCancelled, let self, !self.isExpanded else { return }
            self.hostingView?.isCompact = true
            self.applyPanelFrame(expanded: false)
        }
    }

    private func applyPanelFrame(expanded: Bool) {
        guard let panel else { return }
        let frame = anchoredFrame(expanded: expanded)
        if panel.frame != frame { panel.setFrame(frame, display: true) }
    }

    private func anchoredFrame(expanded: Bool, preferCurrentScreen: Bool = true) -> CGRect {
        let current = (preferCurrentScreen && isVisible) ? panel?.screen : nil
        let screen = current ?? NSScreen.main ?? NSScreen.screens.first
        let visible = screen?.visibleFrame ?? CGRect(x: 0, y: 0, width: 1440, height: 900)
        let size = panelSize(expanded: expanded)
        let x = round(visible.midX - size.width / 2)
        let y = round(visible.maxY - Self.topScreenMargin + Self.topShadowInset - size.height)
        return CGRect(x: x, y: y, width: size.width, height: size.height)
    }

    private func panelSize(expanded: Bool) -> CGSize {
        guard expanded else { return Self.compactPanelSize }
        let cardHeight: CGFloat = (model?.pending.isEmpty ?? true) ? 116 : 156
        return CGSize(
            width: Self.expandedCardWidth + Self.horizontalShadowInset * 2,
            height: cardHeight + Self.topShadowInset + Self.bottomShadowInset
        )
    }

    private static var magneticTiming: CAMediaTimingFunction {
        CAMediaTimingFunction(controlPoints: 0.22, 1.0, 0.36, 1.0)
    }

    private var expandAnimation: Animation {
        Platform.reduceMotion ? .easeOut(duration: 0.14) : .spring(duration: 0.40, bounce: 0.22)
    }

    private var collapseAnimation: Animation {
        Platform.reduceMotion ? .easeIn(duration: 0.12) : .spring(duration: 0.32, bounce: 0.12)
    }
}

// MARK: - Non-Activating Borderless Panel & Always-Active Hover Host

@MainActor
private final class AmbientPillPanel: NSPanel {
    init(contentRect: CGRect) {
        super.init(contentRect: contentRect, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        level = .statusBar
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        isOpaque = false
        backgroundColor = .clear
        hasShadow = false
        hidesOnDeactivate = false
        isMovableByWindowBackground = false
        isReleasedWhenClosed = false
        becomesKeyOnlyIfNeeded = true
        acceptsMouseMovedEvents = true
        appearance = NSAppearance(named: .darkAqua)
    }

    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
}

@MainActor
private final class AmbientPillHostingView<Content: View>: NSHostingView<Content> {
    var onHoverChanged: ((Bool) -> Void)?
    var isCompact = true { didSet { if oldValue != isCompact { updateTrackingAreas() } } }
    private var hoverArea: NSTrackingArea?

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let hoverArea { removeTrackingArea(hoverArea) }
        let area = NSTrackingArea(rect: activeTrackingRect(), options: [.mouseEnteredAndExited, .activeAlways], owner: self, userInfo: nil)
        addTrackingArea(area)
        hoverArea = area
    }

    override func mouseEntered(with event: NSEvent) { super.mouseEntered(with: event); onHoverChanged?(true) }
    override func mouseExited(with event: NSEvent) { super.mouseExited(with: event); onHoverChanged?(false) }

    private func activeTrackingRect() -> CGRect {
        guard bounds.width > 24, bounds.height > 20 else { return bounds }
        if isCompact {
            let bottomTrim = MacAmbientPillController.bottomShadowInset - 4
            let topTrim: CGFloat = 2
            let height = max(24, bounds.height - bottomTrim - topTrim)
            return CGRect(x: 10, y: isFlipped ? topTrim : bottomTrim, width: bounds.width - 20, height: height)
        }
        return bounds.insetBy(dx: 8, dy: 4)
    }
}
