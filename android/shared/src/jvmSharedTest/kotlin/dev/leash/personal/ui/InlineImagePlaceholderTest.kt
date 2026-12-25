package dev.leash.personal.ui

import dev.leash.personal.core.AppModel
import dev.leash.personal.core.BridgeError
import dev.leash.personal.core.FakeLink
import dev.leash.personal.core.FileLimits
import dev.leash.personal.core.InMemorySettingsStore
import dev.leash.personal.core.Issue
import dev.leash.personal.core.Settings
import dev.leash.personal.core.fetchImageFile
import dev.leash.personal.core.get
import dev.leash.personal.core.int
import dev.leash.personal.core.protocol.CallFailure
import dev.leash.personal.core.protocol.CallProblem
import dev.leash.personal.core.protocol.FileChunk
import dev.leash.personal.core.protocol.toProtocolJson
import dev.leash.personal.ui.markdown.ImageDimensions
import dev.leash.personal.ui.markdown.ImageHeaderSize
import dev.leash.personal.ui.markdown.InlineImageFailureKind
import dev.leash.personal.ui.markdown.InlineImageRetryReason
import dev.leash.personal.ui.markdown.classifyInlineImageFailure
import java.io.ByteArrayOutputStream
import java.io.IOException
import java.net.ConnectException
import java.net.SocketTimeoutException
import java.util.Base64
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.ExperimentalCoroutinesApi
import kotlinx.coroutines.launch
import kotlinx.coroutines.test.runTest
import org.junit.Assert.assertArrayEquals
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Assert.fail
import org.junit.Test

@OptIn(ExperimentalCoroutinesApi::class)
class InlineImagePlaceholderTest {
    private fun rig(scope: kotlinx.coroutines.CoroutineScope): Pair<AppModel, FakeLink> {
        val link = FakeLink()
        return AppModel(scope, InMemorySettingsStore(Settings(host = "h", token = "t")), link) to link
    }

    private fun fakePng(width: Int, height: Int, payloadBytes: Int = 64): ByteArray {
        val out = ByteArrayOutputStream()
        out.write(byteArrayOf(0x89.toByte(), 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A))
        out.write(byteArrayOf(0, 0, 0, 13))
        out.write("IHDR".toByteArray())
        out.write(byteArrayOf((width shr 24).toByte(), (width shr 16).toByte(), (width shr 8).toByte(), width.toByte()))
        out.write(byteArrayOf((height shr 24).toByte(), (height shr 16).toByte(), (height shr 8).toByte(), height.toByte()))
        out.write(byteArrayOf(8, 2, 0, 0, 0))
        out.write(ByteArray(payloadBytes) { (it % 251).toByte() })
        return out.toByteArray()
    }

    private fun fakeGif(width: Int, height: Int): ByteArray = byteArrayOf(
        'G'.code.toByte(), 'I'.code.toByte(), 'F'.code.toByte(), '8'.code.toByte(), '9'.code.toByte(), 'a'.code.toByte(),
        (width and 0xFF).toByte(), ((width shr 8) and 0xFF).toByte(),
        (height and 0xFF).toByte(), ((height shr 8) and 0xFF).toByte(),
    )

    private fun fakeJpeg(width: Int, height: Int, rotated90: Boolean = false): ByteArray {
        val out = ByteArrayOutputStream()
        out.write(byteArrayOf(0xFF.toByte(), 0xD8.toByte()))
        if (rotated90) {
            // Minimal APP1 EXIF header (little-endian TIFF) with orientation tag 0x0112 = 6 (90° CW)
            val exif = byteArrayOf(
                'E'.code.toByte(), 'x'.code.toByte(), 'i'.code.toByte(), 'f'.code.toByte(), 0, 0,
                'I'.code.toByte(), 'I'.code.toByte(), 42, 0, 8, 0, 0, 0,
                1, 0, // 1 IFD entry
                0x12, 0x01, 3, 0, 1, 0, 0, 0, 6, 0, 0, 0,
                0, 0, 0, 0,
            )
            val len = exif.size + 2
            out.write(byteArrayOf(0xFF.toByte(), 0xE1.toByte(), (len shr 8).toByte(), (len and 0xFF).toByte()))
            out.write(exif)
        }
        // SOF0 segment: length = 11, precision = 8, height, width, 1 component
        out.write(
            byteArrayOf(
                0xFF.toByte(), 0xC0.toByte(), 0x00, 0x0B, 0x08,
                (height shr 8).toByte(), (height and 0xFF).toByte(),
                (width shr 8).toByte(), (width and 0xFF).toByte(),
                0x01, 0x01, 0x11, 0x00,
            ),
        )
        return out.toByteArray()
    }

    @Test fun headerSizeParsesPngGifJpegAndRejectsNonImage() {
        assertEquals(ImageDimensions(1200, 675), ImageHeaderSize.parse(fakePng(1200, 675).copyOf(24)))
        assertEquals(ImageDimensions(600, 1200), ImageHeaderSize.parse(fakePng(600, 1200).copyOf(32)))
        assertEquals(ImageDimensions(600, 600), ImageHeaderSize.parse(fakePng(600, 600).copyOf(24)))
        assertEquals(ImageDimensions(320, 240), ImageHeaderSize.parse(fakeGif(320, 240)))
        assertEquals(ImageDimensions(800, 450), ImageHeaderSize.parse(fakeJpeg(800, 450)))
        assertEquals(ImageDimensions(450, 800), ImageHeaderSize.parse(fakeJpeg(800, 450, rotated90 = true)))
        assertNull(ImageHeaderSize.parse("plain text file".toByteArray()))
        assertNull(ImageHeaderSize.parse(byteArrayOf(1, 2, 3)))
    }

    @Test fun failureClassificationSeparatesMissingAndNonImageFromConnectionErrors() {
        val hideCases = listOf(
            BridgeError(-32603, "ENOENT", problem = CallProblem(CallFailure.FileNotFound, path = "/a.png")),
            BridgeError(-32006, "not a file", problem = CallProblem(CallFailure.NotAFile, path = "/dir")),
            BridgeError(-32005, "outside", problem = CallProblem(CallFailure.OutsideHome, path = "/etc/a.png")),
            BridgeError(-32603, "EACCES", problem = CallProblem(CallFailure.FileUnreadable, path = "/a.png")),
            BridgeError(FileLimits.FILE_TOO_LARGE, "too large", problem = CallProblem(CallFailure.FileTooLarge)),
            BridgeError(-3, "bad format", issue = Issue.UnsupportedImage),
            BridgeError(404, "Not Found"),
        )
        for (e in hideCases) {
            assertEquals("Expected HideQuietly for ${e.message}", InlineImageFailureKind.HideQuietly, classifyInlineImageFailure(e))
        }

        assertEquals(InlineImageFailureKind.Retryable(InlineImageRetryReason.NotConnected), classifyInlineImageFailure(BridgeError.notConnected()))
        assertEquals(InlineImageFailureKind.Retryable(InlineImageRetryReason.NotConnected), classifyInlineImageFailure(ConnectException("refused")))
        assertEquals(InlineImageFailureKind.Retryable(InlineImageRetryReason.TimedOut), classifyInlineImageFailure(BridgeError.timeout()))
        assertEquals(InlineImageFailureKind.Retryable(InlineImageRetryReason.TimedOut), classifyInlineImageFailure(BridgeError(-32001, "timed out", problem = CallProblem(CallFailure.TimedOut))))
        assertEquals(InlineImageFailureKind.Retryable(InlineImageRetryReason.TimedOut), classifyInlineImageFailure(SocketTimeoutException("timeout")))

        val failedCases = listOf(
            BridgeError(BridgeError.NO_REPLY, "no reply"),
            BridgeError(-32001, "stopping", problem = CallProblem(CallFailure.BridgeStopping)),
            BridgeError(-32001, "not ready", problem = CallProblem(CallFailure.AgentNotReady)),
            BridgeError(-32004, "not attached", problem = CallProblem(CallFailure.NotAttached)),
            BridgeError(503, "Service Unavailable"),
            IOException("socket reset"),
        )
        for (e in failedCases) {
            assertEquals("Expected Retryable(Failed) for ${e.message}", InlineImageFailureKind.Retryable(InlineImageRetryReason.Failed), classifyInlineImageFailure(e))
        }
    }

    @Test fun fetchImageFileReportsEarlyDimensionsFromFirstChunkAndReassemblesAllBytes() = runTest {
        val (model, link) = rig(backgroundScope)
        val full = fakePng(1200, 675, payloadBytes = 200)
        val seenDims = mutableListOf<Pair<Int, ImageDimensions>>()
        var calls = 0
        link.on("bridge/readFileChunk") { p ->
            calls++
            val off = p["offset"].int ?: 0
            val len = p["length"].int ?: 64
            val end = minOf(full.size, off + len)
            val slice = full.copyOfRange(off, end)
            FileChunk(
                path = "/config/workspace/qr.png",
                size = full.size.toLong(),
                offset = off.toLong(),
                bytes = slice.size.toLong(),
                eof = end >= full.size,
                mimeType = "image/png",
                binary = off == 0,
                data = Base64.getEncoder().encodeToString(slice),
            ).toProtocolJson()
        }

        val fetched = model.fetchImageFile(
            path = "/config/workspace/qr.png",
            agent = "claude",
            sessionId = "s1",
            firstChunkBytes = 64,
            chunkBytes = 100,
            onDimensions = { dims -> seenDims += calls to dims },
        )

        assertArrayEquals(full, fetched.data)
        assertEquals("qr.png", fetched.name)
        assertEquals(listOf(1 to ImageDimensions(1200, 675)), seenDims)
        assertTrue("Expected multi-chunk fetch", calls >= 2)
    }

    @Test fun fetchImageFileCompletesSmallImagesInOneRoundTrip() = runTest {
        val (model, link) = rig(backgroundScope)
        val small = fakePng(600, 600, payloadBytes = 32)
        link.on("bridge/readFileChunk") { _ ->
            FileChunk(
                path = "/config/workspace/qr.png",
                size = small.size.toLong(),
                offset = 0,
                bytes = small.size.toLong(),
                eof = true,
                mimeType = "image/png",
                binary = true,
                data = Base64.getEncoder().encodeToString(small),
            ).toProtocolJson()
        }

        val fetched = model.fetchImageFile("/config/workspace/qr.png", "claude", "s1")
        assertArrayEquals(small, fetched.data)
        assertEquals(1, link.callsOf("bridge/readFileChunk").size)
    }

    @Test fun fetchImageFileAbortsImmediatelyWhenChunkReportsSizeOverCap() = runTest {
        val (model, link) = rig(backgroundScope)
        link.on("bridge/readFileChunk") { _ ->
            FileChunk(
                path = "/config/workspace/huge.png",
                size = (FileLimits.MAX_INLINE_IMAGE_BYTES + 1024).toLong(),
                offset = 0,
                bytes = 16,
                eof = false,
                mimeType = "image/png",
                binary = true,
                data = Base64.getEncoder().encodeToString(ByteArray(16)),
            ).toProtocolJson()
        }

        try {
            model.fetchImageFile("/config/workspace/huge.png", "claude", "s1")
            fail("Expected too-large error")
        } catch (e: BridgeError) {
            assertEquals(FileLimits.FILE_TOO_LARGE, e.code)
            assertEquals(InlineImageFailureKind.HideQuietly, classifyInlineImageFailure(e))
        }
        assertEquals(1, link.callsOf("bridge/readFileChunk").size)
    }

    @Test fun fetchImageFileCapsChunksAt256KBAndStopsBetweenChunksOnCancel() = runTest {
        val (model, link) = rig(backgroundScope)
        val total = 600 * 1024
        val full = fakePng(1200, 675, payloadBytes = total)
        val requestedLengths = mutableListOf<Int>()
        link.on("bridge/readFileChunk") { p ->
            val off = p["offset"].int ?: 0
            val len = p["length"].int ?: 0
            requestedLengths += len
            val end = minOf(full.size, off + len)
            val slice = full.copyOfRange(off, end)
            FileChunk(
                path = "/config/workspace/large.png",
                size = full.size.toLong(),
                offset = off.toLong(),
                bytes = slice.size.toLong(),
                eof = end >= full.size,
                mimeType = "image/png",
                binary = off == 0,
                data = Base64.getEncoder().encodeToString(slice),
            ).toProtocolJson()
        }

        val fetched = model.fetchImageFile("/config/workspace/large.png", "claude", "s1", chunkBytes = 2 * 1024 * 1024)
        assertArrayEquals(full, fetched.data)
        assertEquals(64 * 1024, requestedLengths.first())
        assertTrue("All chunk lengths must be <= 256 KB, got $requestedLengths", requestedLengths.all { it <= 256 * 1024 })
        assertTrue(requestedLengths.size >= 3)

        // Cancellation between chunks stops further bridge/readFileChunk calls.
        var cancelCalls = 0
        var caughtCancel = false
        var job: kotlinx.coroutines.Job? = null
        link.on("bridge/readFileChunk") { p ->
            cancelCalls++
            val off = p["offset"].int ?: 0
            val len = p["length"].int ?: 64 * 1024
            val end = minOf(full.size, off + len)
            val slice = full.copyOfRange(off, end)
            if (cancelCalls == 1) job?.cancel()
            FileChunk(
                path = "/config/workspace/large.png",
                size = full.size.toLong(),
                offset = off.toLong(),
                bytes = slice.size.toLong(),
                eof = false,
                mimeType = "image/png",
                binary = off == 0,
                data = Base64.getEncoder().encodeToString(slice),
            ).toProtocolJson()
        }
        job = launch {
            try {
                model.fetchImageFile("/config/workspace/large.png", "claude", "s1")
            } catch (_: CancellationException) {
                caughtCancel = true
            }
        }
        job.join()
        assertTrue(caughtCancel)
        assertEquals(1, cancelCalls)
    }
}
