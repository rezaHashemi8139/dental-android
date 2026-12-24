// The JSON of the Rust client (rust/src/client.rs, session.rs and the shared crate's to_phone.rs) as the app's models.
// A shape that does not fit throws; the caller turns that into a general failure.
import 'assistant_models.dart';
import 'bridge_client.dart';

typedef Json = Map<String, dynamic>;

Discovery discoveryFrom(Json json) => switch (DiscoveryStatus.values.byName(json['status'])) {
  DiscoveryStatus.otherVersion => Discovery.otherVersion(_otherVersion(json)!),
  final status => Discovery(status, [
    for (final Json computer in json['computers'])
      Computer(id: computer['id'], fullName: computer['fullName'], hostname: computer['hostname']),
  ]),
};

Refused refusedFrom(Json json) => Refused(
  RefusalReason.values.byName(json['reason']),
  lockMinutes: json['lockMinutes'],
  otherVersion: _otherVersion(json),
);

OtherVersion? _otherVersion(Json json) => switch (json['otherVersion']) {
  final String side => OtherVersion.values.byName(side),
  _ => null,
};

/// A locale key with its values, which may be numbers.
BridgeFailure failureFrom(Json json) =>
    BridgeFailure(json['key'], {for (final MapEntry(:key, :value) in (json['params'] as Json).entries) key: '$value'});

MediaAccess mediaFrom(Json json) => MediaAccess(photos: json['photos'], voice: json['voice']);

HistoryItem historyFrom(Json json) => switch (json['kind']) {
  'card' => HistoryCard(tool: json['tool'], outcome: json['outcome']),
  final kind => HistoryText(
    fromColleague: kind == 'user',
    text: json['text'],
    at: _time(json['createdAt']),
    photos: json['images'],
  ),
};

HistoryPart partFrom(Json json) => HistoryPart(
  messages: [for (final Json message in json['messages']) historyFrom(message)],
  from: json['from'],
  more: json['more'],
);

ConversationView? conversationFrom(Json? json, {required bool mayCreatePatients}) => json == null
    ? null
    : ConversationView(
        id: json['id'],
        state: ConversationState.values.byName(json['state']),
        part: partFrom(json),
        live: [for (final Json event in json['live']) eventFrom(event, mayCreatePatients: mayCreatePatients)],
      );

ConversationPage pageFrom(Json json) => ConversationPage([
  for (final Json item in json['items'])
    ListedConversation(id: item['id'], title: item['title'], updatedAt: _time(item['updatedAt'])),
], more: json['more']);

AssistantEvent eventFrom(Json json, {required bool mayCreatePatients}) => switch (json['kind']) {
  'sent' => SentEvent(json['text'], photos: json['photos']),
  'working' => WorkingEvent(json['tool']),
  'card' => CardEvent(json['callId'], _card(json['card'], mayCreatePatients)),
  'text' => TextEvent(json['text']),
  'notice' => NoticeEvent(json['key'], retry: json['retry']),
  'ended' => const ConversationEndedEvent(),
  'unknown' => const UnknownEvent(),
  _ => throw const FormatException('unknown event'),
};

AssistantCard _card(Json json, bool mayCreatePatients) => switch (json['type']) {
  'patient' => PatientCard(
    patient: _patient(json['patient']),
    alerts: [
      for (final Json alert in json['alerts']) MedicalAlertView(severity: alert['severity'], title: alert['title']),
    ],
  ),
  'appointments' => AppointmentsCard(
    rows: [
      for (final Json row in json['rows'])
        AppointmentView(id: row['id'], patient: _patient(row['patient']), slot: _slot(row['slot'])),
    ],
    tooMany: json['tooMany'],
  ),
  'notFound' => NotFoundCard(
    firstName: json['firstName'],
    lastName: json['lastName'],
    mayCreatePatients: mayCreatePatients,
  ),
  'tooMany' => const TooManyCard(),
  'chooser' => ChooserCard(
    rows: [
      for (final Json row in json['rows'])
        ChooserRow(
          token: row['token'],
          patient: _patient(row['patient']),
          booking: _maybe(row['booking'], _slot),
          warnings: _strings(row['warnings']),
        ),
    ],
    noneToken: json['noneToken'],
  ),
  'confirm' => ConfirmCard(
    token: json['token'],
    action: _action(json),
    patient: _patient(json['patient']),
    current: _maybe(json['current'], _slot),
    proposed: _maybe(json['proposed'], _slot),
    reasons: _strings(json['reasons']),
    clash: _maybe(json['clash'], _clash),
    // The only time in seconds.
    lastSyncedAt: _maybe(json['lastSyncedAt'], (int seconds) => _time(seconds * 1000)),
    changed: json['changed'],
  ),
  'done' => DoneCard(
    action: _action(json),
    patient: _patient(json['patient']),
    slot: _slot(json['slot']),
    undoToken: json['undoToken'],
    undoUntil: _maybe(json['undoUntil'], _time),
    automatic: json['automatic'],
    already: json['already'],
  ),
  'cancelled' => CancelledCard(_action(json)),
  'denied' => DeniedCard(json['permission']),
  'failed' => FailedCard(json['key']),
  'dateChoice' => DateChoiceCard([for (final day in _strings(json['options'])) DateTime.parse(day)]),
  'timeChoice' => TimeChoiceCard(_strings(json['options'])),
  'payment' => _payment(json, _patient(json['patient'])),
  'unknown' => const UnknownCard(),
  _ => throw const FormatException('unknown card'),
};

PaymentCard _payment(Json json, PatientView patient) => switch (json['step']) {
  'amount' => PaymentAmountCard(
    patient,
    options: [for (final Json option in json['options']) (token: option['token'], amount: _amount(option['amount']))],
    noneToken: json['noneToken'],
  ),
  'confirm' => PaymentConfirmCard(
    patient,
    token: json['token'],
    amount: _amount(json['amount']),
    debt: _balance(json['debt']),
    remainder: _balance(json['remainder']),
    method: json['method'],
    excess: json['excess'],
    repeated: _maybe(json['repeated'], (Json it) => (at: _time(it['at']), recordedBy: it['recordedBy'])),
    changed: json['changed'],
  ),
  'form' => PaymentFormCard(
    patient,
    PaymentFormReason.values.byName(json['reason']),
    amount: _maybe(json['amount'], _amount),
  ),
  'recorded' => PaymentRecordedCard(
    patient,
    amount: _amount(json['amount']),
    method: json['method'],
    paidAt: _time(json['paidAt']),
    undoToken: json['undoToken'],
    undoUntil: _maybe(json['undoUntil'], _time),
  ),
  'undone' => PaymentClosedCard(patient, _amount(json['amount']), undone: true),
  'cancelled' => PaymentClosedCard(patient, _amount(json['amount']), undone: false),
  _ => throw const FormatException('unknown payment card'),
};

AmountText _amount(Json json) => AmountText(main: json['main'], words: json['words'], other: json['other']);

BalanceText _balance(Json json) => (amount: json['amount'], credit: json['credit']);

CardAction _action(Json json) => CardAction.values.byName(json['action']);

PatientView _patient(Json json) => PatientView(
  id: json['id'],
  firstName: json['firstName'],
  lastName: json['lastName'],
  fatherName: json['fatherName'],
  fileNumber: json['fileNumber'],
  maskedPhone: json['maskedPhone'],
  nextAppointment: _maybe(json['nextAppointment'], _time),
);

SlotView _slot(Json json) => SlotView(at: _time(json['at']), doctorName: json['doctorName']);

ClashView _clash(Json json) => switch (json['kind']) {
  'doctor' => DoctorClash(
    _slot(json['slot']),
    patientName: json['patientName'],
    fileNumber: json['fileNumber'],
    taken: [for (final int at in json['taken']) _time(at)],
  ),
  'patient' => PatientClash(_slot(json['slot'])),
  _ => throw const FormatException('unknown clash'),
};

DateTime _time(int millis) => DateTime.fromMillisecondsSinceEpoch(millis);

List<String> _strings(List<dynamic> values) => values.cast<String>();

T? _maybe<S, T>(dynamic value, T Function(S value) read) => value == null ? null : read(value as S);
