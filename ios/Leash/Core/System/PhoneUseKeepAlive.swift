#if os(iOS)
import BackgroundTasks
import CoreLocation
import SwiftUI
import UIKit

// Keeping Leash running through a Phone Use turn. The agent then works in another app with Leash behind it, and a
// suspended Leash relays nothing to Swipt. There are three ways, each with a switch in Settings (AppModel's
// syncKeepRunning turns them on and off with the turn): a continued processing task, the silent sound the Live
// Activity also uses (BackgroundAudio), and location updates.

extension PhoneUse {
    static var keepsWithTask: Bool { flag("phoneUseKeepTask", true) }
    static var keepsWithAudio: Bool { flag("phoneUseKeepAudio", true) }
    static var keepsWithLocation: Bool { flag("phoneUseKeepLocation", false) }

    private static func flag(_ key: String, _ fallback: Bool) -> Bool {
        UserDefaults.standard.object(forKey: key) as? Bool ?? fallback
    }
}

/// The turn as a continued processing task (BGContinuedProcessingTask): work a person started in the foreground that
/// the system lets run on in the background, showing it in a Live Activity of its own. The system ends a task whose
/// progress stands still, and nobody knows how long a turn takes, so the bar creeps towards the end without getting
/// there. Ending it in the system's Live Activity ends this way of running on, not the turn (Stop does that).
@MainActor
final class PhoneUseTask {
    static let shared = PhoneUseTask()
    /// Also in Info.plist (BGTaskSchedulerPermittedIdentifiers), as $(PRODUCT_BUNDLE_IDENTIFIER).phoneuse.
    static let identifier = (Bundle.main.bundleIdentifier ?? "leash") + ".phoneuse"
    private static let steps: Int64 = 1_000_000_000

    private var registered = false
    private var askedToRegister = false
    /// a request is with the system: running, waiting to, or ended by it for this turn
    private var submitted = false
    private var task: BGContinuedProcessingTask?
    private var ticker: Task<Void, Never>?

    private(set) var isOn = false
    var isRunning: Bool { task != nil }

    /// Once, while the app launches.
    func register() {
        guard !askedToRegister else { return }   // a second handler for one identifier is an exception
        askedToRegister = true
        registered = BGTaskScheduler.shared.register(forTaskWithIdentifier: Self.identifier, using: DispatchQueue.main) { task in
            MainActor.assumeIsolated { PhoneUseTask.shared.began(task) }
        }
    }

    /// The system takes a request only from the app in the foreground, which is where a turn is started. One that
    /// began elsewhere gets its task when Leash next comes forward.
    func set(_ on: Bool) {
        isOn = on
        guard on else { finish(); return }
        guard registered, !submitted, UIApplication.shared.applicationState != .background else { return }
        let request = BGContinuedProcessingTaskRequest(identifier: Self.identifier, title: String(localized: "Phone Use"),
                                                       subtitle: String(localized: "An agent is operating this iPhone"))
        do {
            try BGTaskScheduler.shared.submit(request)
            submitted = true
        } catch {
            // refused (not permitted, too many tasks): the other ways of running on are unaffected
        }
    }

    private func began(_ started: BGTask) {
        guard isOn, let started = started as? BGContinuedProcessingTask else {
            started.setTaskCompleted(success: true)
            submitted = false
            return
        }
        task = started
        started.progress.totalUnitCount = Self.steps
        started.progress.completedUnitCount = 0
        // the system is about to end it: the person cancelled it in its Live Activity, or resources ran short
        started.expirationHandler = { Task { @MainActor in PhoneUseTask.shared.expired() } }
        ticker?.cancel()
        ticker = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(5))
                guard !Task.isCancelled, let progress = self?.task?.progress else { return }
                // half a percent of what is left: always moving, never there
                let left = progress.totalUnitCount - progress.completedUnitCount
                if left > 1 { progress.completedUnitCount += max(1, left / 200) }
            }
        }
    }

    /// Not submitted again for this turn: the submitted flag stays until the turn ends.
    private func expired() {
        ticker?.cancel()
        ticker = nil
        task?.setTaskCompleted(success: false)
        task = nil
    }

    private func finish() {
        ticker?.cancel()
        ticker = nil
        if let task {
            task.progress.completedUnitCount = task.progress.totalUnitCount
            task.setTaskCompleted(success: true)
        } else if submitted {
            BGTaskScheduler.shared.cancel(taskRequestWithIdentifier: Self.identifier)
        }
        task = nil
        submitted = false
    }
}

/// Location updates in the "location" background mode: iOS keeps an app running that receives them, whatever
/// happens to its audio. The position is of no interest and is never read: the coarsest accuracy of the standard
/// service, and a distance filter nothing gets past. With When In Use permission this has to start while Leash is
/// in the foreground, and the system shows its location indicator for as long as it lasts.
@MainActor
final class BackgroundLocation: NSObject, CLLocationManagerDelegate {
    static let shared = BackgroundLocation()

    private(set) var isOn = false
    /// updates are on: started from the foreground, with permission
    private(set) var isRunning = false

    private lazy var manager: CLLocationManager = {
        let m = CLLocationManager()
        m.delegate = self
        m.desiredAccuracy = kCLLocationAccuracyThreeKilometers
        m.distanceFilter = CLLocationDistanceMax
        m.activityType = .other
        m.pausesLocationUpdatesAutomatically = false
        return m
    }()

    /// Settings: the switch was turned on, so ask now rather than in the middle of a turn.
    func askPermission() {
        if manager.authorizationStatus == .notDetermined { manager.requestWhenInUseAuthorization() }
    }

    func set(_ on: Bool) {
        guard on || isOn || isRunning else { return }   // never asked for: no location manager at all
        isOn = on
        refresh()
    }

    private func refresh() {
        let status = manager.authorizationStatus
        let allowed = status == .authorizedWhenInUse || status == .authorizedAlways
        if isOn && allowed {
            guard !isRunning, UIApplication.shared.applicationState != .background else { return }
            manager.allowsBackgroundLocationUpdates = true
            manager.startUpdatingLocation()
            isRunning = true
        } else {
            if isOn && status == .notDetermined && UIApplication.shared.applicationState != .background { manager.requestWhenInUseAuthorization() }
            guard isRunning else { return }
            manager.stopUpdatingLocation()
            manager.allowsBackgroundLocationUpdates = false
            isRunning = false
        }
    }

    nonisolated func locationManagerDidChangeAuthorization(_ manager: CLLocationManager) {
        Task { @MainActor in if self.isOn || self.isRunning { self.refresh() } }
    }

    nonisolated func locationManager(_ manager: CLLocationManager, didUpdateLocations locations: [CLLocation]) {}

    nonisolated func locationManager(_ manager: CLLocationManager, didFailWithError error: Error) {}
}

/// Settings › Phone Use: how Leash keeps running while the agent works in another app.
struct PhoneUseKeepRunningSection: View {
    @Environment(AppModel.self) private var model
    @AppStorage("phoneUseKeepTask") private var task = true
    @AppStorage("phoneUseKeepAudio") private var audio = true
    @AppStorage("phoneUseKeepLocation") private var location = false

    var body: some View {
        Section {
            Toggle("Background Task", isOn: $task)
            Toggle("Silent Audio", isOn: $audio)
            Toggle("Location", isOn: $location)
        } header: { Text("Phone Use in the Background") } footer: {
            Text("How Leash keeps running behind the app the agent operates, for as long as a Phone Use turn runs. Background Task shows the turn in a Live Activity of the system. Silent Audio can be stopped by a call or Siri. Location asks for permission and shows the location indicator; your position is never read.")
        }
        .onChange(of: task) { model.syncKeepRunning() }
        .onChange(of: audio) { model.syncKeepRunning() }
        .onChange(of: location) { _, on in
            if on { BackgroundLocation.shared.askPermission() }
            model.syncKeepRunning()
        }
    }
}
#endif
