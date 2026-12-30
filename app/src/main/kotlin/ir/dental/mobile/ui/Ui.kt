// The screens are functions that say what is to be seen now. They run again after every change; the views that are there already
// are used again, and only what differs is set.
package ir.dental.mobile.ui

import android.content.Context
import android.content.res.ColorStateList
import android.graphics.Paint
import android.graphics.drawable.GradientDrawable
import android.graphics.drawable.RippleDrawable
import android.text.SpannableString
import android.view.Gravity
import android.view.View
import android.view.ViewGroup
import android.view.ViewGroup.LayoutParams.MATCH_PARENT
import android.view.ViewGroup.LayoutParams.WRAP_CONTENT
import android.view.accessibility.AccessibilityNodeInfo
import android.widget.FrameLayout
import android.widget.LinearLayout
import android.widget.ScrollView
import android.widget.TextView

const val FILL = MATCH_PARENT
const val WRAP = WRAP_CONTENT
private const val UNSET = Int.MIN_VALUE

/** The one that the group gives; zero would mean the top. */
private const val UNSET_GRAVITY = -1

/** What the views of these screens carry in their tag. */
class Memory(val kind: Any, val key: Any?) {
    /** What the content was made from; while it is the same, the content stays. */
    var made: Any? = null

    /** What was set last. */
    var look: Look? = null
    var text: Any? = null
    var style: Any? = null
    var tap: (() -> Unit)? = null
    var role: Class<*>? = null
    var isChecked: Boolean? = null

    /** What the screen keeps with this view. */
    var state: Any? = null
    var onGone: (() -> Unit)? = null
}

val View.memory get() = tag as Memory

/** In dp. */
data class Pad(val left: Int, val top: Int, val right: Int, val bottom: Int) {
    constructor(sides: Int, ends: Int = sides) : this(sides, ends, sides, ends)
}

private val noPad = Pad(0)

/** The content of [group]: each call below is one view in it, in their order. */
class Ui(val group: ViewGroup) {
    val context: Context get() = group.context
    private var next = 0
    private var unplaced: View? = null

    /** The view of [kind] and [key] that is there already, or a new one. */
    fun <V : View> view(kind: Any, key: Any? = null, make: (Context) -> V): V {
        settle()
        val view = find(kind, key) ?: make(context).also {
            it.tag = Memory(kind, key)
            group.addView(it, next)
        }
        next++
        unplaced = view
        @Suppress("UNCHECKED_CAST")
        return view as V
    }

    private fun find(kind: Any, key: Any?): View? {
        for (i in next until group.childCount) {
            val view = group.getChildAt(i)
            val memory = view.memory
            if (memory.kind != kind || memory.key != key) continue
            if (i == next) return view
            if (view.hasFocus()) {
                // Taken out, it would lose the keyboard: the others move.
                while (group.getChildAt(next) !== view) {
                    val other = group.getChildAt(next)
                    group.removeViewAt(next)
                    group.addView(other)
                }
            } else {
                group.removeViewAt(i)
                group.addView(view, next)
            }
            return view
        }
        return null
    }

    private fun settle() {
        unplaced?.run { at() }
    }

    /** Takes away what was not said again. */
    fun end() {
        settle()
        while (group.childCount > next) {
            val view = group.getChildAt(next)
            group.removeViewAt(next)
            gone(view)
        }
    }

    /** Where the view is, in dp. Without [width] it fills a column, and is as wide as its content elsewhere. */
    fun <V : View> V.at(
        width: Int = UNSET,
        height: Int = WRAP,
        weight: Float = 0f,
        gravity: Int = UNSET_GRAVITY,
        top: Int = 0,
        bottom: Int = 0,
        sides: Int = 0,
    ): V {
        unplaced = null
        val parent = group
        val isColumn = parent is LinearLayout && parent.orientation == LinearLayout.VERTICAL
        fun size(value: Int) = if (value > 0) dp(value) else value
        val wide = when {
            width != UNSET -> size(width)
            weight > 0 && !isColumn -> 0
            isColumn || parent is ScrollView -> FILL
            else -> WRAP
        }
        val high = size(height)
        val now = layoutParams
        if (now !is ViewGroup.MarginLayoutParams) {
            if (now.width != wide || now.height != high) {
                now.width = wide
                now.height = high
                layoutParams = now
            }
            return this
        }
        val above = dp(top)
        val below = dp(bottom)
        val beside = dp(sides)
        val oldGravity = (now as? LinearLayout.LayoutParams)?.gravity ?: (now as? FrameLayout.LayoutParams)?.gravity
        val oldWeight = (now as? LinearLayout.LayoutParams)?.weight ?: weight
        if (now.width == wide && now.height == high && now.topMargin == above && now.bottomMargin == below &&
            now.leftMargin == beside && now.rightMargin == beside && oldWeight == weight && (oldGravity ?: gravity) == gravity
        ) {
            return this
        }
        now.width = wide
        now.height = high
        now.setMargins(beside, above, beside, below)
        if (now is LinearLayout.LayoutParams) {
            now.weight = weight
            now.gravity = gravity
        } else if (now is FrameLayout.LayoutParams) {
            now.gravity = gravity
        }
        layoutParams = now
        return this
    }

    /** Fills [group] unless it was made from the same [made] already. */
    inline fun <G : ViewGroup> G.fill(made: Any?, content: Ui.() -> Unit): G {
        if (made == null || memory.made != made) {
            memory.made = made
            Ui(this).run {
                content()
                end()
            }
        }
        return this
    }

    fun line(kind: String, key: Any?, isRow: Boolean, gap: Int, pad: Pad, look: Look?, center: Boolean, limit: Int): Line =
        view(kind, key) {
            Line(it).apply {
                orientation = if (isRow) LinearLayout.HORIZONTAL else LinearLayout.VERTICAL
                isBaselineAligned = false
            }
        }.apply {
            setGap(gap)
            padded(pad)
            looks(look)
            val wanted = if (isRow) (if (center) Gravity.CENTER_VERTICAL else Gravity.TOP) or Gravity.START
            else (if (center) Gravity.CENTER else Gravity.TOP) or Gravity.START
            gravity = if (center && !isRow) Gravity.CENTER else wanted
            this.limit = if (limit > 0) dp(limit) else Int.MAX_VALUE
        }

    /** Below each other. [made]: what the content depends on, if the content can stay while that is the same. */
    inline fun column(
        key: Any? = null,
        gap: Int = 0,
        pad: Pad = none,
        look: Look? = null,
        center: Boolean = false,
        limit: Int = 0,
        made: Any? = null,
        content: Ui.() -> Unit,
    ): Line = line("column", key, false, gap, pad, look, center, limit).fill(made, content)

    /** Beside each other. */
    inline fun row(
        key: Any? = null,
        gap: Int = 0,
        pad: Pad = none,
        look: Look? = null,
        center: Boolean = true,
        content: Ui.() -> Unit,
    ): Line = line("row", key, true, gap, pad, look, center, 0).fill(null, content)

    /** On top of each other. */
    inline fun box(key: Any? = null, pad: Pad = none, look: Look? = null, content: Ui.() -> Unit = {}): FrameLayout =
        view("box", key, ::FrameLayout).apply {
            padded(pad)
            looks(look)
        }.fill(null, content)

    /** Beside each other, in as many lines as it takes. */
    inline fun flow(gap: Int, lineGap: Int = gap, content: Ui.() -> Unit): Flow = view("flow", null, ::Flow).apply {
        this.gap = dp(gap)
        this.lineGap = dp(lineGap)
    }.fill(null, content)

    /** One column that scrolls. */
    inline fun scroll(key: Any? = null, gap: Int = 0, pad: Pad = none, center: Boolean = false, content: Ui.() -> Unit): ScrollView =
        view("scroll", key) { ScrollView(it).apply { isFillViewport = true } }.fill(null) {
            column(gap = gap, pad = pad, center = center, content = content)
        }

    /**
     * [size] in sp. [weight]: 400 to 700. [height]: of a line, in text sizes; 0 is the font's own. [lines]: the most it may
     * take. [live]: a screen reader says it when it changes.
     */
    fun text(
        text: CharSequence,
        size: Int = 14,
        weight: Int = 400,
        height: Float = 1.43f,
        color: Int = colors.foreground,
        lines: Int = 0,
        center: Boolean = false,
        struck: Boolean = false,
        live: Boolean = false,
        latin: Boolean = false,
        key: Any? = null,
    ): TextView = view("text", key) {
        TextView(it).apply {
            includeFontPadding = false
            textDirection = View.TEXT_DIRECTION_RTL
        }
    }.apply {
        val style = TextStyle(size, weight, height, lines, center, struck, latin, textDensity)
        if (memory.style != style) {
            memory.style = style
            styled(size, weight, height, latin)
            maxLines = if (lines == 0) Int.MAX_VALUE else lines
            ellipsize = if (lines == 0) null else android.text.TextUtils.TruncateAt.END
            gravity = if (center) Gravity.CENTER else Gravity.START
            paintFlags = if (struck) paintFlags or Paint.STRIKE_THRU_TEXT_FLAG else paintFlags and Paint.STRIKE_THRU_TEXT_FLAG.inv()
            if (latin) textDirection = View.TEXT_DIRECTION_LTR
        }
        if (currentTextColor != color) setTextColor(color)
        if (memory.text != text) {
            memory.text = text
            this.text = text
        }
        isLive(live)
    }

    fun icon(icon: Int, size: Int = 24, color: Int = colors.foreground, key: Any? = null): IconView =
        view("icon", key, ::IconView).apply { show(icon, size, color) }

    /** Turns while something is waited for. */
    fun spinner(color: Int = colors.mutedForeground, size: Int = 16): View =
        view("spinner") { ProgressView(it, isLine = false) }.apply { show(null, color) }.at(size, size)

    /** [value]: 0 to 1; null: not known. */
    fun progress(value: Double?, height: Int = 4): View =
        view("progress") { ProgressView(it, isLine = true) }.apply { show(value?.toFloat(), BRAND_END) }.at(FILL, height)

    fun space(height: Int): View = view("space", null, ::View).at(height, height)

    companion object {
        val none = noPad
    }
}

private data class TextStyle(
    val size: Int,
    val weight: Int,
    val height: Float,
    val lines: Int,
    val center: Boolean,
    val struck: Boolean,
    val latin: Boolean,
    val density: Float,
)

/** For the end of everything below [view] that has one. */
fun gone(view: View) {
    (view.tag as? Memory)?.onGone?.invoke()
    if (view is ViewGroup) for (i in 0 until view.childCount) gone(view.getChildAt(i))
}

/** What a screen keeps for as long as this view is there. */
inline fun <reified T : Any> View.keep(make: () -> T): T =
    memory.state as? T ?: make().also { memory.state = it }

fun TextView.styled(size: Int, weight: Int, height: Float, latin: Boolean) {
    typeface = if (latin) android.graphics.Typeface.create("sans-serif${if (weight > 400) "-medium" else ""}", 0) else Fonts.of(weight)
    setTextSize(android.util.TypedValue.COMPLEX_UNIT_PX, size * textDensity)
    val natural = paint.fontMetrics.run { descent - ascent }
    // Android adds it below each line but the last one: half of it goes above, as the design has it.
    val extra = if (height == 0f) 0f else size * textDensity * height - natural
    setLineSpacing(extra, 1f)
    val half = maxOf(0, (extra / 2).toInt())
    setPadding(paddingLeft, half, paddingRight, half)
}

fun View.padded(pad: Pad) {
    val (left, top, right, bottom) = pad
    if (paddingLeft != dp(left) || paddingTop != dp(top) || paddingRight != dp(right) || paddingBottom != dp(bottom)) {
        setPadding(dp(left), dp(top), dp(right), dp(bottom))
    }
}

fun LinearLayout.setGap(gap: Int) {
    val wanted = dp(gap)
    if ((dividerDrawable?.intrinsicHeight ?: 0) == wanted) return
    showDividers = LinearLayout.SHOW_DIVIDER_MIDDLE
    dividerDrawable = if (wanted == 0) null else GradientDrawable().apply { setSize(wanted, wanted) }
}

fun View.looks(look: Look?) {
    if (memory.look == look) return
    memory.look = look
    val (left, top, right, bottom) = listOf(paddingLeft, paddingTop, paddingRight, paddingBottom)
    background = when {
        look == null -> null
        look.touch == 0 -> Panel(look)
        else -> RippleDrawable(ColorStateList.valueOf(look.touch), Panel(look), Panel(look.copy(fill = -1, border = 0, isBrand = false)))
    }
    setPadding(left, top, right, bottom)
}

fun View.isLive(live: Boolean) {
    val wanted = if (live) View.ACCESSIBILITY_LIVE_REGION_POLITE else View.ACCESSIBILITY_LIVE_REGION_NONE
    if (accessibilityLiveRegion != wanted) accessibilityLiveRegion = wanted
}

/** Tells screen readers what a view is. */
private object Roles : View.AccessibilityDelegate() {
    override fun onInitializeAccessibilityNodeInfo(host: View, info: AccessibilityNodeInfo) {
        super.onInitializeAccessibilityNodeInfo(host, info)
        val memory = host.memory
        memory.role?.let { info.className = it.name }
        memory.isChecked?.let {
            info.isCheckable = true
            @Suppress("DEPRECATION")
            info.isChecked = it
        }
    }
}

/** [action]: null while it cannot be used. */
fun <V : View> V.tap(
    role: Class<*> = android.widget.Button::class.java,
    isChecked: Boolean? = null,
    action: (() -> Unit)?,
): V {
    val memory = memory
    if (memory.role == null) {
        accessibilityDelegate = Roles
        setOnClickListener { memory.tap?.invoke() }
    }
    memory.role = role
    memory.isChecked = isChecked
    memory.tap = action
    if (isEnabled != (action != null)) isEnabled = action != null
    return this
}

/** What a screen reader says of it, and a long touch shows. */
fun <V : View> V.named(label: String): V {
    if (contentDescription != label) {
        contentDescription = label
        tooltipText = label
    }
    return this
}

/** The text that [message] makes with a hostname in it, which stands apart from the text around it: Latin, left to right. */
fun withHost(hostname: String, message: (String) -> String): CharSequence {
    val host = "\u2066$hostname\u2069"
    val text = message(PLACE)
    val at = text.indexOf(PLACE)
    if (at < 0) return text
    return SpannableString(text.replace(PLACE, host)).apply { setSpan(LatinSpan, at, at + host.length, 0) }
}

private const val PLACE = "\uFFFC"

/** Has the screens run again before the next picture is drawn. */
var rebuild: () -> Unit = {}
