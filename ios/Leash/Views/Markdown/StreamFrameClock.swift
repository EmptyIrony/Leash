import Foundation
import QuartzCore

/// Single page-level animation-frame loop shared by all active streaming pacers and wait figures.
/// Starts lazily when the first observer registers and stops completely once everything has settled.
@MainActor
final class StreamFrameClock {
    static let shared = StreamFrameClock()

    private struct Entry {
        let onFrame: (CFTimeInterval, Double) -> Void
    }

    private var observers: [UUID: Entry] = [:]
    private var lastTimestamp: CFTimeInterval = 0
    #if os(iOS)
    private var displayLink: CADisplayLink?
    #else
    private var timer: DispatchSourceTimer?
    #endif

    var isRunning: Bool {
        #if os(iOS)
        return displayLink != nil
        #else
        return timer != nil
        #endif
    }

    var observerCount: Int { observers.count }

    private init() {}

    /// Registers a per-frame callback `(now, dt)` and ensures the single clock is running.
    @discardableResult
    func addObserver(_ onFrame: @escaping (CFTimeInterval, Double) -> Void) -> UUID {
        let id = UUID()
        observers[id] = Entry(onFrame: onFrame)
        startIfNeeded()
        return id
    }

    func removeObserver(_ id: UUID) {
        observers.removeValue(forKey: id)
        if observers.isEmpty {
            stop()
        }
    }

    private func startIfNeeded() {
        guard !observers.isEmpty else { return }
        #if os(iOS)
        guard displayLink == nil else { return }
        lastTimestamp = CACurrentMediaTime()
        let proxy = DisplayLinkProxy { [weak self] in self?.step() }
        let link = CADisplayLink(target: proxy, selector: #selector(DisplayLinkProxy.tick))
        let fps: Float = IOSPowerPolicy.shared.isEcoMode ? 30 : 60
        link.preferredFrameRateRange = CAFrameRateRange(minimum: 30, maximum: fps, preferred: fps)
        link.add(to: .main, forMode: .common)
        displayLink = link
        #else
        guard timer == nil else { return }
        lastTimestamp = CACurrentMediaTime()
        let src = DispatchSource.makeTimerSource(queue: .main)
        src.schedule(deadline: .now() + .milliseconds(16), repeating: .milliseconds(16), leeway: .milliseconds(2))
        src.setEventHandler { [weak self] in
            MainActor.assumeIsolated {
                self?.step()
            }
        }
        timer = src
        src.resume()
        #endif
    }

    private func stop() {
        #if os(iOS)
        displayLink?.invalidate()
        displayLink = nil
        #else
        timer?.cancel()
        timer = nil
        #endif
        lastTimestamp = 0
    }

    private func step() {
        #if os(iOS)
        if !IOSPowerPolicy.shared.isActive { return }
        #endif
        let now = CACurrentMediaTime()
        let rawDt = lastTimestamp > 0 ? (now - lastTimestamp) : (1.0 / 60.0)
        lastTimestamp = now
        let dt = min(0.05, max(0.001, rawDt))
        let snapshot = Array(observers.values)
        for entry in snapshot {
            entry.onFrame(now, dt)
        }
        if observers.isEmpty {
            stop()
        }
    }
}

#if os(iOS)
private final class DisplayLinkProxy: NSObject {
    private let callback: @MainActor () -> Void
    init(_ callback: @escaping @MainActor () -> Void) { self.callback = callback }
    @objc func tick() {
        MainActor.assumeIsolated {
            callback()
        }
    }
}
#endif
