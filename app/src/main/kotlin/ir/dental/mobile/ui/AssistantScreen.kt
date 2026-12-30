package ir.dental.mobile.ui

import android.view.Gravity
import android.view.MotionEvent
import android.view.View
import android.widget.LinearLayout
import ir.dental.mobile.AppController
import ir.dental.mobile.assistant.*
import ir.dental.mobile.bridge.*
import ir.dental.mobile.format.moment
import ir.dental.mobile.format.t
import ir.dental.mobile.format.textOf

private fun said(key: String) = textOf(BridgeFailure(key))

/** «دندان هوشمند» on the phone: one conversation in the colleague's session on the computer (FR-21). */
fun Ui.assistantScreen(app: AppController, insets: Pad) {
    val chat = app.chat
    val isAsking = app.leaving != null || app.picking || app.settingsOpen || app.offeringSpeech
    box("assistant") {
        column("conversation", pad = insets) {
            header(app)
            conversation(app)
            if (chat.ended || chat.busy) readOnlyBand(app) else messageBox(app)
        }.at(FILL, FILL).covered(isAsking)
        when {
            app.leaving != null -> leaveQuestion(app, insets)
            app.picking -> pickerSheet(app, insets)
            app.settingsOpen -> settingsSheet(app, insets)
            app.offeringSpeech -> speechQuestion(app, insets)
        }
    }.at(FILL, FILL)
}

/** One thin line: whose session (FR-6), or that it is connecting again (FR-19). The rest is in the settings. */
private fun Ui.header(app: AppController) {
    val look = Look(border = colors.border, side = Gravity.BOTTOM)
    row("header", gap = 10, pad = Pad(4, 0, 16, 0), look = look) {
        if (app.reconnecting) {
            spinner(colors.warnForeground, 12)
        } else {
            box(look = Look(EMERALD, 99f, faded(colors.background, 0.78f), 2f)).at(12, 12)
        }
        text(
            if (app.reconnecting) t("mobile.assistant.reconnecting") else app.session?.fullName.orEmpty(),
            13,
            600,
            1.35f,
            if (app.reconnecting) colors.warnForeground else colors.foreground,
            lines = 1,
            live = app.reconnecting,
        ).at(weight = 1f)
        iconButton(Icons.SETTINGS, t("mobile.assistant.settings"), app::openSettings, 20)
    }
}

private fun Ui.conversation(app: AppController) {
    val chat = app.chat
    // What is at the end of the conversation; earlier messages do not change it.
    val newest = listOf(chat.conversation, chat.items.lastOrNull()?.id, chat.state, app.running)
    val scroll = view("chat", null) { EndScroll(it).apply { isFillViewport = true } }.at(FILL, 0, weight = 1f)
    scroll.onMoved = {
        // Earlier messages are read when the colleague comes near the top, or when they do not fill the screen. After a failure
        // only the button tries again.
        if (scroll.above < 1 && !app.olderFailed) app.loadOlder()
    }
    Ui(scroll).run {
        column(gap = 10, pad = Pad(16, 8, 16, 16)) { lines(app) }
        end()
    }
    if (scroll.memory.state != newest) {
        scroll.memory.state = newest
        scroll.toEnd()
    }
}

private fun Ui.lines(app: AppController) {
    val chat = app.chat
    if (chat.isEmpty && !app.running && chat.state == ConversationState.OPEN) return welcome(app)
    if (chat.more) older(app)
    // While a tool runs, its line is the spinner below.
    val hidesLast = app.running && chat.working != null && chat.items.lastOrNull() is StepLine
    val shown = if (hidesLast) chat.items.dropLast(1) else chat.items
    val last = shown.lastOrNull()
    for (item in shown) {
        val card = (item as? CardLine)?.card
        // A long conversation stays as it is while only its end changes.
        val made = if (card == null) {
            listOf(item, colors, textDensity, group.width)
        } else {
            val until = (card as? DoneCard)?.undoUntil ?: (card as? PaymentRecordedCard)?.undoUntil
            listOf(
                item, colors, textDensity, group.width, app.canDecide, app.canSend, chat.busy, app.reconnecting, app.tapped,
                app.lostPayment, minutesLeft(until),
            )
        }
        column(item.id, made = made) { line(app, item) }.isLive(item === last)
    }
    if (app.running) working(chat.working)
}

private fun Ui.line(app: AppController, item: ChatItem) {
    when (item) {
        is UserLine -> userBubble(item)
        is AssistantLine -> reply(item.text)
        is CardLine -> cardView(item.card, app)
        is NoticeLine -> iconLine(Icons.WARNING, colors.warnForeground, said(item.key), 14, colors.warnForeground)
        is StepLine -> iconLine(Icons.CHECK, colors.paid, said("assistant.log.tools.${item.tool}"))
        is PastCardLine -> {
            val outcome = said("assistant.log.outcomes.${item.outcome}")
            iconLine(Icons.HISTORY, colors.mutedForeground, "${said("assistant.log.tools.${item.tool}")} · $outcome")
        }
    }
}

/** Above the first message while the computer has earlier ones (FR-33). */
private fun Ui.older(app: AppController) = box("older") {
    if (app.olderFailed) {
        button(t("assistant.retry"), if (app.reconnecting) null else app::loadOlder, icon = Icons.REFRESH)
            .at(gravity = Gravity.CENTER)
    } else if (app.loadingOlder) {
        spinner().named(t("mobile.chats.reading")).at(16, 16, gravity = Gravity.CENTER)
    }
}.at(height = TOUCH)

/** The assistant's round mark. */
private fun Ui.mark() = box("mark", look = Look(radius = 99f, isBrand = true)) {
    icon(Icons.SPARKS, 14, ON_BRAND).at(gravity = Gravity.CENTER)
}.at(24, 24)

/** How a colleague would say it. */
private fun sentence(suggestion: Suggestion): Pair<Int, String> {
    // Some doctors are registered with their title.
    val title = t("mobile.suggest.doctorName", "name" to "").trim()
    fun titled(name: String) = if (name.startsWith(title)) name else t("mobile.suggest.doctorName", "name" to name)
    return when (suggestion) {
        is TextSuggestion -> Icons.SPARKS_OUTLINED to suggestion.text
        is DaySuggestion -> {
            val doctor = suggestion.doctor
            val day = if (suggestion.tomorrow) "omorrow" else "oday"
            Icons.CALENDAR to
                if (doctor == null) t("mobile.suggest.t$day") else t("mobile.suggest.doctorT$day", "doctor" to titled(doctor))
        }
        is NextAppointmentSuggestion -> Icons.FIND_PERSON to t("mobile.suggest.nextAppointment", "patient" to suggestion.patient)
        is BookSuggestion -> {
            val doctor = suggestion.doctor
            Icons.EDIT_CALENDAR to
                if (doctor == null) t("mobile.suggest.book", "patient" to suggestion.patient)
                else t("mobile.suggest.bookWith", "patient" to suggestion.patient, "doctor" to titled(doctor))
        }
    }
}

/** Sees every touch on what is in it, and leaves it to that. */
private class Watched(context: android.content.Context) : LinearLayout(context) {
    var onPressed: (Boolean) -> Unit = {}

    override fun dispatchTouchEvent(event: MotionEvent): Boolean {
        when (event.actionMasked) {
            MotionEvent.ACTION_DOWN -> onPressed(true)
            MotionEvent.ACTION_UP, MotionEvent.ACTION_CANCEL -> {
                val taken = super.dispatchTouchEvent(event)
                onPressed(false)
                return taken
            }
        }
        super.dispatchTouchEvent(event)
        return true
    }
}

private fun Ui.welcome(app: AppController) {
    val watched = view("welcome", null) { Watched(it).apply { orientation = LinearLayout.VERTICAL } }.apply {
        onPressed = app::pressSuggestions
        setGap(6)
    }.at()
    Ui(watched).run {
        row(gap = 8) {
            mark()
            text(t("mobile.assistant.welcomeTitle"), 14, 600, 1.5f).at(weight = 1f)
        }
        val suggestions = app.suggestions
        val shown = when {
            // Nothing yet while the computer is asked: other lines would take their place under the finger.
            suggestions == null -> emptyList()
            suggestions.isEmpty() -> listOf(
                Icons.CALENDAR to t("mobile.suggest.today"),
                Icons.CALENDAR to t("mobile.suggest.tomorrow"),
                Icons.EDIT_CALENDAR to t("mobile.suggest.bookAny"),
            )
            else -> suggestions.map(::sentence)
        }
        for ((icon, text) in shown) {
            // It goes to the message box; the colleague sends it.
            val use = { app.draft.text = text }
            button(text, if (app.canSend) use else null, icon = icon, iconSize = 16, weight = 400, pad = Pad(12, 8), start = true)
        }
        end()
    }
}

private fun Ui.userBubble(line: UserLine) {
    if (line.at != null) muted(moment(line.at), 12, 1.43f).at(bottom = 6).gravity = Gravity.CENTER
    val look = Look(colors.userBubble, radii = listOf(16f, 16f, 4f, 16f))
    // At the end, which is on the left; at most 86 % of the width.
    val widest = ((context.resources.configuration.screenWidthDp - 32) * 0.86f).toInt()
    column("bubble", gap = 6, pad = Pad(12, 8), look = look, limit = widest) {
        if (line.pictures.isNotEmpty()) {
            flow(6) { line.pictures.forEachIndexed { index, picture -> thumb(picture, index + 1) } }.at(WRAP)
        }
        // Photos can go without words.
        if (line.text.isNotEmpty()) {
            text(line.text, height = 1.7f).at(WRAP).contentDescription = "${t("mobile.assistant.you")} ${line.text}"
        }
        // How many went with a message of an earlier conversation: nobody keeps the photos themselves.
        if (line.photos > 0 && line.pictures.isEmpty()) {
            row(gap = 6) {
                icon(Icons.IMAGE, 15)
                text(t("mobile.chats.photos", "number" to line.photos), 13, height = 1.7f)
            }.at(WRAP)
        }
    }.at(WRAP, gravity = Gravity.END)
}

/** The assistant's reply: plain text only, never Markdown, links or images (AC-22). */
private fun Ui.reply(text: String) {
    row(gap = 8) {
        mark()
        text(t("assistant.title"), 12, 500, color = colors.mutedForeground)
    }.at(bottom = 2)
    text(text, height = 1.85f)
}

private fun Ui.iconLine(icon: Int, iconColor: Int, text: String, size: Int = 13, color: Int = colors.mutedForeground) {
    row(gap = 6, center = false) {
        icon(icon, 14, iconColor).at(top = 4)
        text(text, size, height = 1.7f, color = color).at(weight = 1f)
    }
}

/** The tool being run, or the assistant thinking (FR-24: no word-by-word reply). */
private fun Ui.working(tool: String?) = row("working", gap = 8) {
    spinner(size = 14)
    text(if (tool == null) t("assistant.thinking") else said("assistant.working.$tool"), 13, height = 1.7f, live = true).at(weight = 1f)
}
