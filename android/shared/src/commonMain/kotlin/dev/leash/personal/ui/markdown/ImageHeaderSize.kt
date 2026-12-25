package dev.leash.personal.ui.markdown

import dev.leash.personal.core.BridgeError
import dev.leash.personal.core.FileLimits
import dev.leash.personal.core.Issue
import dev.leash.personal.core.protocol.CallFailure
import java.io.IOException
import java.net.ConnectException
import java.net.NoRouteToHostException
import java.net.SocketTimeoutException
import java.net.UnknownHostException
import kotlin.math.abs

/** Pixel dimensions parsed from an image file header before the whole image finishes downloading. */
data class ImageDimensions(val width: Int, val height: Int)

/**
 * Lightweight image header dimension sniffer for PNG, GIF, BMP, WebP and JPEG (with EXIF orientation swap).
 * Pure Kotlin so both Android and Desktop JVM can size loading skeletons from the first 64 KB chunk.
 */
object ImageHeaderSize {
    fun parse(bytes: ByteArray): ImageDimensions? {
        if (bytes.size < 10) return null
        return parsePng(bytes)
            ?: parseGif(bytes)
            ?: parseWebp(bytes)
            ?: parseBmp(bytes)
            ?: parseJpeg(bytes)
    }

    private fun parsePng(b: ByteArray): ImageDimensions? {
        if (b.size < 24) return null
        if (b[0] != 0x89.toByte() || b[1] != 0x50.toByte() || b[2] != 0x4E.toByte() || b[3] != 0x47.toByte() ||
            b[4] != 0x0D.toByte() || b[5] != 0x0A.toByte() || b[6] != 0x1A.toByte() || b[7] != 0x0A.toByte()
        ) return null
        if (b[12] != 'I'.code.toByte() || b[13] != 'H'.code.toByte() || b[14] != 'D'.code.toByte() || b[15] != 'R'.code.toByte()) return null
        val w = u32be(b, 16)
        val h = u32be(b, 20)
        return valid(w, h)
    }

    private fun parseGif(b: ByteArray): ImageDimensions? {
        if (b.size < 10) return null
        if (b[0] != 'G'.code.toByte() || b[1] != 'I'.code.toByte() || b[2] != 'F'.code.toByte() || b[3] != '8'.code.toByte()) return null
        if ((b[4] != '7'.code.toByte() && b[4] != '9'.code.toByte()) || b[5] != 'a'.code.toByte()) return null
        return valid(u16le(b, 6), u16le(b, 8))
    }

    private fun parseBmp(b: ByteArray): ImageDimensions? {
        if (b.size < 26) return null
        if (b[0] != 'B'.code.toByte() || b[1] != 'M'.code.toByte()) return null
        val dibSize = s32le(b, 14)
        if (dibSize < 40) return null
        val w = s32le(b, 18)
        val h = abs(s32le(b, 22))
        return valid(w, h)
    }

    private fun parseWebp(b: ByteArray): ImageDimensions? {
        if (b.size < 30) return null
        if (b[0] != 'R'.code.toByte() || b[1] != 'I'.code.toByte() || b[2] != 'F'.code.toByte() || b[3] != 'F'.code.toByte()) return null
        if (b[8] != 'W'.code.toByte() || b[9] != 'E'.code.toByte() || b[10] != 'B'.code.toByte() || b[11] != 'P'.code.toByte()) return null
        val c0 = b[12].toInt().toChar()
        val c1 = b[13].toInt().toChar()
        val c2 = b[14].toInt().toChar()
        val c3 = b[15].toInt().toChar()
        return when ("$c0$c1$c2$c3") {
            "VP8X" -> {
                val w = u24le(b, 24) + 1
                val h = u24le(b, 27) + 1
                valid(w, h)
            }
            "VP8 " -> {
                if (b[23] != 0x9D.toByte() || b[24] != 0x01.toByte() || b[25] != 0x2A.toByte()) return null
                val w = u16le(b, 26) and 0x3FFF
                val h = u16le(b, 28) and 0x3FFF
                valid(w, h)
            }
            "VP8L" -> {
                if (b[20] != 0x2F.toByte()) return null
                val bits = u32le(b, 21)
                val w = (bits and 0x3FFF) + 1
                val h = ((bits ushr 14) and 0x3FFF) + 1
                valid(w, h)
            }
            else -> null
        }
    }

    private fun parseJpeg(b: ByteArray): ImageDimensions? {
        if (b.size < 4 || b[0] != 0xFF.toByte() || b[1] != 0xD8.toByte()) return null
        var pos = 2
        var swapAxes = false
        while (pos + 1 < b.size) {
            if (b[pos] != 0xFF.toByte()) return null
            while (pos < b.size && b[pos] == 0xFF.toByte()) pos++
            if (pos >= b.size) return null
            val marker = b[pos].toInt() and 0xFF
            pos++
            if (marker == 0xD9 || marker == 0xDA) return null // EOI or SOS
            if (marker == 0x01 || (marker in 0xD0..0xD8)) continue
            if (pos + 2 > b.size) return null
            val segLen = u16be(b, pos)
            if (segLen < 2 || pos + segLen > b.size) {
                // SOF might still fit before buffer truncation if segLen extends slightly past, check SOF first
                if (isSofMarker(marker) && pos + 9 <= b.size) {
                    val h = u16be(b, pos + 3)
                    val w = u16be(b, pos + 5)
                    return if (swapAxes) valid(h, w) else valid(w, h)
                }
                return null
            }
            if (marker == 0xE1 && segLen >= 16) {
                val orient = parseExifOrientation(b, pos + 2, segLen - 2)
                if (orient in 5..8) swapAxes = true
            } else if (isSofMarker(marker) && segLen >= 7) {
                val h = u16be(b, pos + 3)
                val w = u16be(b, pos + 5)
                return if (swapAxes) valid(h, w) else valid(w, h)
            }
            pos += segLen
        }
        return null
    }

    private fun isSofMarker(m: Int): Boolean =
        m in 0xC0..0xC3 || m in 0xC5..0xC7 || m in 0xC9..0xCB || m in 0xCD..0xCF

    private fun parseExifOrientation(b: ByteArray, start: Int, len: Int): Int {
        if (len < 14 || start + len > b.size) return 1
        if (b[start] != 'E'.code.toByte() || b[start + 1] != 'x'.code.toByte() ||
            b[start + 2] != 'i'.code.toByte() || b[start + 3] != 'f'.code.toByte() ||
            b[start + 4] != 0.toByte() || b[start + 5] != 0.toByte()
        ) return 1
        val tiff = start + 6
        val limit = start + len
        val little = when {
            b[tiff] == 'I'.code.toByte() && b[tiff + 1] == 'I'.code.toByte() -> true
            b[tiff] == 'M'.code.toByte() && b[tiff + 1] == 'M'.code.toByte() -> false
            else -> return 1
        }
        val ifdOffset = if (little) s32le(b, tiff + 4) else u32be(b, tiff + 4)
        if (ifdOffset < 8 || tiff + ifdOffset + 2 > limit) return 1
        val dir = tiff + ifdOffset
        val count = if (little) u16le(b, dir) else u16be(b, dir)
        var entry = dir + 2
        for (i in 0 until count) {
            if (entry + 12 > limit) break
            val tag = if (little) u16le(b, entry) else u16be(b, entry)
            if (tag == 0x0112) {
                return if (little) u16le(b, entry + 8) else u16be(b, entry + 8)
            }
            entry += 12
        }
        return 1
    }

    private fun valid(w: Int, h: Int): ImageDimensions? =
        if (w in 1..65536 && h in 1..65536) ImageDimensions(w, h) else null

    private fun u16be(b: ByteArray, i: Int): Int =
        ((b[i].toInt() and 0xFF) shl 8) or (b[i + 1].toInt() and 0xFF)

    private fun u16le(b: ByteArray, i: Int): Int =
        (b[i].toInt() and 0xFF) or ((b[i + 1].toInt() and 0xFF) shl 8)

    private fun u24le(b: ByteArray, i: Int): Int =
        (b[i].toInt() and 0xFF) or ((b[i + 1].toInt() and 0xFF) shl 8) or ((b[i + 2].toInt() and 0xFF) shl 16)

    private fun u32be(b: ByteArray, i: Int): Int =
        ((b[i].toInt() and 0xFF) shl 24) or ((b[i + 1].toInt() and 0xFF) shl 16) or
            ((b[i + 2].toInt() and 0xFF) shl 8) or (b[i + 3].toInt() and 0xFF)

    private fun u32le(b: ByteArray, i: Int): Int =
        (b[i].toInt() and 0xFF) or ((b[i + 1].toInt() and 0xFF) shl 8) or
            ((b[i + 2].toInt() and 0xFF) shl 16) or ((b[i + 3].toInt() and 0xFF) shl 24)

    private fun s32le(b: ByteArray, i: Int): Int = u32le(b, i)
}

/** Localized reason shown on a retryable image failure tile (never raw English `BridgeError.message`). */
enum class InlineImageRetryReason {
    NotConnected,
    TimedOut,
    Failed,
}

/** How a markdown or mentioned image responds to a fetch/decode failure. */
sealed interface InlineImageFailureKind {
    /** Missing file, directory, outside home, too large, or not an image: collapse quietly for mentions. */
    data object HideQuietly : InlineImageFailureKind
    /** Bridge link, host, or network failed: keep the tile and retry on tap or reconnect. */
    data class Retryable(val reason: InlineImageRetryReason) : InlineImageFailureKind
}

/** Classifies an image loading error identically to iOS `InlineImageFailureDisposition.classify`. */
fun classifyInlineImageFailure(error: Throwable): InlineImageFailureKind {
    if (error is BridgeError) {
        error.problem?.kind?.let { kind ->
            return when (kind) {
                CallFailure.FileNotFound,
                CallFailure.NotAFile,
                CallFailure.OutsideHome,
                CallFailure.FileUnreadable,
                CallFailure.FileTooLarge,
                CallFailure.Unsupported,
                CallFailure.UnknownAgent -> InlineImageFailureKind.HideQuietly
                CallFailure.TimedOut -> InlineImageFailureKind.Retryable(InlineImageRetryReason.TimedOut)
                CallFailure.BridgeStopping,
                CallFailure.AgentNotReady,
                CallFailure.AgentRestarted,
                CallFailure.AgentExited,
                CallFailure.NotAttached,
                CallFailure.Reattach,
                CallFailure.UnknownSession -> InlineImageFailureKind.Retryable(InlineImageRetryReason.Failed)
                else -> InlineImageFailureKind.HideQuietly
            }
        }
        when (error.issue) {
            Issue.NotConnected -> return InlineImageFailureKind.Retryable(InlineImageRetryReason.NotConnected)
            Issue.TimedOut -> return InlineImageFailureKind.Retryable(InlineImageRetryReason.TimedOut)
            Issue.UnsupportedImage, Issue.FileTooLarge, Issue.ImageTooLarge -> return InlineImageFailureKind.HideQuietly
            else -> {}
        }
        return when (error.code) {
            BridgeError.CLOSED -> InlineImageFailureKind.Retryable(InlineImageRetryReason.NotConnected)
            BridgeError.TIMEOUT -> InlineImageFailureKind.Retryable(InlineImageRetryReason.TimedOut)
            BridgeError.NO_REPLY -> InlineImageFailureKind.Retryable(InlineImageRetryReason.Failed)
            -32005, -32006, FileLimits.FILE_TOO_LARGE -> InlineImageFailureKind.HideQuietly
            in 400..499 -> InlineImageFailureKind.HideQuietly
            in 500..599 -> InlineImageFailureKind.Retryable(InlineImageRetryReason.Failed)
            else -> InlineImageFailureKind.HideQuietly
        }
    }
    return when (error) {
        is SocketTimeoutException -> InlineImageFailureKind.Retryable(InlineImageRetryReason.TimedOut)
        is ConnectException, is UnknownHostException, is NoRouteToHostException -> InlineImageFailureKind.Retryable(InlineImageRetryReason.NotConnected)
        is IOException -> InlineImageFailureKind.Retryable(InlineImageRetryReason.Failed)
        else -> InlineImageFailureKind.HideQuietly
    }
}
