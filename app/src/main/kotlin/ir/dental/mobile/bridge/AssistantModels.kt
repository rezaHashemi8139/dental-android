// The assistant's events and cards as the desktop's Rust core builds them (dental-desktop src-tauri/src/assistant.rs `Event`,
// mirrored by src/lib/assistant-chat.ts). The phone only shows them; a card button sends back its token. Texts are keys into
// the locale, never finished text, except what the colleague typed and the assistant's own reply. Times are milliseconds of
// the epoch.
package ir.dental.mobile.bridge

import java.time.LocalDate

class PatientView(
    val id: String,
    val firstName: String,
    val lastName: String,
    val fatherName: String = "",
    val fileNumber: Long? = null,
    /** "…1234", or "". */
    val maskedPhone: String = "",
    val nextAppointment: Long? = null,
) {
    val fullName get() = "$firstName $lastName".trim()
}

/** [doctorName] is empty when the appointment has no doctor. */
class SlotView(val at: Long, val doctorName: String = "")

class AppointmentView(val patient: PatientView, val slot: SlotView)

/** A medical alert on a patient card (desktop N-2). [severity]: a key under `patients.alerts.severities`. */
class MedicalAlertView(val severity: String, val title: String)

sealed class ClashView(val slot: SlotView)

class DoctorClash(
    slot: SlotView,
    val patientName: String,
    val fileNumber: Long? = null,
    /** Every time the doctor is booked that day, earliest first. */
    val taken: List<Long> = emptyList(),
) : ClashView(slot)

class PatientClash(slot: SlotView) : ClashView(slot)

/** What a chooser asks. The names are the desktop's. */
enum class ChooserAsks {
    /** Several patients have the name. */
    WHICH_PATIENT,

    /** Nobody has the name as written: did the colleague mean one of these? */
    MEANT_PATIENT,
    MEANT_DOCTOR,
}

class ChooserRow(
    val token: String,
    /** For [ChooserAsks.MEANT_DOCTOR] the doctor, with a name alone. */
    val patient: PatientView,
    /** With a booking request, choosing the row books in one tap (desktop T6). */
    val booking: SlotView? = null,
    /** Keys under `assistant.reasons`. */
    val warnings: List<String> = emptyList(),
)

enum class CardAction {
    CREATE, MOVE, CANCEL, UNDO;

    /** As the computer and the text keys call it. */
    val key = name.lowercase()
}

sealed class AssistantCard

class PatientCard(val patient: PatientView, val alerts: List<MedicalAlertView> = emptyList()) : AssistantCard()

class AppointmentsCard(val rows: List<AppointmentView>, val tooMany: Boolean = false) : AssistantCard()

class NotFoundCard(
    val firstName: String = "",
    val lastName: String = "",
    /**
     * The colleague has `patients.create`: the card says where to register the patient (FR-28). The computer does not send it
     * with the card: the bridge fills it from `connected.canCreatePatients`.
     */
    val mayCreatePatients: Boolean = false,
) : AssistantCard()

object TooManyCard : AssistantCard()

class ChooserCard(
    val rows: List<ChooserRow>,
    val noneToken: String,
    val asks: ChooserAsks = ChooserAsks.WHICH_PATIENT,
    /** Its buttons are void. The computer sends no card for a pick that books nothing: what follows it shows it. */
    val answered: Boolean = false,
) : AssistantCard() {
    fun asAnswered() = ChooserCard(rows, noneToken, asks, answered = true)
}

class ConfirmCard(
    val token: String,
    val action: CardAction,
    val patient: PatientView,
    val current: SlotView? = null,
    val proposed: SlotView? = null,
    /** Keys under `assistant.reasons`. */
    val reasons: List<String> = emptyList(),
    val clash: ClashView? = null,
    /** Set when the other computers could not be checked: the last sync, or the epoch when never synced. */
    val lastSyncedAt: Long? = null,
    val changed: Boolean = false,
) : AssistantCard()

class DoneCard(
    val action: CardAction,
    val patient: PatientView,
    val slot: SlotView,
    val undoToken: String? = null,
    val undoUntil: Long? = null,
    val automatic: Boolean = false,
    val already: Boolean = false,
) : AssistantCard() {
    fun withoutUndo() = DoneCard(action, patient, slot, automatic = automatic, already = already)
}

class CancelledCard(val action: CardAction) : AssistantCard()

/** [permission]: a permission key, shown through `roles.permissions.<key>`. */
class DeniedCard(val permission: String) : AssistantCard()

class FailedCard(val key: String) : AssistantCard()

/** A card of a newer computer, which this app cannot show (FR-38). */
object UnknownCard : AssistantCard()

/** A payment (spec-payment-doctor.md FR-116 to FR-119). Every amount is text the computer made: the phone computes none. */
sealed class PaymentCard(val patient: PatientView) : AssistantCard()

class AmountText(
    /** The figure with its unit, in the computer's currency. */
    val main: String,
    val words: String,
    /** In the other of toman and rial. */
    val other: String? = null,
)

/** What a patient owes, or has as a [credit]. */
class BalanceText(val amount: String, val credit: Boolean)

class AmountOption(val token: String, val amount: AmountText)

/** «کدام مبلغ؟» */
class PaymentAmountCard(patient: PatientView, val options: List<AmountOption>, val noneToken: String) : PaymentCard(patient)

/** The same amount, recorded today already. */
class RepeatedPayment(val at: Long, val recordedBy: String)

class PaymentConfirmCard(
    patient: PatientView,
    val token: String,
    val amount: AmountText,
    val debt: BalanceText,
    val remainder: BalanceText,
    /** A key under `payments.methods`, when the colleague said one. */
    val method: String? = null,
    /** The part above the debt: recorded only with the tick. */
    val excess: String? = null,
    val repeated: RepeatedPayment? = null,
    /** The patient's account changed since the card before this one. */
    val changed: Boolean = false,
) : PaymentCard(patient)

/** Why a payment is recorded on the computer only; [AMOUNT]: none of the offered amounts was right. */
enum class PaymentFormReason { REFUND, DISCOUNT, OTHER_DAY, PHOTO, AMOUNT }

class PaymentFormCard(patient: PatientView, val reason: PaymentFormReason, val amount: AmountText? = null) : PaymentCard(patient)

class PaymentRecordedCard(
    patient: PatientView,
    val amount: AmountText,
    val method: String,
    val paidAt: Long,
    val undoToken: String? = null,
    val undoUntil: Long? = null,
) : PaymentCard(patient) {
    fun withoutUndo() = PaymentRecordedCard(patient, amount, method, paidAt)
}

/** Taken back, or not recorded at all. */
class PaymentClosedCard(patient: PatientView, val amount: AmountText, val undone: Boolean) : PaymentCard(patient)

class DateChoiceCard(val options: List<LocalDate>) : AssistantCard()

/** [options]: "HH:MM". */
class TimeChoiceCard(val options: List<String>) : AssistantCard()

sealed class AssistantEvent

class SentEvent(val text: String, val photos: Int = 0) : AssistantEvent()

class WorkingEvent(val tool: String) : AssistantEvent()

/** The call id of the card an undo produces; it never replaces an earlier card. */
const val UNDO_CALL_ID = "undo"

/** A later card of the same call replaces the earlier one (a confirmation becoming done). */
class CardEvent(val callId: String, val card: AssistantCard) : AssistantEvent()

class TextEvent(val text: String) : AssistantEvent()

/** [retry]: the turn can be tried again: a retry button shows while this is the last line. */
class NoticeEvent(val key: String, val retry: Boolean = false) : AssistantEvent()

/** Something else a newer computer shows. The answer of the assistant comes without it. */
object UnknownEvent : AssistantEvent()

/** The conversation expired (desktop FR-16). */
object ConversationEndedEvent : AssistantEvent()

/** One line of a stored conversation (FR-22): texts, and each past card as its tool and outcome. */
sealed class HistoryItem

class HistoryText(
    val fromColleague: Boolean,
    val text: String,
    /** When the computer stored it. */
    val at: Long? = null,
    /** How many photos came with it: no history keeps the photos themselves. */
    val photos: Int = 0,
) : HistoryItem()

/** [outcome] is a key under `assistant.log.outcomes`, such as `expired` for a card nobody answered in time. */
class HistoryCard(val tool: String, val outcome: String) : HistoryItem()

/** Some stored messages of a conversation, in order. */
class HistoryPart(
    val messages: List<HistoryItem> = emptyList(),
    /** The number of the first one: the way to ask for those before it. */
    val from: Int = 1,
    /** There are earlier ones. */
    val more: Boolean = false,
)

/** What the phone may do in a conversation (FR-33). */
enum class ConversationState {
    OPEN,

    /** It takes no more messages (desktop FR-16). */
    ENDED,

    /** A turn runs or a card waits on the computer: read-only until the computer sends the conversation again. */
    BUSY,

    /** It is no longer on the computer. */
    GONE,
}

/** A conversation as the computer sends it to be shown. */
class ConversationView(
    val id: String,
    val state: ConversationState = ConversationState.OPEN,
    /** Its newest stored messages. */
    val part: HistoryPart = HistoryPart(),
    /** What the turns after them showed, as it is now: steps, a waiting card, an Undo that still works. */
    val live: List<AssistantEvent> = emptyList(),
)

/** A row of the colleague's conversations (FR-32). [title]: the start of its first message; empty when that had no text. */
class ListedConversation(val id: String, val title: String, val updatedAt: Long)

/** [more]: there are older ones. */
class ConversationPage(val items: List<ListedConversation>, val more: Boolean = false)

/**
 * Something to ask in an empty conversation, chosen by the computer from what this colleague may see there. The phone makes the
 * sentence of it, unless the assistant wrote one.
 */
sealed class Suggestion

/** A sentence the assistant wrote, for this colleague and day. */
class TextSuggestion(val text: String) : Suggestion()

/** The appointments of today or tomorrow, when there are any; of [doctor] alone if named. */
class DaySuggestion(val tomorrow: Boolean = false, val doctor: String? = null) : Suggestion()

/** [patient] has an appointment ahead. */
class NextAppointmentSuggestion(val patient: String) : Suggestion()

/** [patient] has none. */
class BookSuggestion(val patient: String, val doctor: String? = null) : Suggestion()
