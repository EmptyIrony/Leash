#if os(iOS)
@preconcurrency import BackgroundTasks
import SwiftUI
import UIKit

/// Unified iOS background keep-alive built solely on `BGContinuedProcessingTask`.
///
/// Whenever a user sends a prompt on iPhone, or leaves the app while any agent turn is running (including turns
/// started on Mac or Phone Use turns), Leash submits a continued processing task under the wildcard identifier
/// `$(PRODUCT_BUNDLE_IDENTIFIER).keepalive.*`. iOS displays it in the system Live Activity / Dynamic Island and keeps
/// the process alive while the simulated progress ticks forward until all running turns finish.
@MainActor
final class BackgroundKeepAlive {
    static let shared = BackgroundKeepAlive()
    static let enabledKey = "backgroundKeepAliveEnabled"

    /// Matches `$(PRODUCT_BUNDLE_IDENTIFIER).keepalive.*` in Info.plist (`BGTaskSchedulerPermittedIdentifiers`).
    static let identifierPrefix = (Bundle.main.bundleIdentifier ?? "leash") + ".keepalive"

    static var isEnabled: Bool {
        UserDefaults.standard.object(forKey: enabledKey) as? Bool ?? true
    }

    var onBegan: (() -> Void)?
    var onExpired: (() -> Void)?

    /// Identifier submitted to `BGTaskScheduler` and waiting for `began(_:id:)`.
    private var pendingIdentifier: String?
    /// Identifier of the currently executing `BGContinuedProcessingTask`.
    private var activeIdentifier: String?
    private var task: BGContinuedProcessingTask?
    private var ticker: Task<Void, Never>?
    private var desiredCopy: BackgroundKeepAliveCopy?
    private var appliedCopy: BackgroundKeepAliveCopy?

    var isActiveOrPending: Bool { task != nil || pendingIdentifier != nil }
    var isRunning: Bool { task != nil }

    func apply(
        hasRunningTurns: Bool,
        trigger: KeepAliveTrigger,
        copy: BackgroundKeepAliveCopy
    ) {
        let canSubmit = UIApplication.shared.applicationState != .background
        let action = BackgroundKeepAlivePolicy.decide(
            enabled: Self.isEnabled,
            hasRunningTurns: hasRunningTurns,
            trigger: trigger,
            isActiveOrPending: isActiveOrPending,
            canSubmitInCurrentState: canSubmit,
            copy: copy
        )
        switch action {
        case .none:
            break
        case .start(let nextCopy):
            start(copy: nextCopy)
        case .update(let nextCopy):
            update(copy: nextCopy)
        case .finish:
            finish()
        }
    }

    private func start(copy: BackgroundKeepAliveCopy) {
        guard !isActiveOrPending, UIApplication.shared.applicationState != .background else { return }
        let id = "\(Self.identifierPrefix).\(UUID().uuidString)"
        let registered = BGTaskScheduler.shared.register(forTaskWithIdentifier: id, using: DispatchQueue.main) { started in
            MainActor.assumeIsolated { BackgroundKeepAlive.shared.began(started, id: id) }
        }
        guard registered else { return }

        desiredCopy = copy
        appliedCopy = copy
        pendingIdentifier = id

        let request = BGContinuedProcessingTaskRequest(
            identifier: id,
            title: copy.title,
            subtitle: copy.subtitle
        )
        request.strategy = .queue

        #if compiler(>=6.4)
        if #available(iOS 27.0, *) {
            DispatchQueue.global(qos: .userInitiated).async {
                BGTaskScheduler.shared.submitTaskRequest(request) { error in
                    Task { @MainActor in
                        BackgroundKeepAlive.shared.handleSubmissionResult(id: id, error: error)
                    }
                }
            }
            return
        }
        #endif
        do {
            try BGTaskScheduler.shared.submit(request)
        } catch {
            handleSubmissionResult(id: id, error: error)
        }
    }

    private func handleSubmissionResult(id: String, error: Error?) {
        if error != nil {
            if pendingIdentifier == id && activeIdentifier != id {
                pendingIdentifier = nil
                desiredCopy = nil
                appliedCopy = nil
            }
            return
        }
        // Finished before async submission completed: cancel the newly queued request.
        if pendingIdentifier != id && activeIdentifier != id {
            BGTaskScheduler.shared.cancel(taskRequestWithIdentifier: id)
        }
    }

    private func update(copy: BackgroundKeepAliveCopy) {
        desiredCopy = copy
        guard let task, appliedCopy != copy else { return }
        appliedCopy = copy
        task.updateTitle(copy.title, subtitle: copy.subtitle)
    }

    func finish() {
        ticker?.cancel()
        ticker = nil
        desiredCopy = nil
        appliedCopy = nil
        if let runningTask = task {
            task = nil
            activeIdentifier = nil
            pendingIdentifier = nil
            runningTask.progress.completedUnitCount = runningTask.progress.totalUnitCount
            runningTask.setTaskCompleted(success: true)
        } else if let id = pendingIdentifier {
            pendingIdentifier = nil
            BGTaskScheduler.shared.cancel(taskRequestWithIdentifier: id)
        }
    }

    private func began(_ started: BGTask, id: String) {
        guard pendingIdentifier == id, let continued = started as? BGContinuedProcessingTask else {
            started.setTaskCompleted(success: true)
            return
        }
        pendingIdentifier = nil
        activeIdentifier = id
        task = continued

        continued.progress.totalUnitCount = BackgroundKeepAliveProgress.totalUnits
        continued.progress.completedUnitCount = BackgroundKeepAliveProgress.initialUnits
        if let copy = desiredCopy, appliedCopy != copy {
            appliedCopy = copy
            continued.updateTitle(copy.title, subtitle: copy.subtitle)
        }

        continued.expirationHandler = {
            Task { @MainActor in BackgroundKeepAlive.shared.expired(id: id) }
        }
        startTicker(for: id)
        onBegan?()
    }

    private func startTicker(for id: String) {
        ticker?.cancel()
        ticker = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: BackgroundKeepAliveProgress.tickInterval)
                guard !Task.isCancelled, let self, self.activeIdentifier == id, let progress = self.task?.progress else { return }
                let next = BackgroundKeepAliveProgress.nextCompletedUnits(after: progress.completedUnitCount)
                if next > progress.completedUnitCount {
                    progress.completedUnitCount = next
                }
            }
        }
    }

    private func expired(id: String) {
        guard activeIdentifier == id else { return }
        ticker?.cancel()
        ticker = nil
        let expiring = task
        task = nil
        activeIdentifier = nil
        pendingIdentifier = nil
        desiredCopy = nil
        appliedCopy = nil
        onExpired?()
        expiring?.setTaskCompleted(success: false)
    }
}

/// Settings › Background: unified background task keep-alive toggle.
struct BackgroundKeepAliveSection: View {
    @Environment(AppModel.self) private var model
    @AppStorage(BackgroundKeepAlive.enabledKey) private var enabled = true

    var body: some View {
        Section {
            Toggle("Background Task", isOn: $enabled)
        } header: {
            Text("Background")
        } footer: {
            Text("Keeps Leash running in the background while an agent is working, showing progress in the system Live Activity.")
        }
        .onChange(of: enabled) { _, isOn in
            model.syncKeepRunning(trigger: isOn ? .userInitiated : .stateUpdate)
        }
    }
}
#endif
