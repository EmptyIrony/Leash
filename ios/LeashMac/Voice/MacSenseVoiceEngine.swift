import Foundation

// MARK: - C FFI to MacSenseVoiceShim.c (dlopen'd libsherpa-onnx-c-api.dylib)

@_silgen_name("leash_sv_load_runtime")
private func leash_sv_load_runtime(_ dylibPath: UnsafePointer<CChar>) -> Int32

@_silgen_name("leash_sv_create")
private func leash_sv_create(
    _ modelPath: UnsafePointer<CChar>,
    _ tokensPath: UnsafePointer<CChar>,
    _ language: UnsafePointer<CChar>,
    _ numThreads: Int32
) -> UnsafeMutableRawPointer?

@_silgen_name("leash_sv_transcribe")
private func leash_sv_transcribe(
    _ handle: UnsafeMutableRawPointer?,
    _ samples: UnsafePointer<Float>,
    _ numSamples: Int32,
    _ sampleRate: Int32
) -> UnsafeMutablePointer<CChar>?

@_silgen_name("leash_sv_free_string")
private func leash_sv_free_string(_ s: UnsafeMutablePointer<CChar>?)

@_silgen_name("leash_sv_destroy")
private func leash_sv_destroy(_ handle: UnsafeMutableRawPointer?)

// MARK: - Local SenseVoice-Small Engine (100% offline, lazy-loaded, auto-unloads when idle)

final class SenseVoiceEngine: @unchecked Sendable {
    static let shared = SenseVoiceEngine()

    private let queue = DispatchQueue(label: "dev.leash.sensevoice", qos: .userInitiated)
    private var handle: UnsafeMutableRawPointer?
    private var loadedLanguage: String?
    private var idleWorkItem: DispatchWorkItem?

    struct ModelPaths {
        let dylibPath: String
        let modelPath: String
        let tokensPath: String
    }

    static func locateFiles() -> ModelPaths? {
        guard let frameworksURL = Bundle.main.privateFrameworksURL else { return nil }
        let dylibURL = frameworksURL.appendingPathComponent("libsherpa-onnx-c-api.dylib")
        guard FileManager.default.fileExists(atPath: dylibURL.path) else { return nil }

        var candidates: [URL] = []
        if let appSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first {
            candidates.append(appSupport.appendingPathComponent("Leash/Models/sensevoice-small", isDirectory: true))
        }
        if let res = Bundle.main.resourceURL {
            candidates.append(res.appendingPathComponent("Models/sensevoice-small", isDirectory: true))
        }

        for dir in candidates {
            let model = dir.appendingPathComponent("model.int8.onnx")
            let tokens = dir.appendingPathComponent("tokens.txt")
            if FileManager.default.fileExists(atPath: model.path),
               FileManager.default.fileExists(atPath: tokens.path) {
                return ModelPaths(dylibPath: dylibURL.path, modelPath: model.path, tokensPath: tokens.path)
            }
        }
        return nil
    }

    static var isAvailable: Bool {
        locateFiles() != nil
    }

    static var modelDiskSizeMB: Int? {
        guard let paths = locateFiles(),
              let attrs = try? FileManager.default.attributesOfItem(atPath: paths.modelPath),
              let bytes = attrs[.size] as? NSNumber else {
            return nil
        }
        return Int((bytes.doubleValue / 1_048_576.0).rounded())
    }

    /// Ensures the ONNX recognizer is loaded on the background queue for `language`.
    func warmUp(language: String) {
        queue.async { [self] in
            _ = self.ensureLoadedLocked(language: language)
            self.scheduleIdleUnloadLocked()
        }
    }

    /// Transcribes 16 kHz mono Float32 PCM samples off the main thread.
    func transcribe(samples: [Float], language: String, completion: @escaping @Sendable (String?) -> Void) {
        guard samples.count >= 1600 else {
            completion(nil)
            return
        }
        queue.async { [self] in
            self.idleWorkItem?.cancel()
            guard let h = self.ensureLoadedLocked(language: language) else {
                completion(nil)
                return
            }
            let text: String? = samples.withUnsafeBufferPointer { buf in
                guard let base = buf.baseAddress else { return nil }
                guard let cstr = leash_sv_transcribe(h, base, Int32(buf.count), 16000) else { return nil }
                defer { leash_sv_free_string(cstr) }
                let s = String(cString: cstr).trimmingCharacters(in: .whitespacesAndNewlines)
                return s.isEmpty ? nil : s
            }
            self.scheduleIdleUnloadLocked()
            completion(text)
        }
    }

    private func ensureLoadedLocked(language: String) -> UnsafeMutableRawPointer? {
        if let h = handle, loadedLanguage == language {
            return h
        }
        if let old = handle {
            leash_sv_destroy(old)
            handle = nil
            loadedLanguage = nil
        }
        guard let paths = Self.locateFiles() else { return nil }
        let ok = paths.dylibPath.withCString { leash_sv_load_runtime($0) }
        guard ok != 0 else { return nil }

        let threads = Int32(min(max(ProcessInfo.processInfo.activeProcessorCount / 2, 2), 4))
        let h = paths.modelPath.withCString { mp in
            paths.tokensPath.withCString { tp in
                language.withCString { lp in
                    leash_sv_create(mp, tp, lp, threads)
                }
            }
        }
        handle = h
        loadedLanguage = h != nil ? language : nil
        return h
    }

    /// Reclaims model RAM back to 0 MB after 3 minutes of inactivity.
    private func scheduleIdleUnloadLocked() {
        idleWorkItem?.cancel()
        let item = DispatchWorkItem { [weak self] in
            guard let self, let h = self.handle else { return }
            leash_sv_destroy(h)
            self.handle = nil
            self.loadedLanguage = nil
        }
        idleWorkItem = item
        queue.asyncAfter(deadline: .now() + 180, execute: item)
    }
}
