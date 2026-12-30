// The cards as the computer built them (FR-28). A button sends back only its token; nothing else confirms. Plain text without a
// copy menu (FR-29f), and without the buttons that open desktop pages.
package ir.dental.mobile.ui

import android.view.Gravity
import android.view.View
import android.widget.TableLayout
import android.widget.TableRow
import ir.dental.mobile.AppController
import ir.dental.mobile.async.loop
import ir.dental.mobile.bridge.*
import ir.dental.mobile.format.*

/** [WAITING]: a tap whose result is not known yet. */
private enum class Edge { PLAIN, PENDING, WAITING, DANGER, DONE, OFF }

private const val DOT = " · "

/** The text of a key the computer sent. */
private fun said(key: String) = textOf(BridgeFailure(key))

private fun reasons(keys: List<String>) = keys.joinToString(" ") { said("assistant.reasons.$it") }

fun Ui.cardView(card: AssistantCard, app: AppController) {
    when (card) {
        is PatientCard -> frame {
            patient(card.patient)
            if (card.alerts.isNotEmpty()) flow(6) { card.alerts.forEach { alert(it) } }
        }
        is AppointmentsCard -> frame {
            if (card.rows.isEmpty()) muted(t("assistant.cards.appointments.empty"))
            card.rows.forEachIndexed { index, row ->
                if (index > 0) divider()
                column {
                    text(row.patient.fullName, weight = 500, height = 1.7f)
                    muted(slotText(row.slot))
                }
            }
        }
        is NotFoundCard -> frame(Edge.PLAIN, Icons.FIND_PERSON, t("assistant.cards.notFound.title")) {
            val name = "${card.firstName} ${card.lastName}".trim()
            if (name.isNotEmpty()) plain(name)
            if (card.mayCreatePatients) muted(t("mobile.assistant.notFoundOnComputer"))
        }
        is TooManyCard -> frame { plain(t("assistant.cards.tooMany")) }
        is ChooserCard -> chooser(card, app)
        is ConfirmCard -> confirm(card, app)
        is DoneCard -> done(card, app)
        is CancelledCard -> frame(
            Edge.OFF,
            if (card.action == CardAction.UNDO) Icons.UNDO else Icons.EVENT_OFF,
            said("assistant.cards.cancelled.${card.action.key}"),
        ) {}
        is DeniedCard -> frame { plain(t("assistant.cards.denied", "permission" to said("roles.permissions.${card.permission}"))) }
        is FailedCard -> frame { plain(said(card.key)) }
        is UnknownCard -> frame { plain(t("mobile.cards.unknown")) }
        is DateChoiceCard -> choice(app, t("assistant.cards.dateChoice"), card.options.map(::dateText))
        is TimeChoiceCard -> choice(app, t("assistant.cards.timeChoice"), card.options)
        is PaymentCard -> payment(card, app)
    }
}

/** A chosen day or time is sent as the colleague's next message, as on the desktop. */
private fun Ui.choice(app: AppController, title: String, labels: List<String>) = frame(Edge.PENDING, Icons.HELP, title) {
    flow(8) { for (label in labels) button(label, if (app.canSend) ({ app.send(label) }) else null) }
}

private inline fun Ui.frame(tone: Edge = Edge.PLAIN, icon: Int = 0, title: String? = null, content: Ui.() -> Unit) {
    val (edge, accent) = when (tone) {
        Edge.PENDING -> faded(colors.primary, 0.7f) to colors.primary
        Edge.WAITING -> AMBER to colors.warnForeground
        Edge.DANGER -> faded(colors.destructive, 0.6f) to colors.destructive
        Edge.DONE -> faded(EMERALD, 0.45f) to colors.paid
        Edge.PLAIN -> faded(colors.foreground, 0.12f) to colors.primary
        Edge.OFF -> colors.border to colors.mutedForeground
    }
    val isStrong = tone == Edge.PENDING || tone == Edge.WAITING || tone == Edge.DANGER
    column("card", gap = 10, pad = Pad(14, 12), look = Look(colors.card, 14f, edge, if (isStrong) 1.5f else 1f)) {
        if (title != null) {
            row("title", gap = 8) {
                if (icon != 0) icon(icon, 20, accent)
                text(title, 16, 600, 1.5f).at(weight = 1f)
            }
        }
        content()
    }
}

private fun Ui.plain(text: CharSequence) = text(text, height = 1.7f)

private fun Ui.onComputer() = note(t("mobile.chats.cardOnComputer"), Icons.COMPUTER)

private fun slotText(slot: SlotView) = dateAndTime(slot.at) + DOT + doctorOf(slot)

private fun doctorOf(slot: SlotView) = slot.doctorName.ifEmpty { t("appointments.noDoctor") }

private fun dateAndTime(at: Long) = dateText(at) + DOT + timeText(at)

/** The name, then what tells namesakes apart. */
private fun Ui.patient(patient: PatientView) = column("patient") {
    text(patient.fullName, weight = 500, height = 1.7f)
    val details = listOfNotNull(
        patient.fatherName.ifEmpty { null }?.let { t("assistant.cards.patient.father", "name" to it) },
        patient.fileNumber?.let { t("assistant.cards.patient.fileNumber", "number" to it) },
        patient.maskedPhone.ifEmpty { null }?.let { t("assistant.cards.patient.phone", "phone" to it) },
        patient.nextAppointment?.let { t("assistant.cards.patient.next", "when" to dateAndTime(it)) },
    )
    if (details.isNotEmpty()) muted(details.joinToString(DOT))
}

private fun Ui.alert(alert: MedicalAlertView) {
    val color = if (alert.severity == "critical") colors.errorForeground else colors.warnForeground
    row(gap = 4, pad = Pad(8, 3), look = Look(radius = 99f, border = faded(color, 0.5f))) {
        icon(Icons.WARNING, 14, color)
        text("${said("patients.alerts.severities.${alert.severity}")}: ${alert.title}", 13, 500, 1.7f, color)
    }
}

/** The amber block inside a confirmation card. */
private inline fun Ui.amber(content: Ui.() -> Unit) =
    column("amber", gap = 4, pad = Pad(10, 8, 14, 8), look = Look(colors.warnBackground, edge = AMBER), content = content)

private fun Ui.amber(text: String) = amber { plain(text) }

private fun Ui.chooser(card: ChooserCard, app: AppController) {
    val isOnComputer = app.chat.busy
    fun decide(token: String) = if (app.canDecide) ({ app.decide(token, confirm = true) }) else null
    frame(
        if (card.answered) Edge.OFF else Edge.PENDING,
        if (card.asks == ChooserAsks.WHICH_PATIENT) Icons.PEOPLE else Icons.HELP,
        t(
            when (card.asks) {
                ChooserAsks.WHICH_PATIENT -> "assistant.cards.chooser.title"
                ChooserAsks.MEANT_PATIENT -> "assistant.cards.chooser.meantPatient"
                ChooserAsks.MEANT_DOCTOR -> "assistant.cards.chooser.meantDoctor"
            },
        ),
    ) {
        // T6: a row with a booking shows all a confirmation card would and books in one tap.
        for (row in card.rows) {
            column(row.token, gap = 6, pad = Pad(10), look = Look(radius = 10f, border = colors.border)) {
                patient(row.patient)
                row.booking?.let { plain(slotText(it)) }
                if (row.warnings.isNotEmpty()) {
                    row("warning", gap = 6, center = false) {
                        icon(Icons.WARNING, 16, colors.warnForeground).at(top = 4)
                        text(reasons(row.warnings), height = 1.7f, color = colors.warnForeground).at(weight = 1f)
                    }
                }
                if (!isOnComputer && !card.answered) {
                    val label = when {
                        row.booking != null -> "assistant.cards.chooser.book"
                        card.asks == ChooserAsks.MEANT_DOCTOR -> "assistant.cards.chooser.chooseDoctor"
                        else -> "assistant.cards.chooser.choose"
                    }
                    button(t(label), decide(row.token))
                }
            }
        }
        if (!card.answered) {
            if (isOnComputer) onComputer()
            else button(t("assistant.cards.chooser.none"), decide(card.noneToken), ButtonLook.PLAIN, key = "none").at(WRAP)
        }
    }
}

private fun Ui.confirm(card: ConfirmCard, app: AppController) {
    val isDanger = card.action == CardAction.CANCEL
    val clash = card.clash
    val label = when {
        isDanger -> "assistant.cards.confirm.cancelAppointment"
        clash != null -> "assistant.cards.confirm.bookAnyway"
        card.action == CardAction.MOVE -> "assistant.cards.confirm.move"
        else -> "assistant.cards.confirm.book"
    }
    frame(
        if (isDanger) Edge.DANGER else Edge.PENDING,
        if (isDanger) Icons.EVENT_OFF else Icons.EDIT_CALENDAR,
        said("assistant.cards.confirm.title.${card.action.key}"),
    ) {
        muted(
            when {
                card.changed -> t("assistant.cards.confirm.changed")
                card.reasons.isEmpty() -> t("assistant.cards.confirm.default")
                else -> reasons(card.reasons)
            },
        )
        details(card.patient, card.current, card.proposed)
        if (clash != null) clash(clash)
        card.lastSyncedAt?.let {
            // The other computers could not be checked (desktop FR-38).
            amber {
                plain(t("assistant.cards.notChecked"))
                muted(if (it > 0) t("assistant.cards.lastSync", "when" to dateAndTime(it)) else t("assistant.cards.neverSynced"))
            }
        }
        if (app.chat.busy) return@frame onComputer()
        val can = app.canDecide
        answers(
            t(label),
            if (can) ({ app.decide(card.token, confirm = true) }) else null,
            // Booking over a clash is allowed but never the prominent choice.
            if (isDanger) ButtonLook.DANGER else if (clash != null) ButtonLook.OUTLINED else ButtonLook.FILLED,
            t(if (isDanger) "assistant.cards.confirm.back" else "assistant.cards.confirm.dismiss"),
            if (can) ({ app.decide(card.token, confirm = false) }) else null,
        )
        if (card.lastSyncedAt != null) {
            button(
                t("assistant.cards.confirm.recheck"),
                if (can) ({ app.recheck(card.token) }) else null,
                ButtonLook.PLAIN,
                Icons.REFRESH,
                key = "recheck",
            ).at(WRAP)
        }
        if (card.action == CardAction.CREATE) note(t("mobile.assistant.cardNote"))
    }
}

/** The two buttons of a card, as high as each other. */
private fun Ui.answers(yes: String, onYes: (() -> Unit)?, look: ButtonLook, no: String, onNo: (() -> Unit)?) {
    row("answers", gap = 8) {
        button(yes, onYes, look, pad = Pad(8, 6), key = "yes").at(weight = 1f, height = FILL)
        button(no, onNo, pad = Pad(8, 6), key = "no").at(weight = 1f, height = FILL)
    }
}

private fun Ui.clash(clash: ClashView) = amber {
    if (clash is DoctorClash) {
        val patient = listOfNotNull(
            clash.patientName.ifEmpty { null },
            clash.fileNumber?.let { t("assistant.cards.patient.fileNumber", "number" to it) },
        )
        plain(t("assistant.cards.clash.doctor", "patient" to patient.joinToString(DOT)))
    } else {
        plain(t("assistant.cards.clash.patient"))
    }
    text(slotText(clash.slot), weight = 500, height = 1.7f)
    if (clash is DoctorClash && clash.taken.isNotEmpty()) {
        muted(t("assistant.cards.clash.taken", "times" to clash.taken.joinToString(DOT, transform = ::timeText)))
    }
}

private fun Ui.done(card: DoneCard, app: AppController) {
    frame(Edge.DONE, Icons.EVENT_DONE, said("assistant.cards.done.${card.action.key}")) {
        if (card.automatic) {
            box("badge", pad = Pad(8, 2), look = Look(colors.muted, 99f)) {
                text(t("assistant.cards.done.automatic"), 12, 500, 1.7f)
            }.at(WRAP)
        }
        if (card.already) muted(t("assistant.cards.done.already"))
        details(card.patient, null, card.slot)
        undo(card.undoToken, card.undoUntil, t("assistant.cards.undoExpired"), app)
    }
}

/** The labelled rows of a booking, move, cancellation or result. */
private fun Ui.details(patient: PatientView, current: SlotView?, proposed: SlotView?) {
    view("details") {
        TableLayout(it).apply {
            setColumnStretchable(1, true)
            setColumnShrinkable(1, true)
        }
    }.fill(null) {
        detail(t("mobile.assistant.patient")) { patient(patient).at(WRAP) }
        if (current != null && proposed != null) {
            // A move: what it was, struck through, and what it becomes.
            detail(t("assistant.cards.confirm.now")) { text(slotText(current), height = 1.7f, struck = true) }
            detail(t("assistant.cards.confirm.after")) { text(slotText(proposed), weight = 500, height = 1.7f) }
        } else {
            val slot = proposed ?: current ?: return@fill
            detail(t("mobile.assistant.time")) { text(dateAndTime(slot.at), weight = 500, height = 1.7f) }
            detail(t("mobile.assistant.doctor")) { text(doctorOf(slot), weight = 500, height = 1.7f) }
        }
    }
}

private inline fun Ui.detail(label: String, value: Ui.() -> Unit) =
    view("detail", null, ::TableRow).apply { padded(Pad(0, 0, 0, 4)) }.fill(null) {
        muted(label, height = 1.83f).apply { setPadding(dp(14), paddingTop, 0, paddingBottom) }
        value()
    }

/** Whole minutes until [until], at least; 0 when it is over. */
fun minutesLeft(until: Long?): Long =
    if (until == null) 0 else (until - System.currentTimeMillis()).coerceAtLeast(0).let { (it + 59_999) / 60_000 }

/**
 * «برگرداندن» with its deadline: one tap (D-091). At the deadline the button goes and the line says so. [expired]: what to do
 * after it.
 */
private fun Ui.undo(token: String?, until: Long?, expired: String, app: AppController) {
    if (token == null || until == null || app.chat.busy) return
    val minutes = minutesLeft(until)
    if (minutes == 0L) {
        muted(expired)
        return
    }
    flow(8, 4) {
        button(t("assistant.cards.undo"), if (app.canDecide) ({ app.undo(token) }) else null, icon = Icons.UNDO)
        muted(t("assistant.cards.undoUntil", "minutes" to minutes, "time" to timeText(until)))
    }.memory.run {
        onGone?.invoke()
        // When the number of minutes changes.
        onGone = loop.later(until - System.currentTimeMillis() - (minutes - 1) * 60_000 + 50) { rebuild() }
    }
}

// Payments (spec-payment-doctor.md FR-116 to FR-121). Every amount is the computer's own text.

/** Keys under `payments.methods`, in the desktop's order. */
private val methods = listOf("cash", "pos", "cardToCard", "accountTransfer", "bankTransfer", "online", "cheque", "other")

private fun methodText(method: String) = said("payments.methods.$method")

private fun Ui.payment(card: PaymentCard, app: AppController) {
    // The tap went out and the link broke before its answer: recorded or not, only the computer knows.
    fun isUnknown(token: String?) = token != null && app.tapped == token && app.reconnecting
    when (card) {
        is PaymentAmountCard -> whichAmount(card, app)
        is PaymentConfirmCard -> confirmPayment(card, app, isUnknown(card.token))
        is PaymentFormCard -> paymentForm(card)
        is PaymentRecordedCard -> recorded(card, app, isUnknown(card.undoToken))
        is PaymentClosedCard -> frame(
            Edge.OFF,
            if (card.undone) Icons.UNDO else Icons.CLOSE,
            t(if (card.undone) "assistant.payment.undone" else "assistant.payment.notRecorded"),
        ) {
            patient(card.patient)
            amount(card.amount, Edge.OFF, struck = card.undone)
        }
    }
}

/** FR-104: the app does not guess; the picked amount comes back as a card to confirm. */
private fun Ui.whichAmount(card: PaymentAmountCard, app: AppController) =
    frame(Edge.PENDING, Icons.HELP, t("assistant.payment.whichAmount")) {
        patient(card.patient)
        if (app.chat.busy) return@frame onComputer()
        fun decide(token: String) = if (app.canDecide) ({ app.decide(token, confirm = true) }) else null
        for (option in card.options) {
            val color = if (app.canDecide) colors.foreground else faded(colors.foreground, 0.38f)
            val look = Look(radius = RADIUS, border = faded(colors.foreground, 0.24f), touch = faded(colors.foreground, 0.12f))
            column(option.token, pad = Pad(12, 8), look = look) { amountLines(option.amount, 20, color = color) }
                .tap(action = decide(option.token))
        }
        button(t("assistant.cards.chooser.none"), decide(card.noneToken), key = "none")
    }

/** The phone has no payment form: the way to it on the computer, and no button. */
private fun Ui.paymentForm(card: PaymentFormCard) {
    val reason = card.reason
    if (reason == PaymentFormReason.AMOUNT) {
        // None of the amounts: nothing was recorded, and nothing waits.
        return frame(Edge.OFF, Icons.CLOSE, t("assistant.payment.notRecorded")) {
            patient(card.patient)
            plain(t("mobile.payment.noAmount"))
        }
    }
    val isRefund = reason == PaymentFormReason.REFUND
    frame(Edge.PLAIN, Icons.COMPUTER, t(if (isRefund) "payments.dialog.refundTitle" else "payments.dialog.addTitle")) {
        patient(card.patient)
        // An amount read from a photo is not shown: it cannot be recorded from here.
        if (card.amount != null && reason != PaymentFormReason.PHOTO) {
            amount(card.amount, Edge.PENDING, if (isRefund) t("payments.fields.refundAmount") else null)
        }
        plain(t(if (reason == PaymentFormReason.PHOTO) "mobile.payment.photo" else "mobile.payment.onComputer"))
    }
}

private fun Ui.recorded(card: PaymentRecordedCard, app: AppController, isUnknown: Boolean) {
    if (isUnknown) {
        return frame(Edge.WAITING, Icons.CLOCK, t("mobile.payment.undoTitle")) {
            patient(card.patient)
            amount(card.amount, Edge.DONE)
            amber(t("mobile.payment.unknown"))
        }
    }
    frame(Edge.DONE, Icons.CHECK_CIRCLE, t("assistant.payment.recorded")) {
        patient(card.patient)
        amount(card.amount, Edge.DONE)
        val isToday = local(card.paidAt).toLocalDate() == local(System.currentTimeMillis()).toLocalDate()
        facts(
            t("payments.fields.method") to methodText(card.method),
            t("payments.fields.paidOn") to
                if (isToday) t("assistant.payment.todayAt", "time" to timeText(card.paidAt)) else dateAndTime(card.paidAt),
        )
        undo(card.undoToken, card.undoUntil, t("mobile.payment.undoOver"), app)
    }
}

/** What the colleague adds to a payment (FR-117). [isChoosing]: the eight methods are open: none was said, or «تغییر». */
private class PaymentChoice(var method: String?) {
    var isChoosing = method == null
    var advance = false
}

/** «این دریافتی ثبت شود؟» */
private fun Ui.confirmPayment(card: PaymentConfirmCard, app: AppController, isUnknown: Boolean) {
    val choice = group.keep { PaymentChoice(card.method) }
    val method = choice.method
    val repeated = card.repeated
    val can = app.canDecide
    frame(
        if (isUnknown) Edge.WAITING else Edge.PENDING,
        if (isUnknown) Icons.CLOCK else Icons.RECEIPT,
        t(if (isUnknown) "assistant.payment.record" else "assistant.payment.title"),
    ) {
        patient(card.patient)
        amount(card.amount, Edge.PENDING)
        if (isUnknown) amber(t("mobile.payment.unknown"))
        if (app.lostPayment == card.token) amber(t("mobile.payment.notArrived"))
        if (card.changed) amber(t("assistant.payment.changed"))
        if (repeated != null) {
            amber(t("assistant.payment.repeated", "time" to timeText(repeated.at), "name" to repeated.recordedBy))
        }
        if (card.excess != null) {
            amber {
                plain(t("visitCloseout.pay.over", "extra" to card.excess))
                val tick = {
                    choice.advance = !choice.advance
                    again()
                }
                row("advance", gap = 8) {
                    val color = if (choice.advance) BRAND_END else 0
                    box(look = Look(color, 3f, if (choice.advance) BRAND_END else colors.foreground, 2f)) {
                        if (choice.advance) icon(Icons.CHECK, 16, ON_BRAND).at(gravity = Gravity.CENTER)
                    }.at(20, 20)
                    text(t("visitCloseout.pay.advance"), weight = 500, height = 1.7f).at(weight = 1f)
                }.apply { minimumHeight = dp(48) }.tap(android.widget.CheckBox::class.java, choice.advance, if (can) tick else null)
                if (!choice.advance) muted(t("visitCloseout.pay.advanceRequired"))
            }
        }
        if (choice.isChoosing || method == null) methodChoice(choice, can) else chosenMethod(choice, method, can)
        facts(
            t("payments.fields.paidOn") to t("dateField.today"),
            t(if (card.debt.credit) "visitCloseout.bill.creditBefore" else "visitCloseout.bill.debtBefore") to card.debt.amount,
            t(if (card.remainder.credit) "visitCloseout.bill.credit" else "visitCloseout.bill.remaining") to card.remainder.amount,
        )
        muted(t("mobile.payment.connectedComputer"))
        if (app.chat.busy) return@frame onComputer()
        val isReady = can && method != null && (card.excess == null || choice.advance)
        answers(
            t(if (repeated == null || isUnknown) "assistant.payment.record" else "assistant.payment.recordAnyway"),
            if (isReady) ({ app.pay(card.token, method, choice.advance) }) else null,
            // Recording the same amount again is allowed but never the prominent choice.
            if (repeated == null) ButtonLook.FILLED else ButtonLook.OUTLINED,
            t("assistant.cards.confirm.dismiss"),
            if (can) ({ app.decide(card.token, confirm = false) }) else null,
        )
        if (method == null) note(t("assistant.payment.methodMissing"))
    }
}

/** What the card was made from is the same, but not what was chosen in it. */
private fun Ui.again() {
    var view: View? = group
    while (view != null) {
        (view.tag as? Memory)?.made = null
        view = view.parent as? View
    }
    rebuild()
}

private fun Ui.chosenMethod(choice: PaymentChoice, method: String, can: Boolean) = row("method", gap = 8) {
    muted(t("payments.fields.method"))
    text(methodText(method), weight = 500, height = 1.7f).at(weight = 1f)
    val change = {
        choice.isChoosing = true
        again()
    }
    button(t("mobile.payment.changeMethod"), if (can) change else null, ButtonLook.PLAIN)
}

private fun Ui.methodChoice(choice: PaymentChoice, can: Boolean) = column("methods", gap = 6) {
    muted(t("payments.fields.method"))
    for (pair in methods.chunked(2)) {
        row(gap = 6) {
            for (method in pair) {
                val isChosen = choice.method == method
                val look = Look(
                    if (isChosen) faded(colors.primary, 0.1f) else 0,
                    RADIUS,
                    if (isChosen) colors.primary else faded(colors.foreground, 0.24f),
                    if (isChosen) 1.5f else 1f,
                    touch = faded(colors.foreground, 0.12f),
                )
                val choose = {
                    choice.method = method
                    again()
                }
                val color = if (can) colors.foreground else faded(colors.foreground, 0.38f)
                row(method, gap = 8, pad = Pad(10, 6), look = look) {
                    icon(if (isChosen) Icons.RADIO_ON else Icons.RADIO_OFF, 18, color)
                    text(methodText(method), 14, 500, 1.5f, color).at(weight = 1f)
                }.apply { minimumHeight = dp(48) }
                    .tap(android.widget.RadioButton::class.java, isChosen, if (can) choose else null)
                    .at(weight = 1f, height = FILL)
            }
        }
    }
}

/**
 * The amount in figures, in words and in the other unit: a wrong number of zeros shows in the words, a mixed-up unit in the last
 * line (FR-103).
 */
private fun Ui.amountLines(amount: AmountText, size: Int = 24, struck: Boolean = false, color: Int) {
    text(amount.main, size, 700, 1.5f, color, struck = struck)
    text(amount.words, 15, 600, 1.6f, color)
    if (amount.other != null) text(t("assistant.payment.equals", "amount" to amount.other), 13, height = 1.6f, color = color)
}

private fun Ui.amount(amount: AmountText, look: Edge, label: String? = null, struck: Boolean = false) {
    val isOff = look == Edge.OFF
    val back = if (isOff) colors.muted else faded(if (look == Edge.DONE) EMERALD else colors.primary, 0.1f)
    column("amount", pad = Pad(12, 8), look = Look(back, 10f)) {
        if (label != null) muted(label)
        amountLines(amount, struck = struck, color = if (isOff) colors.mutedForeground else colors.foreground)
    }
}

/** Short labels with their values, as many beside each other as fit. */
private fun Ui.facts(vararg rows: Pair<String, String>) = flow(22, 4) {
    for ((label, value) in rows) {
        column(label) {
            muted(label).at(WRAP)
            text(value, weight = 500, height = 1.7f).at(WRAP)
        }
    }
}
