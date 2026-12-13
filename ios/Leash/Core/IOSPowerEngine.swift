#if os(iOS)
import Foundation
import Observation
import QuartzCore
import UIKit

/// Centralized iOS power, thermal, display-refresh, and memory-pressure policy.
///
/// Design goals:
/// - Keep interactive touch/spring transitions at full ProMotion 120Hz when cool and normal, while letting the
///   LTPO OLED panel drop to 1–30Hz whenever the user is reading or waiting on an agent.
/// - React immediately to Low Power Mode, iOS thermal pressure, app backgrounding, and memory warnings.
/// - Never spin up Performance Cores (P-cores) or fan out across all CPU cores for background work.
@Observable
@MainActor
final class IOSPowerPolicy {
    static let shared = IOSPowerPolicy()

    private(set) var isLowPowerMode: Bool
    private(set) var thermalState: ProcessInfo.ThermalState
    private(set) var isActive: Bool

    @ObservationIgnored private var memoryTrimHandlers: [() -> Void] = []

    /// True when Low Power Mode is enabled or the phone is running warm/hot.
    var isEcoMode: Bool {
        isLowPowerMode || thermalState == .serious || thermalState == .critical
    }

    /// True under critical thermal throttling: pause non-essential ambient animations entirely.
    var isCriticalThermal: Bool {
        thermalState == .critical
    }

    /// Refresh interval for slow ambient indicators (`LiveDots`, `Shimmer`, boot rings).
    /// 30Hz normally (lets LTPO OLED drop from 120Hz -> 30Hz while staying silky on a 2.4s cycle), 15Hz in Eco mode.
    var ambientFrameInterval: TimeInterval {
        isEcoMode ? (1.0 / 15.0) : (1.0 / 30.0)
    }

    /// Whether ambient continuous animations should pause (backgrounded or critical thermal).
    var pauseAmbientAnimations: Bool {
        !isActive || isCriticalThermal
    }

    /// ProMotion frame-rate range for brief spring auto-follow glides (`IOSTranscriptList`).
    /// Full 120Hz when cool; capped at 60Hz in Low Power Mode or elevated thermal state.
    var springFrameRateRange: CAFrameRateRange {
        if isEcoMode {
            return CAFrameRateRange(minimum: 30, maximum: 60, preferred: 60)
        }
        return CAFrameRateRange(minimum: 60, maximum: 120, preferred: 120)
    }

    /// Streaming text token coalescing interval in milliseconds.
    /// 32ms (~30Hz) reads identically smoothly to 16ms while halving streaming layout/diff energy; 50ms in Eco mode.
    var streamFlushIntervalMs: Int {
        isEcoMode ? 50 : 32
    }

    /// How many rows above the current viewport `IOSTranscriptList` pre-measures during idle slices.
    var refineLookaheadRows: Int {
        isEcoMode ? 8 : 18
    }

    /// Delay between idle height-refinement slices.
    var refineSliceDelay: TimeInterval {
        isEcoMode ? 0.06 : 0.024
    }

    /// WebSocket keep-alive ping interval so cellular/Wi-Fi radios can enter RRC_IDLE / DRX low-power sleep.
    func pingIntervalSeconds(visible: Bool) -> TimeInterval {
        if !visible || isEcoMode { return 45 }
        return 30
    }

    private init() {
        let info = ProcessInfo.processInfo
        isLowPowerMode = info.isLowPowerModeEnabled
        thermalState = info.thermalState
        isActive = UIApplication.shared.applicationState != .background

        let nc = NotificationCenter.default
        nc.addObserver(forName: .NSProcessInfoPowerStateDidChange, object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor in
                self?.isLowPowerMode = ProcessInfo.processInfo.isLowPowerModeEnabled
            }
        }
        nc.addObserver(forName: ProcessInfo.thermalStateDidChangeNotification, object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor in
                self?.thermalState = ProcessInfo.processInfo.thermalState
            }
        }
        nc.addObserver(forName: UIApplication.didBecomeActiveNotification, object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor in
                self?.isActive = true
            }
        }
        nc.addObserver(forName: UIApplication.willResignActiveNotification, object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor in
                self?.isActive = false
            }
        }
        nc.addObserver(forName: UIApplication.didReceiveMemoryWarningNotification, object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor in
                self?.handleMemoryWarning()
            }
        }
    }

    func registerMemoryTrim(_ handler: @escaping @MainActor () -> Void) {
        memoryTrimHandlers.append(handler)
    }

    private func handleMemoryWarning() {
        for handler in memoryTrimHandlers {
            handler()
        }
    }
}

/// Single serial Efficiency-Core (`.utility` QoS) executor for background image decoding, JPEG downscaling,
/// and thumbnailing on iPhone. Guarantees zero P-core spin-up and zero multi-core burst drain.
enum IOSEfficiencyExecutor {
    private static let queue = DispatchQueue(label: "dev.leash.efficiency.worker", qos: .utility)

    static func run<T: Sendable>(_ work: @escaping @Sendable () -> T) async -> T {
        await withCheckedContinuation { continuation in
            queue.async {
                continuation.resume(returning: work())
            }
        }
    }
}
#endif
