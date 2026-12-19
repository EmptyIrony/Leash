package dev.leash.personal.core.voice

import dev.leash.personal.core.platform.ByteBufferBuilder
import dev.leash.personal.core.platform.PlatformLock
import dev.leash.personal.core.platform.withPlatformLock
import kotlin.math.min
import kotlin.math.sqrt

/** Shared audio streaming constants for Gemini Live voice dictation across Android and Desktop. */
object VoiceAudioConstants {
    const val PCM_SAMPLE_RATE = 16_000
    const val PCM_CHUNK_BYTES = 3_200
    const val MAX_VOCABULARY_TERMS = 1000
}

/**
 * Pure audio/text utilities shared by platform voice capture implementations and Gemini Live transcription:
 * PCM16 chunk accumulation, microphone RMS metering, LCS polish diffing, and custom vocabulary parsing.
 */
class Pcm16ChunkBuffer(
    private val chunkBytes: Int = VoiceAudioConstants.PCM_CHUNK_BYTES,
) {
    private val lock = PlatformLock()
    private val pending = ByteBufferBuilder(chunkBytes * 2)

    fun reset() = withPlatformLock(lock) { pending.reset() }

    fun append(bytes: ByteArray, length: Int): List<ByteArray> = withPlatformLock(lock) {
        pending.writeBytes(bytes, 0, length)
        if (pending.size < chunkBytes) return emptyList()
        val all = pending.toByteArray()
        pending.reset()
        val chunks = ArrayList<ByteArray>(all.size / chunkBytes)
        var offset = 0
        while (offset + chunkBytes <= all.size) {
            chunks.add(all.copyOfRange(offset, offset + chunkBytes))
            offset += chunkBytes
        }
        if (offset < all.size) {
            pending.writeBytes(all, offset, all.size - offset)
        }
        chunks
    }

    fun drainRemainder(): ByteArray = withPlatformLock(lock) {
        val out = pending.toByteArray()
        pending.reset()
        out
    }
}

object VoiceAudioMath {
    /** Computes normalized microphone amplitude in [0.08, 1.0] from 16-bit signed little-endian PCM bytes. */
    fun computePcm16Rms(bytes: ByteArray, length: Int): Float {
        val samples = length / 2
        if (samples <= 0) return 0f
        var sum = 0.0
        val scale = 1.0 / Short.MAX_VALUE.toDouble()
        var i = 0
        while (i + 1 < length) {
            val lo = bytes[i].toInt() and 0xFF
            val hi = bytes[i + 1].toInt()
            val sample = (hi shl 8) or lo
            val norm = sample * scale
            sum += norm * norm
            i += 2
        }
        val rms = sqrt(sum / samples.toDouble()).toFloat()
        return (rms * 8.5f).coerceIn(0.08f, 1.0f)
    }

    /**
     * Returns indices in [to] newly inserted or revised relative to [from]
     * (LCS diff after trimming common prefix/suffix, matching Swift's `CollectionDifference` inserts).
     */
    fun computeChangedIndices(from: String, to: String): Set<Int> {
        if (to.isEmpty()) return emptySet()
        if (from.isEmpty()) return (0 until to.length).toSet()
        if (from == to) return emptySet()

        var prefix = 0
        val minLen = min(from.length, to.length)
        while (prefix < minLen && from[prefix] == to[prefix]) prefix++

        var suffix = 0
        while (suffix < minLen - prefix && from[from.length - 1 - suffix] == to[to.length - 1 - suffix]) suffix++

        val oldMidLen = from.length - prefix - suffix
        val newMidLen = to.length - prefix - suffix
        if (newMidLen <= 0) return emptySet()
        if (oldMidLen <= 0) return (prefix until prefix + newMidLen).toSet()
        if (oldMidLen.toLong() * newMidLen.toLong() > 40_000L) return (prefix until prefix + newMidLen).toSet()

        val dp = Array(oldMidLen + 1) { IntArray(newMidLen + 1) }
        for (i in oldMidLen - 1 downTo 0) {
            val a = from[prefix + i]
            val row = dp[i]
            val nextRow = dp[i + 1]
            for (j in newMidLen - 1 downTo 0) {
                row[j] = if (a == to[prefix + j]) nextRow[j + 1] + 1 else maxOf(nextRow[j], row[j + 1])
            }
        }

        val changed = HashSet<Int>()
        var i = 0
        var j = 0
        while (i < oldMidLen && j < newMidLen) {
            when {
                from[prefix + i] == to[prefix + j] -> {
                    i++
                    j++
                }
                dp[i + 1][j] >= dp[i][j + 1] -> i++
                else -> {
                    changed.add(prefix + j)
                    j++
                }
            }
        }
        while (j < newMidLen) {
            changed.add(prefix + j)
            j++
        }
        return changed
    }
}

object VoiceVocabulary {
    /** Sentinel stored when the user explicitly clears the vocabulary so defaults are not re-applied. */
    const val EXPLICITLY_CLEARED = " "

    val defaultTerms: List<String> = listOf(
        // Leash
        "Leash", "LeashMac", "leash-bridge", "bridge-rs", "Tailnet", "tsnet", "Tailscale",
        "sidecar", "mcp-relay", "LaunchAgent", "Antigravity", "agy", "Claude Code", "Codex",
        "ACP", "MCP", "JSON-RPC", "WebSocket", "Bark", "SwiftUI", "AppKit", "Jetpack Compose",
        "Keychain", "SenseVoice", "sherpa-onnx", "ONNX", "AI Studio", "Gemini Transcribe Live",
        // RE_Roguelike
        "RE_Roguelike", "RE-Roguelike", "Godot", "Godot_mono", "Spine", "SpineSprite", "Roslyn",
        "NativeAOT", "Themida", "RPK2", "PCK", "tscn", "tres", "csproj", "Shader", "CNB",
        "rcodesign", "ContentManifest", "PlayerActor", "UiRoot", "WorldRecord", "GameplayTags",
        "FlowFramework", "Relic", "Divine", "Gaze", "Shrine", "Haven", "MonsterAffix",
        "Damageable", "HitReaction", "AimAssist", "Tests/Smoke",
        "莫兰", "Molan", "军团蛾", "黑森林", "避难所", "星棘祭坛", "丁达尔光", "TyndallLight3D",
        "圣物", "神意", "凝视",
        // General dev tools
        "Xcode", "xcodebuild", "Cargo", "Rust", "Gradle", "Kotlin", "TypeScript", "GitHub", "API Key",
    )

    val defaultText: String = defaultTerms.joinToString(", ")

    private val SEPARATORS = charArrayOf(',', '，', '、', ';', '；', '\n', '\r')

    fun parse(raw: String): List<String> {
        if (raw.isBlank()) return emptyList()
        val seen = HashSet<String>()
        val result = ArrayList<String>()
        for (part in raw.split(*SEPARATORS)) {
            val trimmed = part.trim()
            if (trimmed.isEmpty()) continue
            if (seen.add(trimmed.lowercase())) {
                result.add(trimmed)
                if (result.size >= VoiceAudioConstants.MAX_VOCABULARY_TERMS) break
            }
        }
        return result
    }

    fun resolveRaw(raw: String): String = when {
        raw.isEmpty() -> defaultText
        raw == EXPLICITLY_CLEARED -> ""
        else -> raw
    }

    fun effective(raw: String): List<String> = parse(resolveRaw(raw))

    fun appendTerms(existingRaw: String, incomingInput: String): String {
        val incoming = parse(incomingInput)
        val current = effective(existingRaw).toMutableList()
        if (incoming.isEmpty()) return current.joinToString(", ")
        val seen = current.map { it.lowercase() }.toHashSet()
        for (term in incoming) {
            if (seen.add(term.lowercase())) {
                current.add(term)
                if (current.size >= VoiceAudioConstants.MAX_VOCABULARY_TERMS) break
            }
        }
        return current.joinToString(", ")
    }
}

object TranscriptText {
    private val PUNCTUATION_CATEGORIES = setOf(
        CharCategory.CONNECTOR_PUNCTUATION,
        CharCategory.DASH_PUNCTUATION,
        CharCategory.START_PUNCTUATION,
        CharCategory.END_PUNCTUATION,
        CharCategory.INITIAL_QUOTE_PUNCTUATION,
        CharCategory.FINAL_QUOTE_PUNCTUATION,
        CharCategory.OTHER_PUNCTUATION,
    )

    fun combine(committed: String, interim: String): String {
        val c = committed.trim()
        val i = interim.trim()
        if (c.isEmpty()) return i
        if (i.isEmpty()) return c
        if (i.startsWith(c)) return i
        return joinSegments(c, i)
    }

    fun extractInterimTail(committed: String, interim: String): String {
        val c = committed.trim()
        val i = interim.trim()
        if (c.isEmpty()) return i
        if (i.isEmpty()) return ""
        if (i.startsWith(c)) return i.drop(c.length).trim()
        val cNoPunct = c.trim { ch -> ch.category in PUNCTUATION_CATEGORIES }
        if (cNoPunct.length >= 4 && i.startsWith(cNoPunct)) return i.drop(cNoPunct.length).trim()
        return i
    }

    fun joinSegments(lhs: String, rhs: String): String {
        val left = lhs.trim()
        val right = rhs.trim()
        if (left.isEmpty()) return right
        if (right.isEmpty()) return left
        return if (needsSpaceBetween(left, right)) "$left $right" else "$left$right"
    }

    private fun needsSpaceBetween(left: String, right: String): Boolean {
        val last = left.lastOrNull() ?: return false
        val first = right.firstOrNull() ?: return false
        val lastIsAsciiWord = last.code < 128 && last.isLetterOrDigit()
        val firstIsAsciiWord = first.code < 128 && first.isLetterOrDigit()
        val lastIsLatinPunct = last == '.' || last == ',' || last == '!' || last == '?' || last == ':' || last == ';'
        return (lastIsAsciiWord && firstIsAsciiWord) || (lastIsLatinPunct && firstIsAsciiWord)
    }
}
