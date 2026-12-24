package ir.dental.mobile.media

import android.annotation.SuppressLint
import android.media.AudioFormat
import android.media.AudioRecord
import android.media.MediaRecorder
import java.nio.ShortBuffer
import kotlin.concurrent.thread
import kotlin.math.abs

/**
 * One recording from the microphone into memory, never into a file (FR-27, AC-39). It ends by itself after two minutes;
 * [heard] is called from the recording's own thread.
 */
class Recorder(private val heard: (millis: Long, level: Double, isFull: Boolean) -> Unit) {
    private val wav = SpeechWav(MAX_RECORDING_SECONDS)
    private val microphone = open()
    private var file: ByteArray? = null

    @Volatile
    private var isEnding = false

    private val worker = thread(name = "recorder") {
        try {
            read()
            file = wav.finish()
        } finally {
            wav.wipe()
            microphone.release()
        }
    }

    /** Ends the recording and gives its WAV file. Null when nothing was heard. */
    fun stop(): ByteArray? {
        isEnding = true
        worker.join()
        return file?.takeIf { it.size > SpeechWav.HEADER_BYTES }
    }

    fun discard() {
        stop()?.fill(0)
    }

    private fun read() {
        val part = ShortArray(microphone.sampleRate / PARTS_PER_SECOND)
        while (!isEnding && !wav.isFull) {
            val count = microphone.read(part, 0, part.size)
            // The microphone is gone; what was heard until now stays.
            if (count < 0) break
            wav.add(ShortBuffer.wrap(part, 0, count))
            val loudest = (0 until count).maxOfOrNull { abs(part[it].toInt()) } ?: 0
            heard(wav.millis, loudest / 32768.0, wav.isFull)
        }
        part.fill(0)
    }

    /** 16 kHz where the phone can, otherwise a rate every phone has. */
    @SuppressLint("MissingPermission") // The app asks before it records; without it the microphone does not start.
    private fun open(): AudioRecord {
        for (rate in listOf(SpeechWav.RATE, 48_000, 44_100)) {
            val least = AudioRecord.getMinBufferSize(rate, AudioFormat.CHANNEL_IN_MONO, AudioFormat.ENCODING_PCM_16BIT)
            if (least <= 0) continue
            val size = maxOf(least, rate * SpeechWav.SAMPLE_BYTES)
            val record = AudioRecord(MediaRecorder.AudioSource.MIC, rate, AudioFormat.CHANNEL_IN_MONO, AudioFormat.ENCODING_PCM_16BIT, size)
            if (record.state == AudioRecord.STATE_INITIALIZED) {
                record.startRecording()
                if (record.recordingState == AudioRecord.RECORDSTATE_RECORDING) {
                    wav.format(rate, 1)
                    return record
                }
            }
            record.release()
        }
        throw IllegalStateException("no microphone")
    }
}

private const val MAX_RECORDING_SECONDS = 120
private const val PARTS_PER_SECOND = 10
