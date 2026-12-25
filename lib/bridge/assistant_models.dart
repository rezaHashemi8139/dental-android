// The assistant's events and cards as the desktop's Rust core builds them (dental-desktop
// src-tauri/src/assistant.rs `Event`, mirrored by src/lib/assistant-chat.ts). The phone only shows them;
// a card button sends back its token. Texts are keys into the locale (lib/l10n), never finished text,
// except what the colleague typed and the assistant's own reply.

class PatientView {
  const PatientView({
    required this.id,
    required this.firstName,
    required this.lastName,
    this.fatherName = '',
    this.fileNumber,
    this.maskedPhone = '',
    this.nextAppointment,
  });

  final String id;
  final String firstName;
  final String lastName;
  final String fatherName;
  final int? fileNumber;

  /// "…1234", or "".
  final String maskedPhone;
  final DateTime? nextAppointment;

  String get fullName => '$firstName $lastName'.trim();
}

class SlotView {
  const SlotView({required this.at, this.doctorName = ''});

  final DateTime at;

  /// Empty when the appointment has no doctor.
  final String doctorName;
}

class AppointmentView {
  const AppointmentView({required this.id, required this.patient, required this.slot});

  final String id;
  final PatientView patient;
  final SlotView slot;
}

/// A medical alert on a patient card (desktop N-2): critical and warning only.
class MedicalAlertView {
  const MedicalAlertView({required this.severity, required this.title});

  /// `critical` or `warning`: a key under `patients.alerts.severities`.
  final String severity;
  final String title;
}

sealed class ClashView {
  const ClashView(this.slot);

  final SlotView slot;
}

class DoctorClash extends ClashView {
  const DoctorClash(super.slot, {required this.patientName, this.fileNumber, this.taken = const []});

  final String patientName;
  final int? fileNumber;

  /// Every time the doctor is booked that day, earliest first.
  final List<DateTime> taken;
}

class PatientClash extends ClashView {
  const PatientClash(super.slot);
}

/// What a chooser asks. The names are the desktop's.
enum ChooserAsks {
  /// Several patients have the name.
  whichPatient,

  /// Nobody has the name as written: did the colleague mean one of these?
  meantPatient,
  meantDoctor,
}

class ChooserRow {
  const ChooserRow({required this.token, required this.patient, this.booking, this.warnings = const []});

  final String token;

  /// For [ChooserAsks.meantDoctor] the doctor, with a name alone.
  final PatientView patient;

  /// With a booking request, choosing the row books in one tap (desktop T6).
  final SlotView? booking;

  /// Keys under `assistant.reasons`.
  final List<String> warnings;
}

enum CardAction { create, move, cancel, undo }

sealed class AssistantCard {
  const AssistantCard();
}

class PatientCard extends AssistantCard {
  const PatientCard({required this.patient, this.alerts = const []});

  final PatientView patient;
  final List<MedicalAlertView> alerts;
}

class AppointmentsCard extends AssistantCard {
  const AppointmentsCard({required this.rows, this.tooMany = false});

  final List<AppointmentView> rows;
  final bool tooMany;
}

class NotFoundCard extends AssistantCard {
  const NotFoundCard({this.firstName = '', this.lastName = '', this.mayCreatePatients = false});

  final String firstName;
  final String lastName;

  /// The colleague has `patients.create`: the card says where to register the patient (FR-28). The computer
  /// does not send it with the card: the bridge fills it from `connected.canCreatePatients`.
  final bool mayCreatePatients;
}

class TooManyCard extends AssistantCard {
  const TooManyCard();
}

class ChooserCard extends AssistantCard {
  const ChooserCard({
    required this.rows,
    required this.noneToken,
    this.asks = ChooserAsks.whichPatient,
    this.answered = false,
  });

  final ChooserAsks asks;

  /// Its buttons are void. The computer sends no card for a pick that books nothing: what follows it shows it.
  final bool answered;

  ChooserCard asAnswered() => ChooserCard(rows: rows, noneToken: noneToken, asks: asks, answered: true);
  final List<ChooserRow> rows;
  final String noneToken;
}

class ConfirmCard extends AssistantCard {
  const ConfirmCard({
    required this.token,
    required this.action,
    required this.patient,
    this.current,
    this.proposed,
    this.reasons = const [],
    this.clash,
    this.lastSyncedAt,
    this.changed = false,
  });

  final String token;
  final CardAction action;
  final PatientView patient;
  final SlotView? current;
  final SlotView? proposed;

  /// Keys under `assistant.reasons`.
  final List<String> reasons;
  final ClashView? clash;

  /// Set when the other computers could not be checked: the last sync, or the epoch when never synced.
  final DateTime? lastSyncedAt;
  final bool changed;
}

class DoneCard extends AssistantCard {
  const DoneCard({
    required this.action,
    required this.patient,
    required this.slot,
    this.undoToken,
    this.undoUntil,
    this.automatic = false,
    this.already = false,
  });

  final CardAction action;
  final PatientView patient;
  final SlotView slot;
  final String? undoToken;
  final DateTime? undoUntil;
  final bool automatic;
  final bool already;

  DoneCard withoutUndo() =>
      DoneCard(action: action, patient: patient, slot: slot, automatic: automatic, already: already);
}

class CancelledCard extends AssistantCard {
  const CancelledCard(this.action);

  final CardAction action;
}

class DeniedCard extends AssistantCard {
  const DeniedCard(this.permission);

  /// A permission key, shown through `roles.permissions.<key>`.
  final String permission;
}

class FailedCard extends AssistantCard {
  const FailedCard(this.key);

  final String key;
}

/// A card of a newer computer, which this app cannot show (FR-38).
class UnknownCard extends AssistantCard {
  const UnknownCard();
}

/// A payment (spec-payment-doctor.md FR-116 to FR-119). Every amount is text the computer made: the phone computes none.
sealed class PaymentCard extends AssistantCard {
  const PaymentCard(this.patient);

  final PatientView patient;
}

class AmountText {
  const AmountText({required this.main, required this.words, this.other});

  /// The figure with its unit, in the computer's currency.
  final String main;
  final String words;

  /// In the other of toman and rial.
  final String? other;
}

/// What a patient owes, or has as a [credit].
typedef BalanceText = ({String amount, bool credit});

/// «کدام مبلغ؟»
class PaymentAmountCard extends PaymentCard {
  const PaymentAmountCard(super.patient, {required this.options, required this.noneToken});

  final List<({String token, AmountText amount})> options;
  final String noneToken;
}

class PaymentConfirmCard extends PaymentCard {
  const PaymentConfirmCard(
    super.patient, {
    required this.token,
    required this.amount,
    required this.debt,
    required this.remainder,
    this.method,
    this.excess,
    this.repeated,
    this.changed = false,
  });

  final String token;
  final AmountText amount;
  final BalanceText debt;
  final BalanceText remainder;

  /// A key under `payments.methods`, when the colleague said one.
  final String? method;

  /// The part above the debt: recorded only with the tick.
  final String? excess;

  /// The same amount, recorded today already.
  final ({DateTime at, String recordedBy})? repeated;

  /// The patient's account changed since the card before this one.
  final bool changed;
}

/// Why a payment is recorded on the computer only; [amount]: none of the offered amounts was right.
enum PaymentFormReason { refund, discount, otherDay, photo, amount }

class PaymentFormCard extends PaymentCard {
  const PaymentFormCard(super.patient, this.reason, {this.amount});

  final PaymentFormReason reason;
  final AmountText? amount;
}

class PaymentRecordedCard extends PaymentCard {
  const PaymentRecordedCard(
    super.patient, {
    required this.amount,
    required this.method,
    required this.paidAt,
    this.undoToken,
    this.undoUntil,
  });

  final AmountText amount;
  final String method;
  final DateTime paidAt;
  final String? undoToken;
  final DateTime? undoUntil;

  PaymentRecordedCard withoutUndo() => PaymentRecordedCard(patient, amount: amount, method: method, paidAt: paidAt);
}

/// Taken back, or not recorded at all.
class PaymentClosedCard extends PaymentCard {
  const PaymentClosedCard(super.patient, this.amount, {required this.undone});

  final AmountText amount;
  final bool undone;
}

class DateChoiceCard extends AssistantCard {
  const DateChoiceCard(this.options);

  final List<DateTime> options;
}

class TimeChoiceCard extends AssistantCard {
  const TimeChoiceCard(this.options);

  /// "HH:MM".
  final List<String> options;
}

sealed class AssistantEvent {
  const AssistantEvent();
}

class SentEvent extends AssistantEvent {
  const SentEvent(this.text, {this.photos = 0});

  final String text;
  final int photos;
}

class WorkingEvent extends AssistantEvent {
  const WorkingEvent(this.tool);

  final String tool;
}

/// The call id of the card an undo produces; it never replaces an earlier card.
const undoCallId = 'undo';

class CardEvent extends AssistantEvent {
  const CardEvent(this.callId, this.card);

  /// A later card of the same call replaces the earlier one (a confirmation becoming done).
  final String callId;
  final AssistantCard card;
}

class TextEvent extends AssistantEvent {
  const TextEvent(this.text);

  final String text;
}

class NoticeEvent extends AssistantEvent {
  const NoticeEvent(this.key, {this.retry = false});

  final String key;

  /// The turn can be tried again: a retry button shows while this is the last line.
  final bool retry;
}

/// Something else a newer computer shows. The answer of the assistant comes without it.
class UnknownEvent extends AssistantEvent {
  const UnknownEvent();
}

/// The conversation expired (desktop FR-16).
class ConversationEndedEvent extends AssistantEvent {
  const ConversationEndedEvent();
}

/// One line of a stored conversation (FR-22): texts, and each past card as its tool and outcome.
sealed class HistoryItem {
  const HistoryItem();
}

class HistoryText extends HistoryItem {
  const HistoryText({required this.fromColleague, required this.text, this.at, this.photos = 0});

  final bool fromColleague;
  final String text;

  /// When the computer stored it.
  final DateTime? at;

  /// How many photos came with it: no history keeps the photos themselves.
  final int photos;
}

/// [outcome] is a key under `assistant.log.outcomes`, such as `expired` for a card nobody answered in time.
class HistoryCard extends HistoryItem {
  const HistoryCard({required this.tool, required this.outcome});

  final String tool;
  final String outcome;
}

/// Some stored messages of a conversation, in order.
class HistoryPart {
  const HistoryPart({this.messages = const [], this.from = 1, this.more = false});

  final List<HistoryItem> messages;

  /// The number of the first one: the way to ask for those before it.
  final int from;

  /// There are earlier ones.
  final bool more;
}

/// What the phone may do in a conversation (FR-33).
enum ConversationState {
  open,

  /// It takes no more messages (desktop FR-16).
  ended,

  /// A turn runs or a card waits on the computer: read-only until the computer sends the conversation again.
  busy,

  /// It is no longer on the computer.
  gone,
}

/// A conversation as the computer sends it to be shown.
class ConversationView {
  const ConversationView({
    required this.id,
    this.state = ConversationState.open,
    this.part = const HistoryPart(),
    this.live = const [],
  });

  final String id;
  final ConversationState state;

  /// Its newest stored messages.
  final HistoryPart part;

  /// What the turns after them showed, as it is now: steps, a waiting card, an Undo that still works.
  final List<AssistantEvent> live;
}

/// A row of the colleague's conversations (FR-32).
class ListedConversation {
  const ListedConversation({required this.id, required this.title, required this.updatedAt});

  final String id;

  /// The start of its first message; empty when that had no text.
  final String title;
  final DateTime updatedAt;
}

class ConversationPage {
  const ConversationPage(this.items, {this.more = false});

  final List<ListedConversation> items;

  /// There are older ones.
  final bool more;
}

/// Something to ask in an empty conversation, chosen by the computer from what this colleague may see there. The phone makes
/// the sentence of it, unless the assistant wrote one.
sealed class Suggestion {
  const Suggestion();
}

/// A sentence the assistant wrote, for this colleague and day.
class TextSuggestion extends Suggestion {
  const TextSuggestion(this.text);

  final String text;
}

/// The appointments of today or tomorrow, when there are any; of [doctor] alone if named.
class DaySuggestion extends Suggestion {
  const DaySuggestion({this.tomorrow = false, this.doctor});

  final bool tomorrow;
  final String? doctor;
}

/// [patient] has an appointment ahead.
class NextAppointmentSuggestion extends Suggestion {
  const NextAppointmentSuggestion(this.patient);

  final String patient;
}

/// [patient] has none.
class BookSuggestion extends Suggestion {
  const BookSuggestion(this.patient, {this.doctor});

  final String patient;
  final String? doctor;
}
