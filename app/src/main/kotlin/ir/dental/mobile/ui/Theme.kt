package ir.dental.mobile.ui

import android.content.res.AssetManager
import android.content.res.Configuration
import android.graphics.Typeface

/**
 * The desktop's tokens (dental-desktop/src/index.css, as drawn in the approved phone mockup), converted from oklch to sRGB.
 */
class Colors(
    val background: Int,
    val foreground: Int,
    val card: Int,
    val primary: Int,
    val muted: Int,
    val mutedForeground: Int,
    val destructive: Int,
    val border: Int,
    val paid: Int,
    val warnForeground: Int,
    val warnBackground: Int,
    val errorForeground: Int,
    val fieldBorder: Int,
    val userBubble: Int,
)

private fun rgb(color: Long) = color.toInt()

val lightColors = Colors(
    background = rgb(0xFFFFFFFF),
    foreground = rgb(0xFF0A0A0A),
    card = rgb(0xFFFFFFFF),
    primary = rgb(0xFF00829D),
    muted = rgb(0xFFF5F5F5),
    mutedForeground = rgb(0xFF737373),
    destructive = rgb(0xFFE7000B),
    border = rgb(0xFFE5E5E5),
    paid = rgb(0xFF007A55),
    warnForeground = rgb(0xFF973C00),
    warnBackground = rgb(0xFFFFFBEB),
    errorForeground = rgb(0xFFC10007),
    fieldBorder = rgb(0xFF7A7A7A),
    userBubble = rgb(0xFFF5F5F5),
)

val darkColors = Colors(
    background = rgb(0xFF0A0A0A),
    foreground = rgb(0xFFFAFAFA),
    card = rgb(0xFF171717),
    primary = rgb(0xFF0092A8),
    muted = rgb(0xFF262626),
    mutedForeground = rgb(0xFFA1A1A1),
    destructive = rgb(0xFFFF6467),
    border = rgb(0x1AFFFFFF),
    paid = rgb(0xFF00D492),
    warnForeground = rgb(0xFFFFD230),
    warnBackground = rgb(0x59461901),
    errorForeground = rgb(0xFFFFA2A2),
    fieldBorder = rgb(0xFF747474),
    userBubble = rgb(0xFF2E2E2E),
)

/** Of the phone's theme now. */
var colors = lightColors

const val BRAND_START = 0xFF009689.toInt()
const val BRAND_END = 0xFF0069A8.toInt()
const val ON_BRAND = 0xFFFAFAFA.toInt()

/** The button that cancels an appointment, under [ON_BRAND] text in both themes. */
const val DANGER = 0xFFC10007.toInt()
const val RING = 0xFF08A2AF.toInt()
const val AMBER = 0xFFFE9A00.toInt()
const val EMERALD = 0xFF00BC7D.toInt()

/** The scanner and the camera are dark in both themes, with a fixed light warning pair (F-1). */
const val DARK_VIEW = 0xFF0D0D0D.toInt()
const val DARK_VIEW_TEXT = 0xFFFAFAFA.toInt()
const val DARK_VIEW_SOFT = 0xFFE5E5E5.toInt()
const val SCAN_OK = 0xFF00885E.toInt()
const val SCAN_WARN_BACKGROUND = 0xFFFFFBEB.toInt()
const val SCAN_WARN_FOREGROUND = 0xFF973C00.toInt()

/** [color] with [alpha], 0 to 1, in place of its own. */
fun faded(color: Int, alpha: Float) = color and 0xFFFFFF or ((alpha * 255 + 0.5f).toInt() shl 24)

/** [color] with [alpha] over the opaque [below]. */
fun blended(color: Int, alpha: Float, below: Int): Int {
    fun part(shift: Int) =
        ((color shr shift and 255) * alpha + (below shr shift and 255) * (1 - alpha) + 0.5f).toInt() shl shift
    return 255 shl 24 or part(16) or part(8) or part(0)
}

const val RADIUS = 12f
const val TOUCH = 44

/** Pixels of a dp and of an sp now. */
var density = 1f
    private set
var textDensity = 1f
    private set

fun dp(value: Int) = Math.round(value * density)

fun dp(value: Float) = value * density

/** Vazirmatn draws the digits 0-9 as Persian ones. Hostnames and usernames are Latin, with Latin digits: the phone's own font. */
object Fonts {
    private lateinit var weights: List<Typeface>
    lateinit var icons: Typeface
        private set

    fun load(assets: AssetManager) {
        weights = listOf(400, 500, 600, 700).map { Typeface.createFromAsset(assets, "fonts/$it.ttf") }
        icons = Typeface.createFromAsset(assets, "fonts/icons.otf")
    }

    fun of(weight: Int): Typeface = weights[weight / 100 - 4]
}

fun useConfiguration(now: Configuration) {
    val isDark = now.uiMode and Configuration.UI_MODE_NIGHT_MASK == Configuration.UI_MODE_NIGHT_YES
    colors = if (isDark) darkColors else lightColors
    density = now.densityDpi / 160f
    textDensity = density * now.fontScale
}
