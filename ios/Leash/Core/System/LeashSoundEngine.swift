import AVFoundation
import Foundation

/// Subtle, Apple-grade micro-soundscape for Leash (macOS & iOS).
/// Every clip is preloaded on first use, loudness-matched, and throttled so rapid state bursts never stack.
enum LeashSound: String, CaseIterable, Sendable {
    /// Cold-boot Orbit ignition bloom.
    case ignition = "sfx_ignition"
    /// Crisp, damped launch click when sending a prompt.
    case send = "sfx_send"
    /// Polite two-note anticipatory tap when approval or a question arrives.
    case attention = "sfx_attention"
    /// Clean two-step upward harmonic chime when a turn settles.
    case complete = "sfx_complete"
    /// Soft reassuring confirmation tap when approving or adopting a choice.
    case approve = "sfx_approve"
    /// Silky harmonic shift when switching agent or launching a second opinion.
    case swap = "sfx_swap"

    var volume: Float {
        switch self {
        case .ignition: return 0.46
        case .send: return 0.34
        case .attention: return 0.44
        case .complete: return 0.50
        case .approve: return 0.46
        case .swap: return 0.32
        }
    }

    var cooldown: TimeInterval {
        switch self {
        case .ignition: return 2.0
        case .send: return 0.14
        case .attention: return 0.90
        case .complete: return 0.80
        case .approve: return 0.16
        case .swap: return 0.18
        }
    }
}

@MainActor
final class LeashSoundEngine {
    static let shared = LeashSoundEngine()

    static let enabledDefaultsKey = "leash.soundEffectsEnabled"

    var isEnabled: Bool {
        get {
            if UserDefaults.standard.object(forKey: Self.enabledDefaultsKey) == nil {
                return true
            }
            return UserDefaults.standard.bool(forKey: Self.enabledDefaultsKey)
        }
        set {
            UserDefaults.standard.set(newValue, forKey: Self.enabledDefaultsKey)
            if !newValue { players.removeAll() }
        }
    }

    private var players: [LeashSound: AVAudioPlayer] = [:]
    private var lastPlayed: [LeashSound: Date] = [:]
    private var audioSessionConfigured = false

    private init() {}

    /// Play a micro-SFX if sound effects are enabled and the sound's cooldown has elapsed.
    func play(_ sound: LeashSound, force: Bool = false) {
        guard force || isEnabled else { return }
        guard ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] == nil else { return }

        let now = Date()
        if !force, let prev = lastPlayed[sound], now.timeIntervalSince(prev) < sound.cooldown {
            return
        }
        lastPlayed[sound] = now

        configureSessionIfNeeded()
        guard let player = loadPlayer(for: sound) else { return }
        player.volume = sound.volume
        if player.isPlaying {
            player.stop()
            player.currentTime = 0
        }
        player.play()
    }

    /// Preload all bundled SFX on a relaxed beat so the first interaction has zero latency.
    func warmUp() {
        guard isEnabled else { return }
        guard ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] == nil else { return }
        configureSessionIfNeeded()
        for sound in LeashSound.allCases {
            _ = loadPlayer(for: sound)
        }
    }

    private func configureSessionIfNeeded() {
        #if os(iOS)
        guard !audioSessionConfigured else { return }
        audioSessionConfigured = true
        try? AVAudioSession.sharedInstance().setCategory(.ambient, options: [.mixWithOthers])
        #else
        audioSessionConfigured = true
        #endif
    }

    private func loadPlayer(for sound: LeashSound) -> AVAudioPlayer? {
        if let existing = players[sound] { return existing }
        guard let url = resolveURL(for: sound) else { return nil }
        guard let player = try? AVAudioPlayer(contentsOf: url) else { return nil }
        player.volume = sound.volume
        player.prepareToPlay()
        players[sound] = player
        return player
    }

    func resolveURL(for sound: LeashSound) -> URL? {
        let name = sound.rawValue
        for ext in ["m4a", "caf", "wav", "mp3"] {
            if let direct = Bundle.main.url(forResource: name, withExtension: ext) {
                return direct
            }
            if let nested = Bundle.main.url(forResource: name, withExtension: ext, subdirectory: "SFX") {
                return nested
            }
            if let resNested = Bundle.main.url(forResource: name, withExtension: ext, subdirectory: "Resources/SFX") {
                return resNested
            }
        }
        return nil
    }
}
