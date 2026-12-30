// The few views and drawings that Android does not have.
package ir.dental.mobile.ui

import android.animation.ValueAnimator
import android.content.Context
import android.graphics.Canvas
import android.graphics.ColorFilter
import android.graphics.LinearGradient
import android.graphics.Outline
import android.graphics.Paint
import android.graphics.Path
import android.graphics.PixelFormat
import android.graphics.RectF
import android.graphics.Shader
import android.graphics.Typeface
import android.graphics.drawable.Drawable
import android.os.SystemClock
import android.text.TextPaint
import android.text.style.MetricAffectingSpan
import android.view.View
import android.view.ViewGroup
import android.widget.LinearLayout
import android.widget.ScrollView
import kotlin.math.max
import kotlin.math.min

/**
 * What is behind a view. Sizes in dp. [radius]: of every corner, or with [radii] of the top left, top right, bottom right and
 * bottom left one. [edge]: the thicker line at the start. [isBrand]: the logo's colours in place of [fill].
 */
data class Look(
    val fill: Int = 0,
    val radius: Float = 0f,
    val border: Int = 0,
    val borderWidth: Float = 1f,
    val edge: Int = 0,
    val radii: List<Float>? = null,
    /** Where the border is: all round, or only this side of [android.view.Gravity]. */
    val side: Int = 0,
    val isBrand: Boolean = false,
    /** Shows a touch. */
    val touch: Int = 0,
)

class Panel(private val look: Look) : Drawable() {
    private val paint = Paint(Paint.ANTI_ALIAS_FLAG)
    private val shape = Path()
    private val box = RectF()

    override fun onBoundsChange(bounds: android.graphics.Rect) {
        box.set(bounds)
        shape.reset()
        val radii = look.radii ?: List(4) { look.radius }
        val largest = min(box.width(), box.height()) / 2
        shape.addRoundRect(box, FloatArray(8) { min(dp(radii[it / 2]), largest) }, Path.Direction.CW)
    }

    override fun draw(canvas: Canvas) {
        if (look.fill != 0 || look.isBrand) {
            paint.style = Paint.Style.FILL
            paint.color = if (look.isBrand) BRAND_END else look.fill
            if (look.isBrand) {
                paint.shader = LinearGradient(box.left, box.top, box.right, box.bottom, BRAND_START, BRAND_END, Shader.TileMode.CLAMP)
            }
            canvas.drawPath(shape, paint)
            paint.shader = null
        }
        if (look.border != 0) {
            paint.color = look.border
            // Half of the line falls outside of the shape, which is cut off.
            paint.strokeWidth = dp(look.borderWidth) * 2
            paint.style = Paint.Style.STROKE
            cut(canvas) {
                when (look.side) {
                    0 -> canvas.drawPath(shape, paint)
                    android.view.Gravity.TOP -> canvas.drawLine(box.left, box.top, box.right, box.top, paint)
                    else -> canvas.drawLine(box.left, box.bottom, box.right, box.bottom, paint)
                }
            }
        }
        if (look.edge != 0) {
            paint.color = look.edge
            paint.style = Paint.Style.FILL
            cut(canvas) { canvas.drawRect(box.right - dp(4f), box.top, box.right, box.bottom, paint) }
        }
    }

    private inline fun cut(canvas: Canvas, draw: () -> Unit) {
        val saved = canvas.save()
        canvas.clipPath(shape)
        draw()
        canvas.restoreToCount(saved)
    }

    override fun getOutline(outline: Outline) {
        outline.setRoundRect(bounds, min(dp(look.radii?.max() ?: look.radius), min(box.width(), box.height()) / 2))
    }

    override fun setAlpha(alpha: Int) {}

    override fun setColorFilter(filter: ColorFilter?) {}

    @Deprecated("Android asks for it before version 10")
    override fun getOpacity() = PixelFormat.TRANSLUCENT
}

/** One icon, in the middle of the view. */
class IconView(context: Context) : View(context) {
    private val paint = Paint(Paint.ANTI_ALIAS_FLAG).apply {
        typeface = Fonts.icons
        textAlign = Paint.Align.CENTER
    }
    private var icon = 0
    private var text = ""
    private var size = 0

    /** [size] in dp. */
    fun show(icon: Int, size: Int, color: Int) {
        if (icon != this.icon) text = String(Character.toChars(icon))
        if (icon == this.icon && size == this.size && color == paint.color && paint.textSize == dp(size.toFloat())) return
        this.icon = icon
        this.size = size
        paint.color = color
        paint.textSize = dp(size.toFloat())
        requestLayout()
        invalidate()
    }

    override fun onMeasure(width: Int, height: Int) =
        setMeasuredDimension(resolveSize(dp(size), width), resolveSize(dp(size), height))

    override fun onDraw(canvas: Canvas) {
        if (Icons.isMirrored(icon)) canvas.scale(-1f, 1f, width / 2f, 0f)
        canvas.drawText(text, width / 2f, height / 2f - (paint.ascent() + paint.descent()) / 2, paint)
    }
}

/** How far something is: a circle that turns, or a line. [value]: 0 to 1; null: not known. */
class ProgressView(context: Context, private val isLine: Boolean) : View(context) {
    private val paint = Paint(Paint.ANTI_ALIAS_FLAG).apply { strokeCap = Paint.Cap.ROUND }
    private var color = 0
    private var value: Float? = null

    fun show(value: Float?, color: Int) {
        if (value == this.value && color == this.color) return
        this.value = value
        this.color = color
        invalidate()
    }

    override fun onDraw(canvas: Canvas) {
        // The time also turns it when the colleague switched animations off, but then it stands still.
        val moves = value == null && ValueAnimator.areAnimatorsEnabled()
        val now = if (moves) SystemClock.uptimeMillis() % TURN / TURN.toFloat() else 0.1f
        paint.color = color
        if (isLine) {
            val radius = height / 2f
            paint.style = Paint.Style.FILL
            paint.color = colors.muted
            canvas.drawRoundRect(0f, 0f, width.toFloat(), height.toFloat(), radius, radius, paint)
            paint.color = color
            // From the right, as everything here.
            val known = value
            val from = if (known == null) width * (1.4f * now - 0.4f) else 0f
            val to = if (known == null) from + width * 0.4f else width * known.coerceIn(0f, 1f)
            val left = width - min(width.toFloat(), to)
            val right = width - max(0f, from)
            if (right > left) canvas.drawRoundRect(left, 0f, right, height.toFloat(), radius, radius, paint)
        } else {
            val line = dp(2f)
            paint.style = Paint.Style.STROKE
            paint.strokeWidth = line
            canvas.drawArc(line / 2, line / 2, width - line / 2, height - line / 2, now * 360 - 90, 260f, false, paint)
        }
        if (moves) postInvalidateOnAnimation()
    }

    private companion object {
        const val TURN = 1100L
    }
}

/** A row or a column whose width may have a limit. */
class Line(context: Context) : LinearLayout(context) {
    /** In pixels. */
    var limit = Int.MAX_VALUE
        set(value) {
            if (field == value) return
            field = value
            requestLayout()
        }

    override fun onMeasure(width: Int, height: Int) {
        val size = MeasureSpec.getSize(width)
        val mode = MeasureSpec.getMode(width)
        val limited = mode != MeasureSpec.UNSPECIFIED && size > limit
        super.onMeasure(if (limited) MeasureSpec.makeMeasureSpec(limit, mode) else width, height)
    }
}

/** As many beside each other as fit, from right to left, each line as high as its highest one. */
class Flow(context: Context) : ViewGroup(context) {
    /** In pixels. */
    var gap = 0
    var lineGap = 0

    private fun place(width: Int, put: ((View, x: Int, y: Int, lineHeight: Int) -> Unit)?): Int {
        var y = 0
        var first = 0
        while (first < childCount) {
            var used = 0
            var high = 0
            var next = first
            while (next < childCount) {
                val child = getChildAt(next)
                val wanted = (if (next > first) gap else 0) + child.measuredWidth
                if (next > first && used + wanted > width) break
                used += wanted
                high = max(high, child.measuredHeight)
                next++
            }
            if (put != null) {
                var x = width
                for (i in first until next) {
                    val child = getChildAt(i)
                    x -= child.measuredWidth
                    put(child, x, y, high)
                    x -= gap
                }
            }
            y += high + if (next < childCount) lineGap else 0
            first = next
        }
        return y
    }

    override fun onMeasure(width: Int, height: Int) {
        val room = MeasureSpec.getSize(width)
        val any = MeasureSpec.makeMeasureSpec(0, MeasureSpec.UNSPECIFIED)
        val atMost = MeasureSpec.makeMeasureSpec(room, MeasureSpec.AT_MOST)
        var widest = 0
        for (i in 0 until childCount) {
            val child = getChildAt(i)
            child.measure(atMost, any)
            widest += child.measuredWidth + if (i > 0) gap else 0
        }
        val used = if (MeasureSpec.getMode(width) == MeasureSpec.EXACTLY) room else min(room, widest)
        setMeasuredDimension(used, place(used, null))
    }

    override fun onLayout(changed: Boolean, left: Int, top: Int, right: Int, bottom: Int) {
        place(right - left) { child, x, y, high ->
            val above = y + (high - child.measuredHeight) / 2
            child.layout(x, above, x + child.measuredWidth, above + child.measuredHeight)
        }
    }
}

/** Keeps its distance to the end: it opens there, and what comes before does not move what is read (FR-33). */
class EndScroll(context: Context) : ScrollView(context) {
    private var fromEnd = 0

    /** Called when it scrolled or its content changed. */
    var onMoved: () -> Unit = {}

    /** How much is above what shows, in heights of this view. */
    val above get() = if (height == 0) Float.MAX_VALUE else scrollY / height.toFloat()

    private val inner get() = getChildAt(0)?.height ?: 0

    fun toEnd() {
        fromEnd = 0
        requestLayout()
    }

    override fun onLayout(changed: Boolean, left: Int, top: Int, right: Int, bottom: Int) {
        val kept = fromEnd
        super.onLayout(changed, left, top, right, bottom)
        fromEnd = kept
        scrollTo(0, inner - height - kept)
        post { onMoved() }
    }

    override fun onScrollChanged(x: Int, y: Int, oldX: Int, oldY: Int) {
        super.onScrollChanged(x, y, oldX, oldY)
        if (!isLayoutRequested) fromEnd = max(0, inner - height - y)
        onMoved()
    }
}

/** Part of a text in the phone's own font, for Latin digits. */
object LatinSpan : MetricAffectingSpan() {
    override fun updateMeasureState(paint: TextPaint) = updateDrawState(paint)

    override fun updateDrawState(paint: TextPaint) {
        paint.typeface = Typeface.DEFAULT
    }
}

/** The four corners of the scanner's frame. */
class FinderView(context: Context) : View(context) {
    private val paint = Paint(Paint.ANTI_ALIAS_FLAG).apply {
        style = Paint.Style.STROKE
        strokeCap = Paint.Cap.ROUND
    }
    var isOk = false
        set(value) {
            field = value
            invalidate()
        }

    override fun onDraw(canvas: Canvas) {
        paint.color = if (isOk) 0xFF34D399.toInt() else DARK_VIEW_TEXT
        paint.strokeWidth = dp(4f)
        val inset = dp(2f)
        val corner = dp(44f)
        val round = dp(20f)
        val path = Path().apply {
            moveTo(inset, corner)
            lineTo(inset, round)
            quadTo(inset, inset, round, inset)
            lineTo(corner, inset)
        }
        for (i in 0..3) {
            val saved = canvas.save()
            canvas.rotate(90f * i, width / 2f, height / 2f)
            canvas.drawPath(path, paint)
            canvas.restoreToCount(saved)
        }
    }
}
