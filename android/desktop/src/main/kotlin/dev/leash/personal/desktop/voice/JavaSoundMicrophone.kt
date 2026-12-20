package dev.leash.personal.desktop.voice

import dev.leash.personal.core.voice.MicrophoneFailure
import dev.leash.personal.core.voice.Pcm16Converter
import dev.leash.personal.core.voice.VoiceAudioConstants
import dev.leash.personal.core.voice.VoiceMicrophone
import javax.sound.sampled.AudioFormat
import javax.sound.sampled.AudioSystem
import javax.sound.sampled.DataLine
import javax.sound.sampled.LineUnavailableException
import javax.sound.sampled.TargetDataLine

/**
 * The PC's default recording device through javax.sound (ios AudioEngineWorker): opened on its own thread, since a
 * Bluetooth headset can take seconds to wake, at 16 kHz mono when the device offers it, else at 48 / 44.1 kHz (mono or
 * stereo) converted to 16 kHz mono ([Pcm16Converter]). Nothing touches the audio system before [start].
 *
 * It never names the input ([VoiceMicrophone.Listener.onDevice]): Java Sound takes the default line from DirectSound's
 * "Primary Sound Capture Driver", an alias of the system default whose Mixer.Info carries no device name, and nothing in
 * javax.sound.sampled maps it to the named capture mixer behind it.
 */
internal class JavaSoundMicrophone : VoiceMicrophone {
    @Volatile private var line: TargetDataLine? = null
    @Volatile private var stopped = false

    override fun start(listener: VoiceMicrophone.Listener) {
        stopped = false
        Thread({ capture(listener) }, "leash-microphone").apply { isDaemon = true }.start()
    }

    override fun stop() {
        stopped = true
        // closing the line ends a blocked read
        line?.let { l -> runCatching { l.stop() }; runCatching { l.close() } }
        line = null
    }

    private fun capture(listener: VoiceMicrophone.Listener) {
        val opened = try {
            open()
        } catch (_: SecurityException) {
            listener.onFailure(MicrophoneFailure.PermissionDenied)
            return
        } catch (e: LineUnavailableException) {
            listener.onFailure(MicrophoneFailure.StartFailed(null, e.message ?: e.javaClass.simpleName))
            return
        } catch (e: IllegalArgumentException) {
            listener.onFailure(MicrophoneFailure.StartFailed(null, e.message ?: e.javaClass.simpleName))
            return
        }
        if (opened == null) {
            listener.onFailure(if (AudioSystem.getTargetLineInfo(DataLine.Info(TargetDataLine::class.java, null)).isEmpty()) MicrophoneFailure.NoInputDevice else MicrophoneFailure.InvalidFormat(null))
            return
        }
        val (l, format) = opened
        if (stopped) {
            runCatching { l.close() }
            return
        }
        line = l
        l.start()
        listener.onReady()
        val converter = if (format.sampleRate.toInt() == VoiceAudioConstants.PCM_SAMPLE_RATE && format.channels == 1 && !format.isBigEndian) null
        else Pcm16Converter(format.sampleRate.toInt(), format.channels, format.isBigEndian)
        // 100 ms of the device's format per read
        val buf = ByteArray(format.frameSize * (format.sampleRate.toInt() / 10))
        while (!stopped) {
            val n = try {
                l.read(buf, 0, buf.size)
            } catch (e: Exception) {
                if (!stopped) listener.onInterrupted(MicrophoneFailure.CaptureFailed(e.message ?: e.javaClass.simpleName))
                break
            }
            if (stopped) break
            if (n <= 0) {
                if (!l.isOpen) {
                    listener.onInterrupted(MicrophoneFailure.CaptureFailed(null))
                    break
                }
                continue
            }
            if (converter == null) {
                listener.onAudio(buf, n)
            } else {
                val out = converter.convert(buf, n)
                if (out.isNotEmpty()) listener.onAudio(out, out.size)
            }
        }
        runCatching { l.close() }
    }

    /** The default input in the first format it takes, opened; null when none fits. */
    private fun open(): Pair<TargetDataLine, AudioFormat>? {
        for (format in FORMATS) {
            val info = DataLine.Info(TargetDataLine::class.java, format)
            if (!AudioSystem.isLineSupported(info)) continue
            val l = AudioSystem.getLine(info) as TargetDataLine
            l.open(format, format.frameSize * (format.sampleRate.toInt() / 5))
            return l to format
        }
        return null
    }

    private companion object {
        val FORMATS = listOf(
            AudioFormat(16_000f, 16, 1, true, false),
            AudioFormat(48_000f, 16, 1, true, false),
            AudioFormat(44_100f, 16, 1, true, false),
            AudioFormat(48_000f, 16, 2, true, false),
            AudioFormat(44_100f, 16, 2, true, false),
        )
    }
}
