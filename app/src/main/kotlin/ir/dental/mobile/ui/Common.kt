// What several screens show.
package ir.dental.mobile.ui

import android.graphics.Bitmap
import android.graphics.BitmapFactory
import android.view.Gravity
import android.view.View
import android.view.ViewGroup
import android.widget.EditText
import android.widget.ImageView
import android.widget.LinearLayout
import ir.dental.mobile.R
import ir.dental.mobile.async.Draft
import ir.dental.mobile.async.inBackground
import ir.dental.mobile.async.launch
import ir.dental.mobile.format.t
import ir.dental.mobile.media.sampleSize

enum class ButtonLook { FILLED, DANGER, OUTLINED, PLAIN, ROUND, ON_DARK }

/** [action]: null while it cannot be used. [start]: the label stands at the start, over as many lines as it takes. */
fun Ui.button(
    label: String,
    action: (() -> Unit)?,
    look: ButtonLook = ButtonLook.OUTLINED,
    icon: Int = 0,
    iconSize: Int = 18,
    size: Int = 15,
    weight: Int = 500,
    height: Int = TOUCH,
    pad: Pad = if (look == ButtonLook.PLAIN) Pad(12, 6) else if (icon != 0) Pad(24, 6, 16, 6) else Pad(20, 6),
    start: Boolean = false,
    working: Boolean = false,
    key: Any? = null,
): Line {
    val isFilled = look == ButtonLook.FILLED || look == ButtonLook.DANGER
    val color = when {
        isFilled && action != null -> ON_BRAND
        look == ButtonLook.ON_DARK -> if (action != null) DARK_VIEW_TEXT else faded(DARK_VIEW_TEXT, 0.38f)
        action != null -> colors.foreground
        else -> faded(colors.foreground, 0.38f)
    }
    val back = Look(
        fill = when {
            isFilled && action == null -> faded(colors.foreground, 0.12f)
            look == ButtonLook.FILLED -> BRAND_END
            look == ButtonLook.DANGER -> DANGER
            look == ButtonLook.ON_DARK -> 0x40000000
            else -> 0
        },
        radius = if (look == ButtonLook.ROUND) 99f else RADIUS,
        border = when (look) {
            ButtonLook.OUTLINED, ButtonLook.ROUND -> faded(colors.foreground, if (action != null) 0.24f else 0.12f)
            ButtonLook.ON_DARK -> 0x73FFFFFF
            else -> 0
        },
        touch = faded(color, 0.12f),
    )
    return row(key ?: "button", gap = 8, pad = pad, look = back) {
        if (working) spinner(color, 18)
        if (icon != 0 && !working) icon(icon, iconSize, color)
        if (label.isNotEmpty()) {
            text(label, size, weight, height = if (start) 1.6f else 1.45f, color = color, center = !start)
                .at(weight = if (start) 1f else 0f)
        }
    }.apply {
        if (!start) gravity = Gravity.CENTER
        if (minimumHeight != dp(height)) minimumHeight = dp(height)
        tap(action = action)
    }
}

/** An icon to touch. [fill]: of a round button. */
fun Ui.iconButton(
    icon: Int,
    label: String,
    action: (() -> Unit)?,
    size: Int = 24,
    box: Int = TOUCH,
    color: Int = colors.foreground,
    fill: Int = 0,
    border: Int = 0,
    key: Any? = null,
): View {
    val shown = if (action != null) color else faded(if (fill != 0) colors.foreground else color, 0.38f)
    val look = Look(
        fill = if (action != null || fill == 0) fill else faded(colors.foreground, 0.12f),
        radius = 99f,
        border = border,
        touch = faded(color, 0.14f),
    )
    return icon(icon, size, shown, key ?: "button").apply { looks(look) }.named(label).tap(action = action).at(box, box)
}

/** The app's logo: dental-desktop/public/logo.svg rendered unmodified, only scaled (D-014). */
fun Ui.logo() = view("logo") { ImageView(it).apply { setImageResource(R.drawable.logo) } }.at(56, 56)

enum class Tone { WARN, ERROR, INFO }

/** A message outside the conversation: icon and text, never colour alone. */
inline fun Ui.alertBox(tone: Tone, icon: Int, title: CharSequence, lines: List<String> = emptyList(), action: Ui.() -> Unit = {}) {
    val (back, front, edge) = when (tone) {
        Tone.WARN -> Triple(colors.warnBackground, colors.warnForeground, AMBER)
        Tone.ERROR -> Triple(blended(colors.destructive, 0.07f, colors.background), colors.errorForeground, colors.destructive)
        Tone.INFO -> Triple(colors.muted, colors.foreground, colors.mutedForeground)
    }
    val look = Look(back, RADIUS, border = faded(edge, 0.45f), edge = edge)
    row("alert", gap = 10, pad = Pad(14, 12), look = look, center = false) {
        icon(icon, 18, front).at(top = 3)
        column(gap = 4) {
            text(title, 14, 600, 1.7f, front)
            for (line in lines) text(line, 14, height = 1.7f, color = front)
            action()
        }.at(weight = 1f)
    }.isLive(true)
}

/** «دوباره جست‌وجو». */
fun Ui.searchAgain(action: () -> Unit) = button(t("mobile.connect.searchAgain"), action, icon = Icons.REFRESH).at(WRAP)

/** A header with a back button, for the QR screens and the list of conversations. */
inline fun Ui.subHeader(title: String, noinline onBack: () -> Unit, action: Ui.() -> Unit = {}) {
    row("header", gap = 4, pad = Pad(8, 2), look = Look(border = colors.border, side = Gravity.BOTTOM)) {
        iconButton(Icons.BACK, t("mobile.qr.back"), onBack)
        text(title, 15, 600).at(weight = 1f)
        action()
    }.minimumHeight = dp(48)
}

/** One line inside a screen: why something is closed, what went wrong, or what to wait for. [icon] 0: a spinner. */
inline fun Ui.statusLine(text: CharSequence, tone: Tone = Tone.INFO, icon: Int = 0, key: Any? = null, size: Int = 13, action: Ui.() -> Unit = {}) {
    val (back, front) = when (tone) {
        Tone.WARN -> colors.warnBackground to colors.warnForeground
        Tone.ERROR -> 0 to colors.errorForeground
        Tone.INFO -> colors.muted to colors.foreground
    }
    val mark = if (tone == Tone.INFO) colors.mutedForeground else front
    row(key ?: "status", gap = 8, pad = if (back == 0) Pad(4, 0) else Pad(10, 8), look = Look(back, RADIUS), center = false) {
        if (icon == 0) spinner(mark).at(16, 16, top = 3) else icon(icon, 16, mark).at(top = 3)
        text(text, size, height = 1.7f, color = front).at(weight = 1f, gravity = Gravity.CENTER_VERTICAL)
        action()
    }.isLive(true)
}

/** «توقف». */
fun Ui.stopButton(action: (() -> Unit)?) = button(t("assistant.stop"), action, ButtonLook.ROUND, Icons.STOP, key = "stop").at(WRAP)

fun Ui.muted(text: CharSequence, size: Int = 13, height: Float = 1.7f) =
    text(text, size, height = height, color = colors.mutedForeground)

/** A small line with an icon before it. */
fun Ui.note(text: CharSequence, icon: Int = Icons.INFO, iconSize: Int = 13, size: Int = 12, height: Float = 1.6f, gap: Int = 6) {
    row("note", gap = gap, center = false) {
        icon(icon, iconSize, colors.mutedForeground).at(top = 3)
        muted(text, size, height).at(weight = 1f)
    }
}

/** The first letter of a name in a circle. */
fun Ui.avatar(name: String, box: Int, size: Int) = box("avatar", look = Look(BRAND_END, 99f)) {
    val first = if (name.isEmpty()) "" else name.substring(0, name.offsetByCodePoints(0, 1))
    text(first, size, 600, 0f, ON_BRAND, center = true).at(FILL, FILL)
}.apply { importantForAccessibility = View.IMPORTANT_FOR_ACCESSIBILITY_NO_HIDE_DESCENDANTS }.at(box, box, gravity = Gravity.CENTER)

/** An icon in a grey square, over an empty screen. */
fun Ui.bigIcon(icon: Int) = box("big", look = Look(colors.muted, 20f)) {
    icon(icon, 30, colors.mutedForeground).at(gravity = Gravity.CENTER)
}.at(64, 64, gravity = Gravity.CENTER)

const val THUMB = 64

/** A photo as a small square. [number]: which of the message's photos, for screen readers. */
fun Ui.thumb(photo: ByteArray, number: Int): View = view("thumb", photo) { ImageView(it) }.apply {
    if (memory.made == null) {
        memory.made = photo
        scaleType = ImageView.ScaleType.CENTER_CROP
        clipToOutline = true
        looks(Look(colors.muted, 10f))
        launch {
            // A broken one stays a grey square.
            runCatching { inBackground { small(photo, dp(THUMB)) } }.getOrNull()?.let(::setImageBitmap)
        }
    }
}.named(t("mobile.photos.item", "number" to number)).at(THUMB, THUMB)

private fun small(photo: ByteArray, size: Int): Bitmap? {
    val options = BitmapFactory.Options().apply { inJustDecodeBounds = true }
    BitmapFactory.decodeByteArray(photo, 0, photo.size, options)
    options.inJustDecodeBounds = false
    options.inSampleSize = sampleSize(options.outWidth, options.outHeight, size * 2)
    return BitmapFactory.decodeByteArray(photo, 0, photo.size, options)
}

/** A text that is typed into [draft]. The keyboard is asked to learn nothing from it (AC-51). */
inline fun Ui.field(
    draft: Draft,
    key: String,
    enabled: Boolean,
    label: String,
    hint: String = "",
    minLines: Int = 1,
    maxLines: Int = 1,
    look: Look? = fieldLook(),
    pad: Pad = Pad(14, 12),
    latin: Boolean = false,
    crossinline setUp: EditText.() -> Unit,
): EditText = view("field", key) { newField(it, draft).apply(setUp) }.apply {
    val style = listOf(textDensity, colors, inputType)
    if (memory.style != style) {
        memory.style = style
        styled(16, 400, if (latin) 0f else 1.6f, latin)
        setTextColor(colors.foreground)
        setHintTextColor(colors.mutedForeground)
        padded(pad)
    }
    looks(look)
    if (this.hint?.toString().orEmpty() != hint) this.hint = hint
    if (contentDescription != label) contentDescription = label
    if (isEnabled != enabled) isEnabled = enabled
    if (this.minLines != minLines) this.minLines = minLines
    if (this.maxLines != maxLines) this.maxLines = maxLines
    if (text.toString() != draft.text) {
        setText(draft.text)
        setSelection(text.length)
    }
}

fun newField(context: android.content.Context, draft: Draft) = EditText(context).apply {
    includeFontPadding = false
    background = null
    imeOptions = android.view.inputmethod.EditorInfo.IME_FLAG_NO_PERSONALIZED_LEARNING or
        android.view.inputmethod.EditorInfo.IME_FLAG_NO_EXTRACT_UI
    // Nothing of it is kept when Android stops the app.
    isSaveEnabled = false
    addTextChangedListener(object : android.text.TextWatcher {
        override fun beforeTextChanged(text: CharSequence, start: Int, count: Int, after: Int) {}

        override fun onTextChanged(text: CharSequence, start: Int, before: Int, count: Int) {}

        override fun afterTextChanged(text: android.text.Editable) {
            draft.text = text.toString()
        }
    })
}

fun fieldLook(isWrong: Boolean = false, isFocused: Boolean = false) = Look(
    radius = RADIUS,
    border = if (isWrong) colors.destructive else if (isFocused) RING else colors.fieldBorder,
    borderWidth = if (isFocused) 2f else 1f,
)

/** What is behind a question is dark and out of reach. A touch there is [onTouch]. */
private fun Ui.scrim(onTouch: (() -> Unit)?) = view("scrim", null, ::View).apply {
    setBackgroundColor(0x80000000.toInt())
    importantForAccessibility = View.IMPORTANT_FOR_ACCESSIBILITY_NO
    setOnClickListener { onTouch?.invoke() }
}.at(FILL, FILL)

/** Whether a screen reader and the keyboard can reach what is under a question. */
fun ViewGroup.covered(isCovered: Boolean) {
    importantForAccessibility =
        if (isCovered) View.IMPORTANT_FOR_ACCESSIBILITY_NO_HIDE_DESCENDANTS else View.IMPORTANT_FOR_ACCESSIBILITY_AUTO
    val focus = if (isCovered) ViewGroup.FOCUS_BLOCK_DESCENDANTS else ViewGroup.FOCUS_BEFORE_DESCENDANTS
    if (descendantFocusability == focus) return
    descendantFocusability = focus
    if (isCovered && hasFocus()) {
        clearFocus()
        context.getSystemService(android.view.inputmethod.InputMethodManager::class.java).hideSoftInputFromWindow(windowToken, 0)
    }
}

/**
 * A question over the screen that asks it. Not a window of its own, which could outlive the content it names (FR-19, FR-29f). A
 * touch outside, like the back button, is «انصراف».
 *
 * [confirm]: the action of [confirmLabel], null while it cannot be done. [cancelLabel]: in place of «انصراف»; then a touch
 * outside is no answer. [working]: the answer is being carried out.
 */
inline fun Ui.question(
    title: String,
    confirmLabel: String,
    noinline confirm: (() -> Unit)?,
    noinline cancel: () -> Unit,
    insets: Pad,
    cancelLabel: String? = null,
    danger: Boolean = false,
    working: Boolean = false,
    content: Ui.() -> Unit,
) {
    over("question:$title", insets, if (working || cancelLabel != null) null else cancel) {
        column("card", gap = 12, pad = Pad(20), look = Look(colors.card, 18f), limit = 380) {
            text(title, 18, 600, 1.5f)
            // Large text scrolls; the buttons stay in sight.
            scroll(gap = 12) { content() }.at(weight = 1f)
            row(gap = 10) {
                button(
                    if (working) "" else confirmLabel,
                    if (working) null else confirm,
                    if (danger) ButtonLook.DANGER else ButtonLook.FILLED,
                    height = 48,
                    pad = Pad(8, 6),
                    working = working,
                    key = "confirm",
                ).at(weight = 1f, height = FILL)
                button(cancelLabel ?: t("mobile.qr.cancel"), if (working) null else cancel, height = 48, pad = Pad(8, 6), key = "cancel")
                    .at(weight = 1f, height = FILL)
            }
        }.apply { raised(title) }.at(WRAP, WRAP, gravity = Gravity.CENTER)
    }
}

/** A sheet from the bottom of the screen that opened it, like [question]. A touch outside, like the back button, closes it. */
inline fun Ui.bottomPanel(title: String, closeLabel: String, noinline close: () -> Unit, insets: Pad, content: Ui.() -> Unit) {
    over("panel:$title", Pad(insets.left, insets.top, insets.right, 0), close, room = 0) {
        val pad = Pad(12, 14, 12, 8 + insets.bottom)
        column("card", look = Look(colors.card, radii = listOf(22f, 22f, 0f, 0f))) {
            scroll(pad = pad) {
                text(title, 15, 600).at(top = 4, bottom = 4, sides = 8)
                content()
                button(closeLabel, close).at(top = 6)
            }.at(weight = 1f)
        }.apply { raised(title) }.at(FILL, WRAP, gravity = Gravity.BOTTOM)
    }
}

/** Not for use outside of [question] and [bottomPanel]. */
inline fun Ui.over(key: String, insets: Pad, noinline onOutside: (() -> Unit)?, room: Int = 16, content: Ui.() -> Unit) {
    box(key) {
        cover(onOutside)
        box("inside", pad = Pad(insets.left + room, insets.top + room, insets.right + room, insets.bottom + room)) { content() }
            .at(FILL, FILL)
    }.at(FILL, FILL)
}

fun Ui.cover(onOutside: (() -> Unit)?) {
    scrim(onOutside)
}

fun LinearLayout.raised(title: String) {
    elevation = dp(12f)
    // A touch on it is not one outside.
    isClickable = true
    if (android.os.Build.VERSION.SDK_INT >= 28) accessibilityPaneTitle = title
}
