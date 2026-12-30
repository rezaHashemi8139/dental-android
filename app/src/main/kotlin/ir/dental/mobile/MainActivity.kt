package ir.dental.mobile

import android.app.Activity
import android.content.Intent
import android.content.res.Configuration
import android.os.Build
import android.os.Bundle
import android.os.Handler
import android.os.Looper
import android.os.SystemClock
import android.view.WindowManager
import android.window.OnBackInvokedCallback
import android.window.OnBackInvokedDispatcher
import ir.dental.mobile.async.Loop
import ir.dental.mobile.async.loop
import ir.dental.mobile.bridge.ComputerFinder
import ir.dental.mobile.bridge.LanBridge
import ir.dental.mobile.format.Texts
import ir.dental.mobile.link.Computers
import ir.dental.mobile.link.KnownComputers
import ir.dental.mobile.media.PhoneMedia
import ir.dental.mobile.media.empty
import ir.dental.mobile.platform.AppInstaller
import ir.dental.mobile.platform.PhoneFiles
import ir.dental.mobile.platform.PresenceFinder
import ir.dental.mobile.platform.Screens
import ir.dental.mobile.platform.SealedKeys
import ir.dental.mobile.ui.Fonts
import ir.dental.mobile.ui.Root
import ir.dental.mobile.ui.useConfiguration
import ir.dental.mobile.update.UpdateServer
import ir.dental.mobile.update.Updates

private object MainLoop : Loop {
    private val handler = Handler(Looper.getMainLooper())

    override fun post(work: () -> Unit) {
        handler.post(work)
    }

    override fun later(millis: Long, work: () -> Unit): () -> Unit {
        val job = Runnable(work)
        handler.postDelayed(job, millis)
        return { handler.removeCallbacks(job) }
    }

    /** Its text could hold content, so it is not logged. */
    override fun failed(error: Throwable) {
        if (BuildConfig.DEBUG) throw error
    }
}

/** Only a debug build has it, for an emulator, which gets no presence records (SEC-022, E-1). */
private class TypedAddress(address: String) : ComputerFinder {
    override val addresses = listOf(address)

    override fun start(changed: () -> Unit) = changed()

    override fun stop() {}
}

class MainActivity : Activity() {
    private lateinit var screens: Screens
    private lateinit var media: PhoneMedia
    private lateinit var app: AppController
    private var installer: AppInstaller? = null
    private lateinit var root: Root
    private var backCallback: OnBackInvokedCallback? = null

    override fun onCreate(saved: Bundle?) {
        // Nothing comes back from before: the session was in memory only (FR-29f).
        super.onCreate(null)
        loop = MainLoop
        val typed = if (BuildConfig.DEBUG) BuildConfig.TYPED_ADDRESS else ""
        // No screenshots, no recording and no preview among the recent apps. An emulator holds invented patients only.
        if (typed.isEmpty()) window.addFlags(WindowManager.LayoutParams.FLAG_SECURE)
        if (Build.VERSION.SDK_INT >= 30) window.setDecorFitsSystemWindows(false)
        val cache = cacheDir
        Thread { empty(cache) }.start()

        assets.open("texts").bufferedReader().useLines(Texts::load)
        Fonts.load(assets)
        useConfiguration(resources.configuration)
        screens = Screens(this)
        media = PhoneMedia(this, screens)
        val finder = if (typed.isEmpty()) PresenceFinder(applicationContext) else TypedAddress(typed)
        val clock = SystemClock::elapsedRealtime
        val bridge = LanBridge(finder, Computers(KnownComputers(SealedKeys(applicationContext))), clock)
        if (BuildConfig.UPDATE_ADDRESS.isNotEmpty()) installer = AppInstaller(this, UpdateServer(BuildConfig.UPDATE_ADDRESS))
        app = AppController(bridge, screens, PhoneFiles(this, screens), media, Updates(installer, clock), clock)
        root = Root(this, app)
        root.onShown = ::watchBack
        setContentView(root)
        root.show()
    }

    /** Android leaves the app by itself, with its own animation, unless the app says that the button is for it. */
    private fun watchBack() {
        if (Build.VERSION.SDK_INT < 33) return
        val old = backCallback
        if (root.back == null) {
            if (old != null) onBackInvokedDispatcher.unregisterOnBackInvokedCallback(old)
            backCallback = null
        } else if (old == null) {
            val callback = OnBackInvokedCallback { root.back?.invoke() }
            onBackInvokedDispatcher.registerOnBackInvokedCallback(OnBackInvokedDispatcher.PRIORITY_DEFAULT, callback)
            backCallback = callback
        }
    }

    @Deprecated("Android calls it before version 13")
    override fun onBackPressed() {
        @Suppress("DEPRECATION")
        root.back?.invoke() ?: super.onBackPressed()
    }

    override fun onStart() {
        super.onStart()
        installer?.onVisible()
        app.onVisible()
        // A conversation that had to go is not in the first picture (AC-45).
        root.show()
    }

    override fun onStop() {
        super.onStop()
        installer?.onHidden()
        app.onHidden()
        media.onStop()
    }

    override fun onDestroy() {
        installer?.onClosed()
        app.onClosed()
        app.phoneFiles.reset()
        super.onDestroy()
    }

    override fun onConfigurationChanged(now: Configuration) {
        super.onConfigurationChanged(now)
        useConfiguration(now)
        root.requestApplyInsets()
        root.show()
    }

    @Deprecated("The new way needs a library")
    override fun onActivityResult(kind: Int, code: Int, data: Intent?) = screens.onActivityResult(kind, code, data)

    override fun onRequestPermissionsResult(kind: Int, permissions: Array<out String>, given: IntArray) =
        screens.onPermissionResult(kind, permissions, given)
}
