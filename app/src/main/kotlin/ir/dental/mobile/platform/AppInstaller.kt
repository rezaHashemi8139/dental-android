package ir.dental.mobile.platform

import android.app.Activity
import android.app.PendingIntent
import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import android.content.pm.PackageInstaller
import android.os.Build
import ir.dental.mobile.async.Promise
import ir.dental.mobile.async.inBackground
import ir.dental.mobile.async.loop
import ir.dental.mobile.update.NewVersion
import ir.dental.mobile.update.NotInstalled
import ir.dental.mobile.update.UpdateServer
import ir.dental.mobile.update.Updater
import java.io.IOException

/** Android's answers to an installation. Not exported: only Android can send one, through the app's own [PendingIntent]. */
class InstallReceiver : BroadcastReceiver() {
    override fun onReceive(context: Context, intent: Intent) {
        listener?.invoke(intent)
    }

    companion object {
        var listener: ((Intent) -> Unit)? = null
    }
}

/**
 * Installs a new version of this app with Android's own installer. The file goes straight into it, never into the app's folders,
 * and Android refuses one that another key signed.
 */
class AppInstaller(private val activity: Activity, private val server: UpdateServer) : Updater {
    private val installer = activity.packageManager.packageInstaller
    private var isVisible = false
    private var isClosed = false

    /** Android's question, which can only be opened while the app is on screen. */
    private var question: Intent? = null
    private var answer: Promise<Int>? = null

    override suspend fun newest() = inBackground(server::newest)

    override suspend fun install(version: NewVersion, onProgress: (Double) -> Unit) {
        val wasAllowed = isAllowed
        var end = tryInstall(version, onProgress)
        // The colleague gave Android's permission just now, which ends the installation that asked for it.
        if (end == PackageInstaller.STATUS_FAILURE_ABORTED && !wasAllowed && isAllowed) end = tryInstall(version, onProgress)
        if (end != PackageInstaller.STATUS_SUCCESS && end != PackageInstaller.STATUS_FAILURE_ABORTED) throw NotInstalled()
    }

    private val isAllowed get() = activity.packageManager.canRequestPackageInstalls()

    private suspend fun tryInstall(version: NewVersion, onProgress: (Double) -> Unit): Int {
        val home = loop
        val id = inBackground {
            // What an earlier try left, when the app was closed meanwhile.
            abandonAll()
            val params = PackageInstaller.SessionParams(PackageInstaller.SessionParams.MODE_FULL_INSTALL)
            params.setAppPackageName(activity.packageName)
            // The colleague has already agreed in the app. Android still asks when it wants to.
            if (Build.VERSION.SDK_INT >= 31) params.setRequireUserAction(PackageInstaller.SessionParams.USER_ACTION_NOT_REQUIRED)
            installer.createSession(params)
        }
        try {
            inBackground {
                installer.openSession(id).use { session ->
                    server.download(version, { session.openWrite("app", 0, it) }) { home.post { onProgress(it) } }
                }
            }
            if (isClosed) throw IOException("closed")
            return commit(id)
        } finally {
            // Without effect on one that Android took.
            runCatching { installer.abandonSession(id) }
        }
    }

    private suspend fun commit(id: Int): Int {
        val waiting = Promise<Int>()
        answer = waiting
        InstallReceiver.listener = ::onAnswer
        // Android fills in its answer, so it must be mutable.
        val flags = PendingIntent.FLAG_UPDATE_CURRENT or if (Build.VERSION.SDK_INT >= 31) PendingIntent.FLAG_MUTABLE else 0
        val receiver = PendingIntent.getBroadcast(activity, id, Intent(activity, InstallReceiver::class.java), flags)
        try {
            inBackground { installer.openSession(id).use { it.commit(receiver.intentSender) } }
            return waiting.await()
        } finally {
            InstallReceiver.listener = null
            question = null
        }
    }

    private fun onAnswer(intent: Intent) {
        val status = intent.getIntExtra(PackageInstaller.EXTRA_STATUS, PackageInstaller.STATUS_FAILURE)
        if (status != PackageInstaller.STATUS_PENDING_USER_ACTION) {
            answer?.complete(status)
            return
        }
        @Suppress("DEPRECATION") // The new way is of Android 13.
        question = intent.getParcelableExtra(Intent.EXTRA_INTENT)
        showQuestion()
    }

    private fun showQuestion() {
        val intent = question
        if (!isVisible || intent == null) return
        question = null
        runCatching { activity.startActivity(intent) }.onFailure { answer?.complete(PackageInstaller.STATUS_FAILURE) }
    }

    fun onVisible() {
        isVisible = true
        showQuestion()
    }

    fun onHidden() {
        isVisible = false
    }

    fun onClosed() {
        isClosed = true
        InstallReceiver.listener = null
    }

    private fun abandonAll() = installer.mySessions.forEach { runCatching { installer.abandonSession(it.sessionId) } }
}
