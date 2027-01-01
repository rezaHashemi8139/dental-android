// What is seen of a sound: while it is recorded, listened to and sent. With Android's animations switched off, nothing moves in
// between two values.
package ir.dental.mobile.ui

import android.animation.ValueAnimator
import android.content.Context
import android.graphics.Canvas
import android.graphics.LinearGradient
import android.graphics.Paint
import android.graphics.Shader
import android.os.SystemClock
import android.view.View
import ir.dental.mobile.media.SpeechWav
import kotlin.math.exp
import kotlin.math.log10
import kotlin.math.max
import kotlin.math.min
import kotlin.math.pow
import kotlin.math.sqrt

/** How loud [level], 0 to 1 of the microphone's range, is to an ear, 0 to 1: speech is far below the middle of that range. */
fun loudness(level: Double): Float =
    if (level <= 0) 0f else ((20 * log10(level) + QUIET) / (QUIET - LOUD)).toFloat().coerceIn(0f, 1f)

/** Decibels below the microphone's loudest: a silent room, and a voice close by. */
private const val QUIET = 46.0
private const val LOUD = 6.0

/** How loud each of [parts] equal parts of [wav] is, a file of [SpeechWav]: 1 is the loudest, unless all of it is silent. */
fun waveform(wav: ByteArray, parts: Int): FloatArray {
    val samples = (wav.size - SpeechWav.HEADER_BYTES) / SpeechWav.SAMPLE_BYTES
    if (samples <= 0 || parts <= 0) return FloatArray(maxOf(0, parts))
    val power = DoubleArray(parts) { part ->
        val from = (samples.toLong() * part / parts).toInt()
        val to = maxOf(from + 1, (samples.toLong() * (part + 1) / parts).toInt())
        // Some of the samples are enough for a picture.
        val some = from until to step maxOf(1, (to - from) / SAMPLES_SEEN)
        sqrt(some.sumOf { number ->
            val at = SpeechWav.HEADER_BYTES + number * SpeechWav.SAMPLE_BYTES
            val sample = (wav[at].toInt() and 255 or (wav[at + 1].toInt() shl 8)) / 32768.0
            sample * sample
        } / some.count())
    }
    val loudest = maxOf(power.max(), SILENCE)
    return FloatArray(parts) { (power[it] / loudest).pow(0.7).toFloat() }
}

private const val SAMPLES_SEEN = 400

/** The power of a room where nobody speaks. */
private const val SILENCE = 0.01

/** The width of a bar, and the distance from one to the next, in dp. */
private const val BAR = 3f
private const val PITCH = 5f

/** One bar around the middle of [x], a dot when [level] is 0. */
private fun View.bar(canvas: Canvas, x: Float, level: Float, paint: Paint) {
    val thick = dp(BAR)
    val half = max(thick, height * level) / 2
    canvas.drawRoundRect(x - thick / 2, height / 2f - half, x + thick / 2, height / 2f + half, thick / 2, thick / 2, paint)
}

private fun brand(width: Int) = LinearGradient(0f, 0f, width.toFloat(), 0f, BRAND_END, BRAND_START, Shader.TileMode.CLAMP)

/** Follows a value that comes ten times a second, without its steps. */
private class Follower {
    var value = 0f
        private set
    private var last = 0L

    /** [slowness]: the milliseconds in which it makes most of the way. */
    fun follow(target: Float, slowness: Float) {
        val now = SystemClock.uptimeMillis()
        value = if (!ValueAnimator.areAnimatorsEnabled()) target
        else value + (target - value) * (1 - exp(-min(now - last, 100L) / slowness))
        last = now
    }
}

/** The voice as bars. The newest comes in at the left and moves to the right, as Persian is read; before the first are dots. */
class WaveView(context: Context) : View(context) {
    private val paint = Paint(Paint.ANTI_ALIAS_FLAG)
    private val brand = Paint(Paint.ANTI_ALIAS_FLAG)

    /** The last bars, each at its number modulo the size. */
    private val bars = FloatArray(512)
    private var count = 0
    private var last = 0L
    private val shown = Follower()

    fun show(millis: Long, level: Double) {
        if (millis == last) return
        // One that was left out between two pictures gets the height of the next.
        val new = ((millis - last + BAR_MILLIS / 2) / BAR_MILLIS).toInt()
        repeat(if (new in 1..10) new else 1) { bars[count++ % bars.size] = loudness(level) }
        last = millis
        invalidate()
    }

    override fun onSizeChanged(width: Int, height: Int, oldWidth: Int, oldHeight: Int) {
        brand.shader = brand(width)
    }

    override fun onDraw(canvas: Canvas) {
        shown.follow(count.toFloat(), 150f)
        val pitch = dp(PITCH)
        var number = count - 1
        while (true) {
            val age = shown.value - number
            val x = age * pitch - pitch / 2
            if (x > width + pitch) break
            if (age > 0) {
                val isHeard = number >= 0 && number > count - bars.size
                val level = if (isHeard) bars[number % bars.size] * min(1f, age / 2) else 0f
                // The oldest fade away at the right.
                val alpha = ((width - x) / dp(28f)).coerceIn(0f, 1f)
                val used = if (isHeard) brand else paint.also { it.color = colors.mutedForeground }
                used.alpha = (255 * alpha * if (isHeard) 1f else 0.35f).toInt()
                bar(canvas, x, level, used)
            }
            number--
        }
        if (ValueAnimator.areAnimatorsEnabled()) postInvalidateOnAnimation()
    }

    private companion object {
        /** The recorder tells its level this often. */
        const val BAR_MILLIS = 100L
    }
}

/** A whole sound as bars, from right to left. What is over, or arrived, has the full colour. */
class SoundView(context: Context) : View(context) {
    private val brand = Paint(Paint.ANTI_ALIAS_FLAG)
    private var sound: ByteArray? = null
    private var bars = FloatArray(0)
    private var share: Float? = null
    private val passed = Follower()

    /** [share]: how much is over, 0 to 1. Null: all of it has the full colour. At 1 a light runs over it, as somebody works on it. */
    fun show(sound: ByteArray, share: Float?) {
        if (sound !== this.sound) {
            this.sound = sound
            measureBars()
        } else if (share == this.share) return
        this.share = share
        invalidate()
    }

    private fun measureBars() {
        bars = sound?.let { waveform(it, (width / dp(PITCH)).toInt()) } ?: FloatArray(0)
    }

    override fun onSizeChanged(width: Int, height: Int, oldWidth: Int, oldHeight: Int) {
        brand.shader = brand(width)
        measureBars()
    }

    override fun onDraw(canvas: Canvas) {
        val share = share
        val moves = ValueAnimator.areAnimatorsEnabled()
        // A sound that starts is at its start at once.
        passed.follow(share ?: 0f, if (share == null || share < passed.value) 1f else 120f)
        val isWorkedOn = share == 1f && moves && passed.value > 0.99f
        // Comes in at the right and leaves at the left.
        val light = (SystemClock.uptimeMillis() % SWEEP / SWEEP.toFloat() * 1.6f - 0.3f) * bars.size
        for (i in bars.indices) {
            val full = when {
                share == null -> 1f
                isWorkedOn -> exp(-((i - light) / (bars.size * 0.12f)).pow(2))
                else -> (passed.value * bars.size - i).coerceIn(0f, 1f)
            }
            brand.alpha = (255 * (DIM + (1 - DIM) * full)).toInt()
            bar(canvas, width - dp(PITCH) * (i + 0.5f), bars[i], brand)
        }
        if (moves && share != null) postInvalidateOnAnimation()
    }

    private companion object {
        const val SWEEP = 1600L
        const val DIM = 0.3f
    }
}

/** Behind the round button that ends the recording: a halo as large as the voice is loud, and a ring that is full at the limit. */
class HaloView(context: Context) : View(context) {
    private val paint = Paint(Paint.ANTI_ALIAS_FLAG).apply { strokeCap = Paint.Cap.ROUND }
    private var level = 0f
    private var share = 0f
    private val loud = Follower()
    private val passed = Follower()

    /** [share]: how much of the time is over, 0 to 1. */
    fun show(level: Double, share: Float) {
        this.level = loudness(level)
        this.share = share.coerceIn(0f, 1f)
        invalidate()
    }

    override fun onDraw(canvas: Canvas) {
        // It rises with the voice at once and sinks slowly.
        loud.follow(level, if (level > loud.value) 60f else 260f)
        passed.follow(share, 150f)
        val x = width / 2f
        val y = height / 2f
        val line = dp(2.5f)
        val largest = min(x, y)
        val ring = largest - dp(7f)
        paint.style = Paint.Style.FILL
        paint.color = faded(BRAND_START, 0.22f)
        canvas.drawCircle(x, y, ring + (largest - ring) * loud.value, paint)
        paint.style = Paint.Style.STROKE
        paint.strokeWidth = line
        paint.color = faded(BRAND_START, 0.25f)
        canvas.drawCircle(x, y, ring, paint)
        paint.color = BRAND_START
        canvas.drawArc(x - ring, y - ring, x + ring, y + ring, -90f, 360 * passed.value, false, paint)
        if (ValueAnimator.areAnimatorsEnabled()) postInvalidateOnAnimation()
    }
}

/** The red dot of a recording; a ring goes out from it again and again. */
class PulseView(context: Context) : View(context) {
    private val paint = Paint(Paint.ANTI_ALIAS_FLAG)

    override fun onDraw(canvas: Canvas) {
        val x = width / 2f
        val y = height / 2f
        val dot = dp(4f)
        if (ValueAnimator.areAnimatorsEnabled()) {
            val now = SystemClock.uptimeMillis() % PULSE / PULSE.toFloat()
            paint.color = faded(colors.destructive, 0.5f * (1 - now))
            canvas.drawCircle(x, y, dot + (min(x, y) - dot) * now, paint)
            postInvalidateOnAnimation()
        }
        paint.color = colors.destructive
        canvas.drawCircle(x, y, dot, paint)
    }

    private companion object {
        const val PULSE = 1400L
    }
}
