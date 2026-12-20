package dev.leash.personal.core.voice

import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.ExperimentalCoroutinesApi
import kotlinx.coroutines.test.TestScope
import kotlinx.coroutines.test.advanceTimeBy
import kotlinx.coroutines.test.runCurrent
import kotlinx.coroutines.test.runTest
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

@OptIn(ExperimentalCoroutinesApi::class)
class VoiceDictationTest {
    private class FakeMic : VoiceMicrophone {
        var listener: VoiceMicrophone.Listener? = null
        var stops = 0
        override fun start(listener: VoiceMicrophone.Listener) { this.listener = listener }
        override fun stop() { stops++ }
    }

    private class FakeTranscriber : VoiceTranscriber {
        override var onReady: (() -> Unit)? = null
        override var onTranscript: ((GeminiTranscribeUpdate) -> Unit)? = null
        override var onFinalized: ((String) -> Unit)? = null
        override var onError: ((String) -> Unit)? = null
        var config: GeminiTranscribeConfig? = null
        val sent = mutableListOf<ByteArray>()
        var finished: ByteArray? = null
        var disconnected = false
        override fun connect(config: GeminiTranscribeConfig) { this.config = config }
        override fun sendAudio(pcm16Data: ByteArray) { sent += pcm16Data }
        override fun finish(trailingAudio: ByteArray) { finished = trailingAudio }
        override fun disconnect(graceful: Boolean) { disconnected = true }
    }

    private class Rig(scope: CoroutineScope) {
        val mics = mutableListOf<FakeMic>()
        val clients = mutableListOf<FakeTranscriber>()
        val dictation = VoiceDictation(scope, { FakeMic().also { mics += it } }, { FakeTranscriber().also { clients += it } }, nowMs = { 0L })
        var draft = ""
        val notices = mutableListOf<VoiceNotice>()
        val mic get() = mics.last()
        val client get() = clients.last()
        val snap get() = dictation.state.value

        fun toggle(owner: String = "chat.a", config: GeminiTranscribeConfig = CONFIG) =
            dictation.toggle(owner, draft, config, { draft = it }, { notices += it })
    }

    private fun TestScope.rig() = Rig(backgroundScope)

    /** Lets the paced reveal finish: it runs in backgroundScope, which advanceUntilIdle doesn't wait for. */
    private fun TestScope.settle() {
        advanceTimeBy(2_000)
        runCurrent()
    }

    @Test fun aMissingKeyOnlyNotifies() = runTest {
        val r = rig()
        r.toggle(config = CONFIG.copy(apiKey = " "))
        runCurrent()
        assertEquals(listOf<VoiceNotice>(VoiceNotice.MissingApiKey), r.notices)
        assertTrue(r.mics.isEmpty())
        assertFalse(r.dictation.isRecording("chat.a"))
    }

    @Test fun theMicrophoneOpensThenTheServiceConnects() = runTest {
        val r = rig()
        r.draft = "fix"
        r.toggle()
        assertTrue(r.snap.isPreparingMicrophone)
        assertTrue(r.dictation.isRecording("chat.a"))
        assertEquals("fix ", r.snap.activeBasePrefix)
        r.mic.listener!!.onReady()
        runCurrent()
        assertTrue(r.snap.isRecording && r.snap.isConnecting && !r.snap.isPreparingMicrophone)
        assertEquals(CONFIG, r.client.config)
        r.client.onReady!!()
        assertFalse(r.snap.isConnecting)
    }

    @Test fun aSlowMicrophoneSaysSoThenGivesUp() = runTest {
        val r = rig()
        r.toggle()
        r.mic.listener!!.onDevice("Headset")
        advanceTimeBy(VoiceDictation.SLOW_HANDSHAKE_MS + 10)
        assertTrue(r.snap.isSlowMicrophoneHandshake)
        assertEquals("Headset", r.snap.connectingDeviceName)
        advanceTimeBy(VoiceDictation.HANDSHAKE_TIMEOUT_MS)
        assertEquals(listOf<VoiceNotice>(VoiceNotice.MicrophoneTimeout("Headset")), r.notices)
        assertEquals(VoiceInputSnapshot(), r.snap)
        assertEquals(1, r.mic.stops)
    }

    @Test fun aMicrophoneFailureResetsAndNotifies() = runTest {
        val r = rig()
        r.toggle()
        r.mic.listener!!.onFailure(MicrophoneFailure.NoInputDevice)
        runCurrent()
        assertEquals(listOf<VoiceNotice>(VoiceNotice.Microphone(MicrophoneFailure.NoInputDevice)), r.notices)
        assertEquals(VoiceInputSnapshot(), r.snap)
    }

    @Test fun audioGoesOutInChunksWithTheLevel() = runTest {
        val r = rig()
        r.toggle()
        r.mic.listener!!.onReady()
        runCurrent()
        val loud = ByteArray(VoiceAudioConstants.PCM_CHUNK_BYTES + 10) { if (it % 2 == 1) 0x40 else 0 }
        r.mic.listener!!.onAudio(loud, loud.size)
        runCurrent()
        assertEquals(1, r.client.sent.size)
        assertEquals(VoiceAudioConstants.PCM_CHUNK_BYTES, r.client.sent[0].size)
        assertTrue(r.snap.audioLevel > 0f)
    }

    @Test fun interimWordsArePacedIntoTheDraft() = runTest {
        val r = rig()
        r.draft = "note"
        r.toggle()
        r.mic.listener!!.onReady()
        runCurrent()
        r.client.onTranscript!!(GeminiTranscribeUpdate(committed = "", interim = "hello world", didFinalize = false))
        runCurrent()
        assertTrue(r.snap.liveRevealedText.length < "hello world".length)
        settle()
        assertEquals("hello world", r.snap.liveRevealedText)
        assertEquals("note hello world", r.draft)
    }

    @Test fun stoppingFinalizesThenHoldsThePolishedText() = runTest {
        val r = rig()
        r.toggle()
        r.mic.listener!!.onReady()
        runCurrent()
        r.client.onTranscript!!(GeminiTranscribeUpdate(committed = "", interim = "um so hello", didFinalize = false))
        settle()
        r.toggle()
        assertTrue(r.snap.isFinalizing)
        assertNotNull(r.client.finished)
        assertEquals(1, r.mic.stops)
        r.client.onFinalized!!("So, hello.")
        assertEquals("So, hello.", r.draft)
        assertTrue(r.snap.isShowingPolishCompletion)
        assertTrue(r.snap.polishedChangedIndices.isNotEmpty())
        advanceTimeBy(VoiceDictation.POLISH_COMPLETION_HOLD_MS + 10)
        assertEquals(VoiceInputSnapshot(), r.snap)
    }

    @Test fun aServiceErrorKeepsWhatWasSaid() = runTest {
        val r = rig()
        r.toggle()
        r.mic.listener!!.onReady()
        runCurrent()
        r.client.onTranscript!!(GeminiTranscribeUpdate(committed = "kept", interim = "", didFinalize = false))
        r.client.onTranscript!!(GeminiTranscribeUpdate(committed = "kept", interim = "kept words", didFinalize = false))
        settle()
        r.client.onError!!("AI Studio: quota")
        assertEquals("kept words", r.draft)
        assertEquals(listOf<VoiceNotice>(VoiceNotice.Transcription("AI Studio: quota")), r.notices)
        assertTrue(r.client.disconnected)
        assertEquals(VoiceInputSnapshot(), r.snap)
    }

    @Test fun anotherComposerTakesOverWithoutFinalizing() = runTest {
        val r = rig()
        r.toggle(owner = "chat.a")
        r.mic.listener!!.onReady()
        runCurrent()
        val first = r.client
        r.toggle(owner = "chat.b")
        assertTrue(first.disconnected)
        assertNull(first.finished)
        assertTrue(r.snap.isPreparingMicrophone)
        assertEquals("chat.b", r.snap.activeOwnerId)
        // the first microphone's late callbacks are ignored
        r.mics.first().listener!!.onReady()
        runCurrent()
        assertTrue(r.snap.isPreparingMicrophone)
    }

    @Test fun aChangedInputStillFinalizes() = runTest {
        val r = rig()
        r.toggle()
        r.mic.listener!!.onReady()
        runCurrent()
        r.mic.listener!!.onInterrupted(MicrophoneFailure.DeviceChanged)
        runCurrent()
        assertTrue(r.snap.isFinalizing)
        assertEquals(listOf<VoiceNotice>(VoiceNotice.Microphone(MicrophoneFailure.DeviceChanged)), r.notices)
    }

    @Test fun restartingKeepsTheSpokenTextAsTheNewPrefix() = runTest {
        val r = rig()
        r.draft = "a"
        r.toggle()
        r.mic.listener!!.onReady()
        runCurrent()
        r.client.onTranscript!!(GeminiTranscribeUpdate(committed = "", interim = "b", didFinalize = false))
        settle()
        r.dictation.restart(CONFIG.copy(languageCodes = listOf("zh-CN")))
        assertEquals("a b ", r.snap.activeBasePrefix)
        r.mic.listener!!.onReady()
        runCurrent()
        assertEquals(listOf("zh-CN"), r.client.config?.languageCodes)
    }

    @Test fun revealSpeedsUpWithTheBacklog() {
        assertEquals(16L, VoiceDictation.revealDelayMs(13))
        assertEquals(26L, VoiceDictation.revealDelayMs(6))
        assertEquals(38L, VoiceDictation.revealDelayMs(1))
    }

    private companion object {
        val CONFIG = GeminiTranscribeConfig(apiKey = "key", languageCodes = emptyList(), mode = GeminiTranscriptionMode.Smart, customVocabulary = listOf("Leash"))
    }
}
