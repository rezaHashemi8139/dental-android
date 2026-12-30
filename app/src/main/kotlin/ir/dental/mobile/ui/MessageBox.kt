// Under the conversation: the message box with its photos, sound and send or stop button.
package ir.dental.mobile.ui

import android.text.InputFilter
import android.text.InputType
import android.view.Gravity
import android.view.View
import ir.dental.mobile.AppController
import ir.dental.mobile.assistant.*
import ir.dental.mobile.async.launch
import ir.dental.mobile.bridge.AttachmentKind
import ir.dental.mobile.format.t
import ir.dental.mobile.format.textOf
import ir.dental.mobile.format.two

/** Desktop FR-5: the longest message. */
private const val MAX_MESSAGE = 2000

/** The longest recording (FR-27); it ends there by itself. */
private const val MAX_RECORDING = 120_000L

/** The box, why it is closed, and the notice that is always there (AC-61). */
fun Ui.messageBox(app: AppController) {
    val attachments = app.attachments
    val closed = app.reconnecting || app.computerOffline
    val session = app.session ?: return
    column("messageBox", gap = 6, pad = Pad(12, 8), look = Look(colors.background, border = colors.border, side = Gravity.TOP)) {
        when {
            app.reconnecting -> statusLine(t("mobile.assistant.reconnectLine"), Tone.WARN, Icons.NO_WIFI, "closed")
            // It never reaches the server, whatever its internet does.
            app.computerOffline && session.isDemo -> statusLine(t("mobile.demoMode.assistantOff"), icon = Icons.SCIENCE, key = "closed")
            app.computerOffline -> {
                val text = withHost(session.hostname) { t("mobile.assistant.offline", "computer" to it) }
                statusLine(text, icon = Icons.NO_WIFI, key = "closed")
            }
        }
        turnError(app)
        attachments.failure?.let { failure ->
            statusLine(textOf(failure), Tone.WARN, Icons.WARNING, "failure") {
                iconButton(Icons.CLOSE, t("mobile.assistant.closeMessage"), attachments::closeMessage, 18, color = colors.warnForeground)
            }
            if (attachments.offersSettings) {
                button(t("mobile.qr.phoneSettings"), app.camera::openPhoneSettings, ButtonLook.PLAIN, Icons.SETTINGS, key = "settings").at(WRAP)
            }
        }
        if (app.canSend && app.chat.retryOffered) {
            button(t("assistant.retry"), app::retry, icon = Icons.REFRESH, key = "retry").at(WRAP)
        }
        if (attachments.photos.isNotEmpty() || attachments.readingPhotos) photos(app)
        attachments.sentPhotos?.let { if (it < 1) progress(it) }
        val step = attachments.voice
        box("input") { if (step == null) textBox(app, closed) else voiceBox(app, step) }.apply {
            alpha = if (closed) 0.55f else 1f
        }
        note(t("assistant.notice"))
    }
}

/** Why the last request was refused. */
private fun Ui.turnError(app: AppController) {
    app.turnError?.let { statusLine(textOf(it), Tone.ERROR, Icons.ERROR, "turnError") }
}

/** The photos of the next message, each with its ×. */
private fun Ui.photos(app: AppController) = flow(10, 8) {
    val attachments = app.attachments
    attachments.photos.toList().forEachIndexed { index, photo ->
        box(photo) {
            thumb(photo, index + 1).at(THUMB, THUMB, gravity = Gravity.BOTTOM or Gravity.START)
            iconButton(
                Icons.CLOSE,
                t("mobile.photos.remove", "number" to index + 1),
                if (app.running) null else ({ attachments.removePhoto(index) }),
                16,
                color = ON_BRAND,
                fill = 0xCC222222.toInt(),
            ).at(32, 32, gravity = Gravity.TOP or Gravity.END)
        }.at(THUMB + 10, THUMB + 10)
    }
    if (attachments.readingPhotos) {
        row("reading", gap = 8) {
            spinner()
            muted(t("mobile.photos.reading"), height = 1.43f)
        }
    } else {
        muted(t("mobile.photos.count", "count" to attachments.photos.size, "number" to attachments.access.photos), height = 1.43f)
    }
}

private fun Ui.textBox(app: AppController, closed: Boolean) {
    val attachments = app.attachments
    column("text", pad = Pad(4, 2, 4, 4), look = Look(radius = 22f, border = colors.fieldBorder)) {
        field(
            app.draft,
            "message",
            !closed,
            t("mobile.assistant.messageLabel"),
            t(if (app.running) "mobile.assistant.busyPlaceholder" else "assistant.placeholder"),
            maxLines = 5,
            look = null,
            pad = Pad(10, 10, 10, 4),
            setUp = {
                multiline()
                filters = arrayOf(InputFilter.LengthFilter(MAX_MESSAGE))
            },
        )
        row("tools") {
            tools(app)
            view("rest", null, ::View).at(weight = 1f, height = 1)
            if (app.running) {
                stopButton(if (app.reconnecting) null else app::stop)
            } else {
                val hasSomething = app.draft.text.isNotBlank() || attachments.photos.isNotEmpty()
                val sends = app.canSend && hasSomething && !attachments.readingPhotos
                sendButton(t("assistant.send"), if (sends) ({ app.send(app.draft.text, withPhotos = true) }) else null)
            }
        }
    }.at(FILL)
}

/** Enter is a new line: a message goes only with the send button. Android's autofill service does not see the text. */
fun android.widget.EditText.multiline() {
    inputType = InputType.TYPE_CLASS_TEXT or InputType.TYPE_TEXT_FLAG_MULTI_LINE or InputType.TYPE_TEXT_FLAG_CAP_SENTENCES
    importantForAutofill = View.IMPORTANT_FOR_AUTOFILL_NO
    textDirection = View.TEXT_DIRECTION_RTL
    gravity = Gravity.TOP or Gravity.START
}

/** What the clinic's assistant takes now. Without sound the gallery stands in the place of «+». */
private fun Ui.tools(app: AppController) {
    val attachments = app.attachments
    fun tool(key: String, icon: Int, label: String, isOn: Boolean = true, action: () -> Unit) =
        iconButton(icon, t(label), if (app.canSend && isOn) action else null, 22, key = key)
    val hasPhotos = attachments.access.photos > 0
    if (attachments.access.voice) {
        tool("pick", Icons.ADD, "mobile.assistant.fromPhone", action = app::openPicker)
    } else if (hasPhotos) {
        tool("gallery", Icons.IMAGE, "mobile.assistant.gallery") { launch(attachments::pickPhotos) }
    }
    if (hasPhotos) tool("camera", Icons.CAMERA, "mobile.assistant.camera", action = app::openCamera)
    if (app.hasMicrophone) {
        tool("microphone", Icons.MICROPHONE, "mobile.assistant.microphone", app.canUseMicrophone, app::useMicrophone)
    }
}

private fun Ui.sendButton(label: String, action: (() -> Unit)?) =
    iconButton(Icons.SEND, label, action, 20, color = ON_BRAND, fill = BRAND_END, key = "send")

/** «+»: what is picked from the phone, with its limits. */
fun Ui.pickerSheet(app: AppController, insets: Pad) {
    val attachments = app.attachments
    bottomPanel(t("mobile.assistant.fromPhone"), t("mobile.qr.cancel"), app::closePicker, insets) {
        if (attachments.access.photos > 0) {
            val limit = t("mobile.assistant.galleryLimit", "number" to attachments.access.photos)
            choice(Icons.IMAGE, t("mobile.assistant.gallery"), limit) {
                app.closePicker()
                launch(attachments::pickPhotos)
            }
        }
        choice(Icons.SOUND, t("mobile.assistant.audioFile"), t("mobile.audio.limit")) {
            app.closePicker()
            launch(attachments::pickSound)
        }
    }
}

/**
 * Stands in the place of the message box when nothing can be written: the conversation is over, or its turn or card is on the
 * computer (FR-33).
 */
fun Ui.readOnlyBand(app: AppController) {
    val ended = app.chat.ended
    val look = Look(blended(colors.muted, 0.6f, colors.background), border = colors.border, side = Gravity.TOP)
    column("readOnly", gap = 12, pad = Pad(16, 14, 16, 12), look = look) {
        row(gap = 10, center = false) {
            icon(if (ended) Icons.CLOCK else Icons.COMPUTER, 18, colors.primary).at(top = 3)
            text(t(if (ended) "assistant.ended" else "mobile.chats.busyOnComputer"), height = 1.75f, live = true).at(weight = 1f)
        }
        turnError(app)
        if (ended) {
            button(
                t("assistant.startNew"),
                if (app.canLeave) app::newConversation else null,
                ButtonLook.FILLED,
                Icons.NEW_CHAT,
                height = 48,
            )
        }
    }
}

// In the place of the message box while there is a recording, an audio file or its text (FR-27, FR-36). What was typed before
// waits in the box.

private fun Ui.voiceBox(app: AppController, step: VoiceStep) {
    val attachments = app.attachments
    when (step) {
        is Recording -> panel(hint = t("mobile.voice.hint")) {
            row(gap = 8) {
                drop(attachments, isFile = false)
                icon(Icons.RECORD, 14, colors.destructive)
                label(t("assistant.voice.recording"))
                text(t("assistant.voice.time", "time" to clock(step.millis), "limit" to clock(MAX_RECORDING)), 13)
            }
            progress(step.level, 6).at(FILL, 6, sides = 8)
            button(t("assistant.voice.finish"), attachments::finishRecording, ButtonLook.FILLED, Icons.STOP)
        }
        is PreparingSound -> panel {
            row(gap = 10) {
                spinner().at(16, 16, sides = 4)
                label(t("mobile.audio.preparing"))
                drop(attachments, isFile = true)
            }
        }
        is SoundReady -> {
            val isFile = step.kind == AttachmentKind.AUDIO_FILE
            val position = step.position
            panel(
                if (isFile) t("mobile.assistant.audioFile") else null,
                t(if (isFile) "mobile.audio.hint" else "mobile.voice.readyHint"),
            ) {
                row(gap = 6) {
                    drop(attachments, isFile)
                    iconButton(
                        if (position != null) Icons.STOP else Icons.PLAY,
                        t(if (position != null) "mobile.voice.stopListening" else "assistant.voice.listen"),
                        attachments::togglePlaying,
                        border = colors.fieldBorder,
                        key = "play",
                    )
                    val share = if (step.millis == 0L) 0.0 else (position ?: 0) / step.millis.toDouble()
                    progress(share, 6).at(weight = 1f, height = 6)
                    text(clock(step.millis), 13)
                    val send: () -> Unit = { launch(attachments::transcribe) }
                    sendButton(t(if (isFile) "mobile.audio.send" else "mobile.voice.send"), if (app.canSend) send else null)
                }
            }
        }
        is Transcribing -> panel {
            row(gap = 10) {
                spinner().at(16, 16, sides = 4)
                label(t("assistant.voice.transcribing"))
                stopButton(if (app.reconnecting) null else app::stop)
            }
            if (step.sent < 1) progress(step.sent)
        }
        is TranscriptReady -> transcript(app)
    }
}

/** Nothing is asked before the colleague sends this text (FR-27). */
private fun Ui.transcript(app: AppController) {
    val attachments = app.attachments
    val written = attachments.transcript.text.trim()
    val tooLong = written.codePointCount(0, written.length) > MAX_MESSAGE
    panel(t("mobile.audio.transcript"), t("mobile.audio.transcriptHint")) {
        field(
            attachments.transcript,
            "transcript",
            !app.running,
            t("mobile.audio.transcript"),
            minLines = 2,
            maxLines = 6,
            setUp = { multiline() },
        )
        if (tooLong) statusLine(t("assistant.voice.shorten"), Tone.WARN, Icons.WARNING)
        row {
            button(t("mobile.qr.cancel"), if (app.running) null else attachments::drop, key = "drop")
            view("rest", null, ::View).at(weight = 1f, height = 1)
            if (app.running) {
                stopButton(if (app.reconnecting) null else app::stop)
            } else {
                val sends = app.canSend && !tooLong && written.isNotEmpty()
                sendButton(t("assistant.send"), if (sends) ({ app.send(written, withPhotos = true) }) else null)
            }
        }
    }
}

private inline fun Ui.panel(name: String? = null, hint: String? = null, content: Ui.() -> Unit) {
    column("voice", gap = 8, pad = Pad(8), look = Look(radius = 22f, border = colors.fieldBorder)) {
        if (name != null) {
            row("name", gap = 8, pad = Pad(8, 0)) {
                icon(Icons.SOUND, 16, colors.primary)
                label(name)
            }
        }
        content()
        if (hint != null) muted(hint, 12, 1.6f).at(sides = 8)
    }.at(FILL)
}

private fun Ui.label(text: String) = text(text, 14, 500, 1.6f, live = true).at(weight = 1f)

/** The bin of a recording. A picked file is only let go, not deleted: no bin. */
private fun Ui.drop(attachments: Attachments, isFile: Boolean) = iconButton(
    if (isFile) Icons.CLOSE else Icons.DELETE,
    t(if (isFile) "mobile.audio.remove" else "mobile.voice.discard"),
    attachments::drop,
    key = "dropSound",
)

private fun clock(millis: Long) = "${millis / 60_000}:${two((millis / 1000 % 60).toInt())}"
