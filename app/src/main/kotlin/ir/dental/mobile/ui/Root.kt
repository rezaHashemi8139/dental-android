package ir.dental.mobile.ui

import android.annotation.SuppressLint
import android.app.Activity
import android.os.Build
import android.view.View
import android.view.WindowInsets
import android.view.WindowInsetsController
import android.widget.FrameLayout
import ir.dental.mobile.AppController
import ir.dental.mobile.AppScreen

/**
 * Persian only, right to left. One screen at a time, chosen by the controller: no page stack, so nothing of an ended session is
 * left under another page.
 */
@SuppressLint("ViewConstructor")
class Root(private val activity: Activity, private val app: AppController) : FrameLayout(activity) {
    private var insets = Pad(0)
    private var isWaiting = false
    private var connect: ConnectState? = null

    /** Called after each drawing: whether the back button is for the app now changes with it. */
    var onShown: () -> Unit = {}

    init {
        layoutDirection = LAYOUT_DIRECTION_RTL
        rebuild = ::later
        app.listen(::later)
        app.files.listen(::later)
        app.attachments.listen(::later)
        app.draft.listen(::later)
        app.attachments.transcript.listen(::later)
    }

    private fun later() {
        if (isWaiting) return
        isWaiting = true
        postOnAnimation(::show)
    }

    @Suppress("DEPRECATION") // The new ones are of Android 11.
    override fun onApplyWindowInsets(now: WindowInsets): WindowInsets {
        fun part(pixels: Int) = Math.ceil(pixels / density.toDouble()).toInt()
        insets = if (Build.VERSION.SDK_INT >= 30) {
            val all = now.getInsets(WindowInsets.Type.systemBars() or WindowInsets.Type.displayCutout() or WindowInsets.Type.ime())
            Pad(part(all.left), part(all.top), part(all.right), part(all.bottom))
        } else {
            now.run { Pad(part(systemWindowInsetLeft), part(systemWindowInsetTop), part(systemWindowInsetRight), part(systemWindowInsetBottom)) }
        }
        later()
        return now
    }

    /** A new version may have waited for somebody to see the question. */
    override fun onWindowVisibilityChanged(visibility: Int) {
        super.onWindowVisibilityChanged(visibility)
        if (visibility == VISIBLE) later()
    }

    fun show() {
        isWaiting = false
        setBackgroundColor(colors.background)
        val session = app.session
        if (app.screen != AppScreen.CONNECT) connect = null
        val isDark = app.screen == AppScreen.SCANNER || app.screen == AppScreen.CAMERA
        val isDemo = session?.isDemo == true
        val updates = app.updates
        if (updates.waitsToAsk && windowVisibility == VISIBLE && app.isQuiet && connect?.isEmpty != false) updates.ask()
        val hasTransfers = app.files.outgoing != null || app.files.incoming != null
        Ui(this).run {
            box("app") {
                column("all") {
                    if (isDemo) demoBar(insets)
                    val under = if (isDemo) insets.copy(top = 0) else insets
                    transferBars(app.files, under)
                    // The screen starts under whatever is over it.
                    box("screen") {
                        if (updates.required) updateRequiredScreen(updates, insets)
                        else screen(if (hasTransfers) under.copy(top = 0) else under)
                    }.at(height = 0, weight = 1f)
                }.at(FILL, FILL).covered(updates.asking || app.files.offer != null)
                if (updates.asking) updateQuestion(updates, insets)
                offerQuestion(app, insets)
            }.at(FILL, FILL)
            end()
        }
        darkIcons(isDemo || colors === lightColors && !isDark)
        onShown()
    }

    private fun Ui.screen(insets: Pad) = when (app.screen) {
        AppScreen.CONNECT -> connectScreen(app, connect ?: ConnectState(app).also { connect = it }, insets)
        AppScreen.QR_LIST -> qrListScreen(app, insets)
        AppScreen.CAMERA_DENIED -> cameraDeniedScreen(app, insets)
        AppScreen.SCANNER -> scannerScreen(app, insets)
        AppScreen.CONNECTING -> connectingScreen(app, insets)
        AppScreen.ASSISTANT -> assistantScreen(app, insets)
        AppScreen.CHATS -> chatsScreen(app, insets)
        AppScreen.CAMERA -> cameraScreen(app, insets)
    }

    /** Android's own icons at the top and the bottom. */
    @Suppress("DEPRECATION")
    private fun darkIcons(isDark: Boolean) {
        if (Build.VERSION.SDK_INT >= 30) {
            val both = WindowInsetsController.APPEARANCE_LIGHT_STATUS_BARS or WindowInsetsController.APPEARANCE_LIGHT_NAVIGATION_BARS
            activity.window.insetsController?.setSystemBarsAppearance(if (isDark) both else 0, both)
        } else {
            val both = View.SYSTEM_UI_FLAG_LIGHT_STATUS_BAR or View.SYSTEM_UI_FLAG_LIGHT_NAVIGATION_BAR
            systemUiVisibility = View.SYSTEM_UI_FLAG_LAYOUT_STABLE or View.SYSTEM_UI_FLAG_LAYOUT_FULLSCREEN or
                View.SYSTEM_UI_FLAG_LAYOUT_HIDE_NAVIGATION or if (isDark) both else 0
        }
    }

    /** What the back button does; null: Android leaves the app. */
    val back: (() -> Unit)?
        get() = when {
            app.updates.required -> null
            // The question needs an answer of its own: a file is not refused by accident.
            app.files.offer != null -> ({})
            app.updates.asking -> app.updates::later
            app.screen == AppScreen.QR_LIST -> app::backToConnect
            app.screen == AppScreen.CAMERA_DENIED -> app::openQrList
            app.screen == AppScreen.SCANNER -> app::cancelScan
            app.screen == AppScreen.CAMERA -> ({ app.closeCamera() })
            app.leaving != null -> app::stay
            app.picking -> app::closePicker
            app.settingsOpen -> app::closeSettings
            app.offeringSpeech -> app::closeSpeechOffer
            app.deleting != null -> app::keepChat
            app.screen == AppScreen.CHATS -> app::closeChats
            else -> null
        }
}
