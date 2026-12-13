import Foundation
import SwiftUI

extension MacVoiceInput {
    /// Commits a finalized/polished transcript in-place without erasing or re-typing the paragraph.
    /// Computes character-level differences and the newly crystallized tail start so ONLY refined or
    /// newly settled characters ripple into crystal ink in reading order.
    func applySmartPolish(settled: String, prefix: String, onUpdate: ((String) -> Void)?) {
        let clean = settled.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !clean.isEmpty else { return }

        pacerTask?.cancel()
        pacerTask = nil

        let previousSettled = liveSettledText
        let previousFull = currentVisibleSpokenText
        let changed = Self.computeChangedIndices(from: previousFull, to: clean)

        // Common prefix with already-settled text stays completely calm; cascade starts right after it.
        let prevSettledChars = Array(previousSettled)
        let newChars = Array(clean)
        var lockedPrefix = 0
        let limit = min(prevSettledChars.count, newChars.count)
        while lockedPrefix < limit && prevSettledChars[lockedPrefix] == newChars[lockedPrefix] {
            lockedPrefix += 1
        }

        liveSettledText = clean
        liveRevealedText = ""
        latestWindowText = ""
        polishedChangedIndices = changed
        polishCascadeStartIndex = lockedPrefix
        polishSweepTick &+= 1
        onUpdate?(prefix + clean)
    }

    static func computeChangedIndices(from oldText: String, to newText: String) -> Set<Int> {
        let oldChars = Array(oldText)
        let newChars = Array(newText)
        guard !newChars.isEmpty else { return [] }
        if oldChars.isEmpty {
            return Set(0..<newChars.count)
        }
        let diff = newChars.difference(from: oldChars)
        var indices = Set<Int>()
        for change in diff {
            if case .insert(let offset, _, _) = change {
                indices.insert(offset)
            }
        }
        return indices
    }

    /// Smoothly paces incoming interim ASR text character-by-character so new words flow in continuously
    /// right after any already-settled paragraph without touching earlier finalized text.
    func scheduleSmoothReveal(target: String, generation: UInt64) {
        latestWindowText = target
        pacerTask?.cancel()

        let currentChars = Array(liveRevealedText)
        let targetChars = Array(target)

        // Preserve stable prefix so already-revealed characters never flicker or re-animate.
        var common = 0
        let limit = min(currentChars.count, targetChars.count)
        while common < limit && currentChars[common] == targetChars[common] {
            common += 1
        }

        var shownCount = common
        if shownCount < currentChars.count {
            let prefixStr = String(targetChars.prefix(shownCount))
            liveRevealedText = prefixStr
            emitCombinedDraft()
        }

        if shownCount >= targetChars.count {
            let finalStr = String(targetChars)
            if liveRevealedText != finalStr {
                liveRevealedText = finalStr
                emitCombinedDraft()
            }
            return
        }

        pacerTask = Task { [weak self] in
            while !Task.isCancelled {
                guard let self, self.isRecording, self.startGeneration == generation else { break }
                let latestChars = Array(self.latestWindowText)
                if shownCount >= latestChars.count { break }

                shownCount += 1
                let nextText = String(latestChars.prefix(shownCount))
                self.liveRevealedText = nextText
                self.emitCombinedDraft()

                let backlog = latestChars.count - shownCount
                if backlog <= 0 { break }
                let delayMs: Int = backlog > 12 ? 16 : (backlog > 5 ? 26 : 38)
                try? await Task.sleep(for: .milliseconds(delayMs))
            }
        }
    }

    func emitCombinedDraft() {
        let full = currentVisibleSpokenText
        onTextUpdate?(basePrefix + full)
    }

}
