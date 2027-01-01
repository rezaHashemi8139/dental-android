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
        is Recording -> recording(attachments, step)
        is PreparingSound -> panel {
            row(gap = 10) {
                spinner().at(16, 16, sides = 4)
                label(t("mobile.audio.preparing"))
                drop(attachments, isFile = true)
            }
        }
        is SoundReady -> soundReady(app, step)
        is Transcribing -> onItsWay(app, step.sound, step.sent)
        is SendingTranscript -> onItsWay(app, step.sound, 1.0)
        is TranscriptReady -> transcript(app)
    }
}

/** The voice as it is heard, between the bin and the button that ends the recording. */
private fun Ui.recording(attachments: Attachments, step: Recording) = panel(hint = t("mobile.voice.hint")) {
    heading(t("assistant.voice.recording"), step.millis, MAX_RECORDING) { view("pulse", null, ::PulseView).at(18, 18) }
    row("sound", gap = 6) {
        drop(attachments, isFile = false)
        view("wave", null, ::WaveView).apply { show(step.millis, step.level) }.at(weight = 1f, height = 52)
        box("finish") {
            view("halo", null, ::HaloView).apply { show(step.level, step.millis / MAX_RECORDING.toFloat()) }.at(FILL, FILL)
            mainButton(Icons.STOP, 24, t("assistant.voice.finish"), attachments::finishRecording)
        }.at(72, 72)
    }
}

/** The whole sound, to listen to and then to send. */
private fun Ui.soundReady(app: AppController, step: SoundReady) {
    val attachments = app.attachments
    val isFile = step.kind == AttachmentKind.AUDIO_FILE
    val position = step.position
    panel(hint = t(if (isFile) "mobile.audio.hint" else "mobile.voice.readyHint")) {
        val name = t(if (isFile) "mobile.assistant.audioFile" else "mobile.voice.name")
        heading(name, position ?: step.millis, if (position != null) step.millis else null) { icon(Icons.SOUND, 18, colors.primary) }
        row("sound", gap = 6) {
            drop(attachments, isFile)
            iconButton(
                if (position != null) Icons.STOP else Icons.PLAY,
                t(if (position != null) "mobile.voice.stopListening" else "assistant.voice.listen"),
                attachments::togglePlaying,
                color = colors.primary,
                fill = faded(BRAND_START, 0.16f),
                key = "play",
            )
            val share = position?.let { if (step.millis == 0L) 0f else (it / step.millis.toFloat()).coerceAtMost(0.999f) }
            view("whole", null, ::SoundView).apply { show(step.sound, share) }.at(weight = 1f, height = 52)
            // As high as while it was recorded: the box does not jump.
            box("send") {
                mainButton(Icons.SEND, 22, t(if (isFile) "mobile.audio.send" else "mobile.voice.send"), if (app.canSend) app::sendSound else null)
            }.at(52, 72)
        }
    }
}

/** The sound goes to the computer, becomes text there, and that text goes to the assistant. */
private fun Ui.onItsWay(app: AppController, sound: ByteArray, sent: Double) = panel {
    heading(t("assistant.voice.transcribing")) { spinner(colors.primary).at(18, 18) }
    row("sound", gap = 10, pad = Pad(8, 0, 4, 0)) {
        view("whole", null, ::SoundView).apply { show(sound, sent.toFloat()) }.at(weight = 1f, height = 52)
        stopButton(if (app.reconnecting) null else app::stop)
    }
}

/** What this step is, and its time. [limit]: what the time runs to, for screen readers. */
private inline fun Ui.heading(name: String, millis: Long? = null, limit: Long? = null, mark: Ui.() -> Unit) {
    row("heading", gap = 8, pad = Pad(8, 2, 8, 0)) {
        mark()
        label(name)
        if (millis != null) {
            val time = if (limit == null) clock(millis) else t("assistant.voice.time", "time" to clock(millis), "limit" to clock(limit))
            text(clock(millis), 20, 600).apply { if (contentDescription != time) contentDescription = time }
        }
    }
}

/** The round button for the next step, in the logo's colours. */
private fun Ui.mainButton(icon: Int, size: Int, label: String, action: (() -> Unit)?) {
    val look = if (action != null) Look(radius = 99f, isBrand = true, touch = faded(ON_BRAND, 0.24f))
    else Look(faded(colors.foreground, 0.12f), 99f)
    icon(icon, size, if (action != null) ON_BRAND else faded(colors.foreground, 0.38f))
        .apply { looks(look) }
        .named(label)
        .tap(action = action)
        .at(48, 48, gravity = Gravity.CENTER)
}

/** A text that did not go by itself: nothing is asked before the colleague sends it (FR-27). */
private fun Ui.transcript(app: AppController) {
    val attachments = app.attachments
    val written = attachments.transcript.text.trim()
    val tooLong = isTooLong(written)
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
    val look = Look(blended(BRAND_START, 0.06f, colors.background), 22f, border = faded(BRAND_START, 0.5f))
    column("voice", gap = 8, pad = Pad(8), look = look) {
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
