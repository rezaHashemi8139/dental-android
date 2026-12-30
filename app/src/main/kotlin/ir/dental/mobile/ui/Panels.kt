// What stands over the screens of a session.
package ir.dental.mobile.ui

import android.view.Gravity
import ir.dental.mobile.AppController
import ir.dental.mobile.files.FileTransfers
import ir.dental.mobile.files.Transfer
import ir.dental.mobile.files.TransferStep
import ir.dental.mobile.files.fileName
import ir.dental.mobile.format.t
import ir.dental.mobile.format.textOf

/** Before another conversation is opened while a card waits: the card closes and nothing is recorded. */
fun Ui.leaveQuestion(app: AppController, insets: Pad) {
    val title = t(if (app.leaving?.to == null) "assistant.newConversation" else "mobile.chats.leaveCard")
    question(title, title, if (app.canLeave) app::leaveCard else null, app::stay, insets) {
        statusLine(t("mobile.chats.cardCloses"), Tone.WARN, Icons.WARNING)
    }
}

/** A line of a sheet: [action] null while it cannot be used. */
fun Ui.choice(icon: Int, title: String, detail: String?, action: (() -> Unit)?) {
    row("choice", gap = 16, pad = Pad(16, 8), look = Look(radius = RADIUS, touch = faded(colors.foreground, 0.1f))) {
        icon(icon, 22, if (action == null) faded(colors.foreground, 0.38f) else colors.primary)
        column {
            text(title, 15, 500, color = if (action == null) faded(colors.foreground, 0.38f) else colors.foreground)
            if (detail != null) muted(detail, height = 1.43f)
        }.at(weight = 1f)
    }.apply { minimumHeight = dp(48) }.tap(action = action)
}

/** «تنظیمات»: which computer (FR-6), the ways out of this conversation, and what the assistant does. */
fun Ui.settingsSheet(app: AppController, insets: Pad) {
    val session = app.session ?: return
    val here = !app.reconnecting
    fun then(action: () -> Unit) = {
        app.closeSettings()
        action()
    }
    bottomPanel(t("mobile.assistant.settings"), t("assistant.access.close"), app::closeSettings, insets) {
        text(withHost(session.hostname) { t("mobile.assistant.connectedTo", "computer" to it) }, 12, height = 1.7f,
            color = colors.mutedForeground, lines = 1).at(sides = 8)
        choice(Icons.HISTORY, t("mobile.chats.open"), null, if (here) then(app::openChats) else null)
        choice(
            Icons.NEW_CHAT,
            t("assistant.newConversation"),
            null,
            if (app.canLeave && !app.chat.isEmpty) then(app::newConversation) else null,
        )
        choice(
            Icons.UPLOAD_FILE,
            t("mobile.files.send"),
            null,
            if (here && !app.files.isSending) then { ir.dental.mobile.async.launch(app.files::send) } else null,
        )
        // Put off before, or not offered yet because the colleague was busy.
        app.updates.available?.let {
            choice(Icons.DOWNLOAD, t("mobile.update.title"), t("update.available", "version" to it.name), then(app.updates::ask))
        }
        choice(Icons.POWER_OFF, t("mobile.assistant.disconnect"), null, then(app::disconnect))
        divider().at(FILL, 1, top = 8, bottom = 8)
        column("about", gap = 6, pad = Pad(8, 4)) {
            muted(t("mobile.assistant.welcomeText"), 12)
            if (app.media.photos > 0 && app.media.voice) muted(t("mobile.assistant.welcomeMedia"), 12)
            muted(withHost(session.hostname) { t("mobile.assistant.welcomeWhere", "computer" to it) }, 12)
        }
    }
}

fun Ui.divider() = view("divider", null) { android.view.View(it) }.apply { looks(Look(colors.border)) }.at(FILL, 1)

/**
 * Before a recording: whether the computer may download what turns speech into text, and how far it is. The download goes on
 * when this is closed.
 */
fun Ui.speechQuestion(app: AppController, insets: Pad) {
    val speech = app.media.speech ?: return
    val offer = speech.offer ?: return
    val session = app.session ?: return
    val percent = app.speechDownload
    val failure = app.speechFailure
    question(
        t(if (speech.installed) "speechModel.updateTitle" else "speechModel.title"),
        if (percent == null) t("speechModel.download") else t("speechModel.downloading", "percent" to percent),
        if (app.canInstallSpeech) app::installSpeech else null,
        app::closeSpeechOffer,
        insets,
        cancelLabel = t(if (percent == null) "speechModel.later" else "speechModel.close"),
    ) {
        val key = if (speech.installed) "mobile.speech.updateDescription" else "mobile.speech.description"
        text(withHost(session.hostname) { t(key, "computer" to it, "size" to fileSize(offer.size)) }, height = 1.7f)
        if (percent != null) {
            progress(percent / 100.0)
            muted(t("speechModel.background"))
        } else if (failure != null) {
            statusLine(textOf(failure), Tone.ERROR, Icons.ERROR)
        }
    }
}

/** While the phone is connected to a computer in demo mode, over every screen, so nobody takes its clinic for a real one. */
fun Ui.demoBar(insets: Pad) {
    row("demo", gap = 4, pad = Pad(insets.left, insets.top + 2, insets.right, 2), look = Look(0xFFFFD230.toInt())) {
        icon(Icons.SCIENCE, 14, 0xFF000000.toInt())
        text(t("mobile.demoMode.banner"), 12, 600, 1.3f, 0xFF000000.toInt())
    }.gravity = Gravity.CENTER
}

/** [bytes] as text, in the largest unit that keeps the number at 1 or more. */
fun fileSize(bytes: Long): String {
    var number = bytes.toDouble()
    var unit = 0
    while (number >= 1024 && unit < 3) {
        number /= 1024
        unit++
    }
    // Below 10 one digit after the point says something.
    val tenths = if (number < 9.95) Math.round(number * 10) else Math.round(number) * 10
    val shown = if (tenths % 10 == 0L) "${tenths / 10}" else "${tenths / 10}٫${tenths % 10}"
    return t("mobile.files." + arrayOf("bytes", "kb", "mb", "gb")[unit], "n" to shown)
}

/** A name from another device: the reading direction of its first letter, and none of it reaches the text around it. */
private fun isolated(name: String) = "\u2068$name\u2069"

/** The files on their way, over whatever screen of the session: the colleague goes on working meanwhile. */
fun Ui.transferBars(files: FileTransfers, insets: Pad) {
    val transfers = listOfNotNull(files.outgoing, files.incoming)
    if (transfers.isEmpty()) return
    column("transfers", pad = Pad(insets.left, insets.top, insets.right, 0), look = Look(colors.card)) {
        for (transfer in transfers) transferBar(files, transfer)
    }
}

private fun Ui.transferBar(files: FileTransfers, transfer: Transfer) {
    val isOutgoing = transfer === files.outgoing
    val failed = transfer.step == TransferStep.FAILED
    val icon = when (transfer.step) {
        TransferStep.WAITING -> Icons.UPLOAD_FILE
        TransferStep.MOVING -> if (isOutgoing) Icons.UPLOAD else Icons.DOWNLOAD
        TransferStep.DONE -> Icons.CHECK_CIRCLE
        TransferStep.FAILED -> Icons.ERROR
    }
    val status = when (transfer.step) {
        TransferStep.WAITING -> t("mobile.files.waiting")
        TransferStep.MOVING -> {
            val moving = t(if (isOutgoing) "mobile.files.sending" else "mobile.files.receiving")
            "$moving: " + t("mobile.files.progress", "done" to fileSize(transfer.bytes), "size" to fileSize(transfer.size))
        }
        TransferStep.DONE -> t(if (isOutgoing) "mobile.files.sent" else "mobile.files.saved")
        TransferStep.FAILED -> transfer.failure?.let(::textOf).orEmpty()
    }
    row(
        if (isOutgoing) "outgoing" else "incoming",
        gap = 10,
        pad = Pad(6, 6, 14, 6),
        look = Look(border = colors.border, side = Gravity.BOTTOM),
    ) {
        icon(icon, 22, if (failed) colors.errorForeground else colors.primary)
        column(gap = 2) {
            if (transfer.name.isNotEmpty()) text(isolated(transfer.name), 13, 600, lines = 1)
            // Not every step of the numbers is read out.
            text(
                status,
                12,
                height = 1.6f,
                color = if (failed) colors.errorForeground else colors.mutedForeground,
                live = transfer.step != TransferStep.MOVING,
            )
            if (!transfer.isOver) progress(if (transfer.step == TransferStep.MOVING) transfer.share else null)
        }.at(weight = 1f)
        button(t(if (transfer.isOver) "mobile.files.close" else "mobile.files.cancel"), { files.dismiss(transfer) }, ButtonLook.PLAIN)
    }
}

/** The computer wants to send a file: where to save it, if at all. */
fun Ui.offerQuestion(app: AppController, insets: Pad) {
    val files = app.files
    val offer = files.offer ?: return
    question(
        t("mobile.files.incomingTitle"),
        t("mobile.files.save"),
        { ir.dental.mobile.async.launch(files::save) },
        files::decline,
        insets,
        cancelLabel = t("mobile.files.decline"),
        working = files.choosingPlace,
    ) {
        text(withHost(app.session?.hostname.orEmpty()) { t("mobile.files.incoming", "computer" to it) }, height = 1.7f)
        row(gap = 10, pad = Pad(12), look = Look(colors.muted, RADIUS)) {
            icon(Icons.FILE, 24, colors.primary)
            column {
                text(isolated(fileName(offer.name)), weight = 600, height = 1.6f, lines = 3)
                muted(fileSize(offer.size), height = 1.43f)
            }.at(weight = 1f)
        }
        muted(t("mobile.files.ask"))
    }
}
