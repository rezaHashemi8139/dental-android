package ir.dental.mobile.media

import android.media.AudioFormat
import android.media.MediaCodec
import android.media.MediaDataSource
import android.media.MediaExtractor
import android.media.MediaFormat
import android.os.SystemClock
import java.nio.ByteBuffer
import java.nio.ByteOrder
import java.nio.ShortBuffer
import kotlin.math.roundToInt

/**
 * A picked sound file as the server's WAV form (FR-36), by the phone's own decoders and in memory only.
 * What can be refused is refused before decoding; what a file says about its own length is not trusted after that.
 */
fun speechFrom(file: ByteArray, isStopped: () -> Boolean): ByteArray {
    val extractor = MediaExtractor()
    val wav = SpeechWav(MAX_FILE_SECONDS)
    try {
        extractor.setDataSource(InMemory(file))
        val tracks = (0 until extractor.trackCount).map { it to extractor.getTrackFormat(it) }
        val (index, format) = tracks.firstOrNull { it.second.mime.startsWith("audio/") } ?: throw Refused(Refused.Reason.UNREADABLE)
        if (tracks.any { it.second.mime.startsWith("video/") }) throw Refused(Refused.Reason.UNREADABLE)
        val micros = if (format.containsKey(MediaFormat.KEY_DURATION)) format.getLong(MediaFormat.KEY_DURATION) else 0
        if (micros > MAX_FILE_SECONDS * 1_000_000L + ROUNDING_MILLIS * 1000) throw Refused(Refused.Reason.TOO_LONG)
        extractor.selectTrack(index)
        decode(extractor, format, wav, isStopped)
        if (wav.millis == 0L) throw Refused(Refused.Reason.UNREADABLE)
        return wav.finish()
    } catch (refused: Refused) {
        throw refused
    } catch (_: Exception) {
        // The decoders answer a broken file with many kinds of exceptions.
        throw Refused(Refused.Reason.UNREADABLE)
    } finally {
        wav.wipe()
        extractor.release()
    }
}

private fun decode(extractor: MediaExtractor, format: MediaFormat, wav: SpeechWav, isStopped: () -> Boolean) {
    val codec = MediaCodec.createDecoderByType(format.mime)
    try {
        codec.configure(format, null, null, 0)
        codec.start()
        val info = MediaCodec.BufferInfo()
        var encoding = AudioFormat.ENCODING_PCM_16BIT
        var allRead = false
        var lastProgress = SystemClock.elapsedRealtime()
        while (true) {
            if (isStopped()) throw Refused(Refused.Reason.STOPPED)
            if (SystemClock.elapsedRealtime() - lastProgress > STUCK_MILLIS) throw Refused(Refused.Reason.UNREADABLE)
            if (!allRead) {
                val input = codec.dequeueInputBuffer(WAIT_MICROS)
                if (input >= 0) {
                    val size = extractor.readSampleData(codec.getInputBuffer(input)!!, 0)
                    allRead = size < 0
                    if (allRead) {
                        codec.queueInputBuffer(input, 0, 0, 0, MediaCodec.BUFFER_FLAG_END_OF_STREAM)
                    } else {
                        codec.queueInputBuffer(input, 0, size, extractor.sampleTime, 0)
                        extractor.advance()
                    }
                    lastProgress = SystemClock.elapsedRealtime()
                }
            }
            val output = codec.dequeueOutputBuffer(info, WAIT_MICROS)
            if (output == MediaCodec.INFO_OUTPUT_FORMAT_CHANGED) {
                val now = codec.outputFormat
                encoding = if (now.containsKey(MediaFormat.KEY_PCM_ENCODING)) now.getInteger(MediaFormat.KEY_PCM_ENCODING) else encoding
                wav.format(now.getInteger(MediaFormat.KEY_SAMPLE_RATE), now.getInteger(MediaFormat.KEY_CHANNEL_COUNT))
            }
            if (output < 0) continue
            if (info.size > 0) {
                val bytes = codec.getOutputBuffer(output)!!
                bytes.position(info.offset).limit(info.offset + info.size)
                wav.add(samples(bytes, encoding))
                lastProgress = SystemClock.elapsedRealtime()
            }
            codec.releaseOutputBuffer(output, false)
            if (wav.dropped > ROUNDING_MILLIS * SpeechWav.RATE / 1000) throw Refused(Refused.Reason.TOO_LONG)
            if (info.flags and MediaCodec.BUFFER_FLAG_END_OF_STREAM != 0) return
        }
    } finally {
        codec.release()
    }
}

private fun samples(bytes: ByteBuffer, encoding: Int): ShortBuffer {
    val inOrder = bytes.slice().order(ByteOrder.nativeOrder())
    return when (encoding) {
        AudioFormat.ENCODING_PCM_16BIT -> inOrder.asShortBuffer()
        AudioFormat.ENCODING_PCM_FLOAT -> {
            val floats = inOrder.asFloatBuffer()
            ShortBuffer.wrap(ShortArray(floats.remaining()) { (floats.get().coerceIn(-1f, 1f) * Short.MAX_VALUE).roundToInt().toShort() })
        }
        else -> throw Refused(Refused.Reason.UNREADABLE)
    }
}

private val MediaFormat.mime get() = getString(MediaFormat.KEY_MIME).orEmpty()

private class InMemory(private val file: ByteArray) : MediaDataSource() {
    override fun getSize() = file.size.toLong()

    override fun readAt(position: Long, buffer: ByteArray, offset: Int, size: Int): Int {
        if (position < 0 || position >= file.size) return -1
        val count = minOf(size, file.size - position.toInt())
        file.copyInto(buffer, offset, position.toInt(), position.toInt() + count)
        return count
    }

    override fun close() = Unit
}

/** As picked, before decoding (FR-36). */
const val MAX_AUDIO_FILE_BYTES = 10 * 1024 * 1024
private const val MAX_FILE_SECONDS = 180

/** Encoders fill up the last frame, so a file of three minutes may be a little longer. */
private const val ROUNDING_MILLIS = 100
private const val WAIT_MICROS = 5_000L
private const val STUCK_MILLIS = 5_000L
