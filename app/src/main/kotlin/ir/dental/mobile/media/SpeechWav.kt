package ir.dental.mobile.media

import java.nio.ShortBuffer
import kotlin.math.PI
import kotlin.math.cos
import kotlin.math.roundToInt
import kotlin.math.sin

/**
 * Sound of any rate and number of channels as the one WAV form the server takes (FR-27): PCM, 16 bits, one channel,
 * 16 kHz, after a plain header of 44 bytes. In memory only; [wipe] when done. No Android in here: its test runs without a phone.
 */
class SpeechWav(maxSeconds: Int) {
    private val wav = ByteArray(HEADER_BYTES + maxSeconds * RATE * SAMPLE_BYTES)
    private var end = HEADER_BYTES
    private var channels = 1
    private var resampler = Resampler(RATE, ::put)

    /** Samples that found no room any more. */
    var dropped = 0
        private set

    val isFull get() = end == wav.size
    val millis get() = (end - HEADER_BYTES) / SAMPLE_BYTES * 1000L / RATE

    /** The form of what [add] gets from now on. */
    fun format(rate: Int, channels: Int) {
        require(rate in 1..MAX_RATE && channels in 1..MAX_CHANNELS)
        resampler.finish()
        this.channels = channels
        resampler = Resampler(rate, ::put)
    }

    /** Takes all whole frames of [samples]. */
    fun add(samples: ShortBuffer) {
        while (samples.remaining() >= channels) {
            var sum = 0
            repeat(channels) { sum += samples.get() }
            resampler.add(sum.toFloat() / channels)
        }
    }

    /** The file; nothing can be added after it. */
    fun finish(): ByteArray {
        resampler.finish()
        val size = end - HEADER_BYTES
        header(size).copyInto(wav)
        return wav.copyOf(end)
    }

    fun wipe() = wav.fill(0)

    private fun put(sample: Float) {
        if (isFull) {
            dropped++
            return
        }
        val value = sample.roundToInt().coerceIn(Short.MIN_VALUE.toInt(), Short.MAX_VALUE.toInt())
        wav[end++] = value.toByte()
        wav[end++] = (value shr 8).toByte()
    }

    companion object {
        const val RATE = 16_000
        const val HEADER_BYTES = 44
        const val SAMPLE_BYTES = 2
        private const val MAX_RATE = 192_000
        private const val MAX_CHANNELS = 32

        private fun header(size: Int): ByteArray {
            fun number(value: Int, bytes: Int) = ByteArray(bytes) { (value shr (8 * it)).toByte() }
            return "RIFF".toByteArray() + number(size + HEADER_BYTES - 8, 4) + "WAVEfmt ".toByteArray() + number(16, 4) +
                number(1, 2) + number(1, 2) + number(RATE, 4) + number(RATE * SAMPLE_BYTES, 4) + number(SAMPLE_BYTES, 2) +
                number(8 * SAMPLE_BYTES, 2) + "data".toByteArray() + number(size, 4)
        }
    }
}

/**
 * One channel from [rate] to [SpeechWav.RATE] with a windowed sinc filter: sounds above 8 kHz are left out instead of coming
 * back as other tones, which would cost the recognition words.
 */
private class Resampler(rate: Int, private val put: (Float) -> Unit) {
    // Output n lies at input n * step / phases.
    private val phases: Int
    private val step: Int
    private val half: Int

    /** One row per phase: the weights of the samples around it. */
    private val weights: Array<FloatArray>

    /** The latest samples, twice, so that any [half] * 2 of them lie in a row. */
    private val latest: FloatArray
    private var at = 0

    /** Samples taken, and those after which the next output is complete. */
    private var taken = 0L
    private var due: Long
    private var phase = 0

    init {
        var divisor = rate
        var rest = SpeechWav.RATE
        while (rest != 0) divisor = rest.also { rest = divisor % rest }
        phases = SpeechWav.RATE / divisor
        step = rate / divisor
        val shrink = maxOf(1.0, rate.toDouble() / SpeechWav.RATE)
        half = (ZERO_CROSSINGS * shrink).toInt() + 1
        weights = Array(phases) { phase ->
            val row = DoubleArray(2 * half) { weight((it - half + 1 - phase.toDouble() / phases) / shrink) }
            val sum = row.sum()
            FloatArray(row.size) { (row[it] / sum).toFloat() }
        }
        latest = FloatArray(4 * half)
        due = half + 1L
    }

    fun add(sample: Float) {
        latest[at] = sample
        latest[at + 2 * half] = sample
        at = (at + 1) % (2 * half)
        taken++
        while (taken == due) {
            val row = weights[phase]
            var sum = 0f
            for (i in row.indices) sum += row[i] * latest[at + i]
            put(sum)
            phase += step
            due += phase / phases
            phase %= phases
        }
    }

    /** What still lies around the last samples. */
    fun finish() {
        val end = taken
        while (end > 0 && due - half <= end) add(0f)
    }

    private fun weight(x: Double): Double {
        if (x <= -ZERO_CROSSINGS || x >= ZERO_CROSSINGS) return 0.0
        val sinc = if (x == 0.0) 1.0 else sin(PI * x) / (PI * x)
        return sinc * (1 + cos(PI * x / ZERO_CROSSINGS)) / 2
    }

    private companion object {
        const val ZERO_CROSSINGS = 8
    }
}
