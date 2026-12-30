package ir.dental.mobile.update

import ir.dental.mobile.async.Notifier
import ir.dental.mobile.async.launch
import ir.dental.mobile.async.loop

/** Android did not take the downloaded app: trying again may not help. */
class NotInstalled : Exception()

/** Finds and installs new versions of this app. */
interface Updater {
    /** Null: there is nothing newer. Throws when the server does not answer. */
    suspend fun newest(): NewVersion?

    /**
     * Downloads [version] and hands it to Android, which ends this app when it is installed. Returns when the colleague refused
     * it in Android's own question. Throws [NotInstalled], or anything else when the download failed.
     */
    suspend fun install(version: NewVersion, onProgress: (Double) -> Unit)
}

/**
 * New versions of this app. An optional one is offered once each time the app starts; a required one closes the app until it is
 * installed. In memory only, as nothing may be stored on the phone: without the server, an old version goes on working.
 */
class Updates(
    /** Null: this build was not told where the server is, and looks for nothing. */
    private val updater: Updater?,
    /** Time that goes on while the phone sleeps, in ms. */
    private val clock: () -> Long,
) : Notifier() {
    var available: NewVersion? = null
        private set

    /** This version may not be used any more. */
    val required get() = available?.required == true

    /** The question whether to install [available] is open. */
    var asking = false
        private set

    /** The version that was offered since the app started. */
    private var offered: String? = null
    val waitsToAsk get() = available.let { it != null && !it.required && it.name != offered }

    var installing = false
        private set

    /** How much of it is here, in percent. */
    var percent = 0
        private set
    var failure: Failure? = null
        private set

    enum class Failure { DOWNLOAD, INSTALL }

    private var checking = false
    private var isVisible = false
    private var nextCheck = Long.MIN_VALUE
    private var stopTimer: (() -> Unit)? = null

    fun onVisible() {
        isVisible = true
        // Whether it is still required, or withdrawn.
        if (required) nextCheck = Long.MIN_VALUE
        checkWhenDue()
    }

    fun onHidden() {
        isVisible = false
        stopTimer?.invoke()
    }

    private fun checkWhenDue() {
        stopTimer?.invoke()
        val updater = updater ?: return
        if (!isVisible || checking || installing) return
        val now = clock()
        if (now < nextCheck) stopTimer = loop.later(nextCheck - now, ::checkWhenDue) else check(updater)
    }

    private fun check(updater: Updater) {
        checking = true
        launch {
            val found = runCatching { updater.newest() }
            checking = false
            nextCheck = clock() + if (found.isSuccess) INTERVAL else RETRY
            // What is being installed stays as it was found.
            if (found.isSuccess && !installing) {
                available = found.getOrNull()
                if (available == null || required) asking = false
                changed()
            }
            checkWhenDue()
        }
    }

    /** Opens the question. */
    fun ask() {
        val version = available ?: return
        offered = version.name
        failure = null
        asking = !version.required
        changed()
    }

    /** «بعداً». */
    fun later() {
        if (installing) return
        asking = false
        changed()
    }

    fun install() {
        val updater = updater ?: return
        val version = available
        if (version == null || installing) return
        installing = true
        percent = 0
        failure = null
        changed()
        launch {
            val end = runCatching {
                updater.install(version) {
                    val now = (it * 100).toInt()
                    if (now != percent) {
                        percent = now
                        changed()
                    }
                }
            }
            installing = false
            failure = when (end.exceptionOrNull()) {
                null -> null
                is NotInstalled -> Failure.INSTALL
                else -> Failure.DOWNLOAD
            }
            changed()
            // The server may have another one by now.
            if (failure != null) nextCheck = Long.MIN_VALUE
            checkWhenDue()
        }
    }

    private companion object {
        const val INTERVAL = 60 * 60_000L
        const val RETRY = 5 * 60_000L
    }
}
