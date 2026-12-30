// What the computer sends (to_phone.rs of the desktop's crate `phone-protocol`) as the app's models. A shape that does not fit
// throws; the session then drops the link and reads the conversation again.
package ir.dental.mobile.bridge

import ir.dental.mobile.link.Json
import ir.dental.mobile.link.LinkRefused
import java.time.LocalDate

/** The one of [values] that the computer calls [name], such as `otherDay` for OTHER_DAY. */
private fun <E : Enum<E>> named(values: List<E>, name: String?): E? =
    values.find { it.name.replace("_", "").equals(name, ignoreCase = true) }

private fun <E : Enum<E>> known(values: List<E>, name: String): E = named(values, name) ?: throw LinkRefused("unknown $name")

/** A locale key with its values, which may be numbers. */
fun failureFrom(json: Json): BridgeFailure {
    val params = json.jsonOrNull("params")
    val key = json.text("key")
    // The computer's own words are about "this" app, which would be the phone's here.
    if (key == "update.errors.required") return BridgeFailure("mobile.errors.updateComputer")
    return BridgeFailure(key, params?.keys.orEmpty().associateWith { params!![it].toString() })
}

fun mediaFrom(json: Json) = MediaAccess(
    photos = json.int("photos"),
    voice = json.flag("voice"),
    speech = json.jsonOrNull("speechModel")?.let { speech ->
        SpeechModel(
            installed = speech.flag("installed"),
            offer = speech.jsonOrNull("offer")?.let { SpeechOffer(it.text("version"), it.long("size")) },
            downloading = speech.intOrNull("downloading"),
        )
    },
)

private fun historyFrom(json: Json): HistoryItem = when (json["kind"]) {
    "card" -> HistoryCard(tool = json.text("tool"), outcome = json.text("outcome"))
    else -> HistoryText(
        fromColleague = json["kind"] == "user",
        text = json.text("text"),
        at = json.long("createdAt"),
        photos = json.int("images"),
    )
}

fun partFrom(json: Json) =
    HistoryPart(messages = json.jsons("messages").map(::historyFrom), from = json.int("from"), more = json.flag("more"))

fun conversationFrom(json: Json, mayCreatePatients: Boolean) = ConversationView(
    id = json.text("id"),
    state = known(ConversationState.entries, json.text("state")),
    part = partFrom(json),
    live = json.jsons("live").map { eventFrom(it, mayCreatePatients) },
)

fun pageFrom(json: Json) = ConversationPage(
    json.jsons("items").map { ListedConversation(it.text("id"), title = it.text("title"), updatedAt = it.long("updatedAt")) },
    more = json.flag("more"),
)

private const val MAX_SUGGESTIONS = 4
private const val MAX_SENTENCE = 200

/** Without those this app does not know. */
fun suggestionsFrom(json: Json): List<Suggestion> = json.jsons("items").take(MAX_SUGGESTIONS).mapNotNull { item ->
    when (item["kind"]) {
        "today" -> DaySuggestion()
        "tomorrow" -> DaySuggestion(tomorrow = true)
        "doctorToday" -> DaySuggestion(doctor = item.text("doctor"))
        "nextAppointment" -> NextAppointmentSuggestion(item.text("patient"))
        "book" -> BookSuggestion(item.text("patient"), doctor = item.textOrNull("doctor"))
        "text" -> sentence(item.text("text"))
        else -> null
    }
}

/** One line, or nothing: the assistant wrote it. */
private fun sentence(text: String): TextSuggestion? =
    text.trim().replace(Regex("\\s+"), " ").takeIf { it.isNotEmpty() && it.length <= MAX_SENTENCE }?.let(::TextSuggestion)

fun eventFrom(json: Json, mayCreatePatients: Boolean): AssistantEvent = when (json.text("kind")) {
    "sent" -> SentEvent(json.text("text"), photos = json.intOrNull("images") ?: 0)
    "working" -> WorkingEvent(json.text("tool"))
    "card" -> CardEvent(json.text("callId"), card(json.json("card"), mayCreatePatients))
    "text" -> TextEvent(json.text("text"))
    "notice" -> NoticeEvent(json.text("key"), retry = json.flag("retry"))
    "ended" -> ConversationEndedEvent
    // Something a newer computer shows and this app does not know.
    else -> UnknownEvent
}

private fun card(json: Json, mayCreatePatients: Boolean): AssistantCard = when (json.text("type")) {
    "patient" -> PatientCard(
        patient(json),
        alerts = json.jsons("alerts").map { MedicalAlertView(severity = it.text("severity"), title = it.text("title")) },
    )
    "appointments" -> AppointmentsCard(
        json.jsons("rows").map { AppointmentView(patient(it), slot(it.json("slot"))) },
        tooMany = json.flag("tooMany"),
    )
    "notFound" -> NotFoundCard(json.text("firstName"), json.text("lastName"), mayCreatePatients)
    "tooMany" -> TooManyCard
    "chooser" -> ChooserCard(
        json.jsons("rows").map {
            ChooserRow(it.text("token"), patient(it), it.jsonOrNull("booking")?.let(::slot), it.texts("warnings"))
        },
        noneToken = json.text("noneToken"),
        // A computer from before "did you mean" does not say.
        asks = named(ChooserAsks.entries, json["asks"] as? String) ?: ChooserAsks.WHICH_PATIENT,
    )
    "confirm" -> ConfirmCard(
        token = json.text("token"),
        action = action(json),
        patient = patient(json),
        current = json.jsonOrNull("current")?.let(::slot),
        proposed = json.jsonOrNull("proposed")?.let(::slot),
        reasons = json.texts("reasons"),
        clash = json.jsonOrNull("clash")?.let(::clash),
        // The only time in seconds.
        lastSyncedAt = json.longOrNull("lastSyncedAt")?.let { it * 1000 },
        changed = json.flag("changed"),
    )
    "done" -> DoneCard(
        action = action(json),
        patient = patient(json),
        slot = slot(json.json("slot")),
        undoToken = json.textOrNull("undoToken"),
        undoUntil = json.longOrNull("undoUntil"),
        automatic = json.flag("automatic"),
        already = json.flag("already"),
    )
    "cancelled" -> CancelledCard(action(json))
    "denied" -> DeniedCard(json.text("permission"))
    "failed" -> FailedCard(json.text("key"))
    "dateChoice" -> DateChoiceCard(json.texts("options").map(LocalDate::parse))
    "timeChoice" -> TimeChoiceCard(json.texts("options"))
    "payment" -> payment(json, patient(json))
    // A card of a newer computer: the app sends the colleague there (FR-38).
    else -> UnknownCard
}

private fun payment(json: Json, patient: PatientView): PaymentCard = when (val step = json.text("step")) {
    "amount" -> PaymentAmountCard(
        patient,
        options = json.jsons("options").map { AmountOption(it.text("token"), amount(it.json("amount"))) },
        noneToken = json.text("noneToken"),
    )
    "confirm" -> PaymentConfirmCard(
        patient,
        token = json.text("token"),
        amount = amount(json.json("amount")),
        debt = balance(json.json("debt")),
        remainder = balance(json.json("remainder")),
        method = json.textOrNull("method"),
        excess = json.textOrNull("excess"),
        repeated = json.jsonOrNull("repeated")?.let { RepeatedPayment(it.long("at"), it.text("recordedBy")) },
        changed = json.flag("changed"),
    )
    "form" -> PaymentFormCard(
        patient,
        known(PaymentFormReason.entries, json.text("reason")),
        amount = json.jsonOrNull("amount")?.let(::amount),
    )
    "recorded" -> PaymentRecordedCard(
        patient,
        amount = amount(json.json("amount")),
        method = json.text("method"),
        paidAt = json.long("paidAt"),
        undoToken = json.textOrNull("undoToken"),
        undoUntil = json.longOrNull("undoUntil"),
    )
    "undone", "cancelled" -> PaymentClosedCard(patient, amount(json.json("amount")), undone = step == "undone")
    else -> throw LinkRefused("unknown payment card")
}

private fun amount(json: Json) = AmountText(json.text("main"), json.text("words"), json.textOrNull("other"))

private fun balance(json: Json) = BalanceText(json.text("amount"), json.flag("credit"))

private fun action(json: Json) = known(CardAction.entries, json.text("action"))

/** The `patient` of [parent]. */
private fun patient(parent: Json): PatientView = parent.json("patient").let {
    PatientView(
        id = it.text("id"),
        firstName = it.text("firstName"),
        lastName = it.text("lastName"),
        fatherName = it.text("fatherName"),
        fileNumber = it.longOrNull("fileNumber"),
        maskedPhone = it.text("maskedPhone"),
        nextAppointment = it.longOrNull("nextAppointment"),
    )
}

private fun slot(json: Json) = SlotView(json.long("at"), json.text("doctorName"))

private fun clash(json: Json): ClashView = when (json["kind"]) {
    "doctor" -> DoctorClash(
        slot(json.json("slot")),
        patientName = json.text("patientName"),
        fileNumber = json.longOrNull("fileNumber"),
        taken = json.longs("taken"),
    )
    "patient" -> PatientClash(slot(json.json("slot")))
    else -> throw LinkRefused("unknown clash")
}
