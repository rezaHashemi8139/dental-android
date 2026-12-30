package ir.dental.mobile.media

import android.media.AudioAttributes
import android.media.AudioFormat
import android.media.AudioTrack
import kotlin.concurrent.thread

/** Plays a file of [SpeechWav] from memory. [played] is called from its own thread, at the end with `isOver`. */
class Player(private val file: ByteArray, private val played: (millis: Long, isOver: Boolean) -> Unit) {
    @Volatile
    private var isStopped = false

    private val track = AudioTrack.Builder()
        .setAudioAttributes(SPEECH)
        .setAudioFormat(
            AudioFormat.Builder()
                .setEncoding(AudioFormat.ENCODING_PCM_16BIT)
                .setSampleRate(SpeechWav.RATE)
                .setChannelMask(AudioFormat.CHANNEL_OUT_MONO)
                .build(),
        )
        .setTransferMode(AudioTrack.MODE_STREAM)
        .build()

    private val worker = thread(name = "player") {
        try {
            play()
        } finally {
            track.release()
            file.fill(0)
        }
    }

    fun stop() {
        isStopped = true
        worker.join()
    }

    private fun play() {
        track.play()
        var at = SpeechWav.HEADER_BYTES
        val frames = (file.size - at) / SpeechWav.SAMPLE_BYTES
        var quiet = 0
        var last = 0
        while (!isStopped) {
            if (at < file.size) {
                val written = track.write(file, at, minOf(PART_BYTES, file.size - at), AudioTrack.WRITE_NON_BLOCKING)
                if (written < 0) break
                at += written
                // Lets out what is shorter than the track's own buffer.
                if (at == file.size) track.stop()
            }
            Thread.sleep(STEP_MILLIS)
            // Some phones never count the last frames, and set the count back to 0 when they are done.
            val now = maxOf(last, track.playbackHeadPosition)
            quiet = if (now == last) quiet + 1 else 0
            last = now
            if (now >= frames || quiet > if (at == file.size) QUIET_STEPS else STUCK_STEPS) break
            played(now * 1000L / SpeechWav.RATE, false)
        }
        if (!isStopped) played(frames * 1000L / SpeechWav.RATE, true)
    }

    companion object {
        val SPEECH: AudioAttributes = AudioAttributes.Builder()
            .setUsage(AudioAttributes.USAGE_MEDIA)
            .setContentType(AudioAttributes.CONTENT_TYPE_SPEECH)
            .build()
    }
}

private const val PART_BYTES = 32 * 1024
private const val STEP_MILLIS = 50L
private const val QUIET_STEPS = 10
private const val STUCK_STEPS = 100
