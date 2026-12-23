import 'package:dental_mobile/assistant/chat_state.dart';
import 'package:dental_mobile/bridge/assistant_models.dart';
import 'package:flutter_test/flutter_test.dart';

const _patient = PatientView(id: 'p', firstName: 'Test', lastName: 'Patient');
final _slot = SlotView(at: DateTime(2026, 12, 24, 10));
const _confirm = ConfirmCard(token: 't', action: CardAction.create, patient: _patient);
final _done = DoneCard(
  action: CardAction.create,
  patient: _patient,
  slot: _slot,
  undoToken: 'u',
  undoUntil: DateTime(2026, 12, 23, 12),
);

ChatState _after(List<AssistantEvent> events) =>
    events.fold(ChatState.empty, (state, event) => state.apply(event, at: DateTime(2026)));

void main() {
  test('a result takes the place of the confirmation of the same call', () {
    final state = _after([
      const SentEvent('book'),
      const CardEvent('c1', _confirm),
      const TextEvent('ready'),
      CardEvent('c1', _done),
    ]);
    expect(state.items, hasLength(3));
    expect((state.items[1] as CardLine).card, same(_done));
  });

  test('cards of other calls, and of an undo, are added', () {
    final state = _after([
      const CardEvent('c1', _confirm),
      const CardEvent('c2', _confirm),
      const CardEvent(undoCallId, CancelledCard(CardAction.undo)),
      const CardEvent(undoCallId, CancelledCard(CardAction.undo)),
    ]);
    expect(state.items, hasLength(4));
  });

  test('a spent undo takes the button off its card only', () {
    final state = _after([CardEvent('c1', _done), const CardEvent('c2', _confirm)]).spendUndo('u');
    expect(((state.items[0] as CardLine).card as DoneCard).undoToken, isNull);
    expect((state.items[1] as CardLine).card, same(_confirm));
    expect(_after([CardEvent('c1', _done)]).spendUndo('other').items.first, isA<CardLine>());
  });

  test('the running tool shows until a text, a notice or the end of the turn', () {
    final running = _after([const WorkingEvent('check_time')]);
    expect(running.working, 'check_time');
    expect(running.apply(const TextEvent('done')).working, isNull);
    expect(running.apply(const NoticeEvent('assistant.status.stopped')).working, isNull);
    expect(running.idle().working, isNull);
    expect(running.idle().items, running.items);
  });

  test('only the latest line offers a retry', () {
    final failed = _after([const NoticeEvent('assistant.reasons.unreachable', retry: true)]);
    expect(failed.retryOffered, isTrue);
    expect(failed.apply(const SentEvent('again')).retryOffered, isFalse);
    expect(_after([const NoticeEvent('assistant.status.stopped')]).retryOffered, isFalse);
  });

  test('a stored conversation shows its texts and what became of its cards', () {
    final state = ChatState.fromHistory([
      HistoryText(fromColleague: true, text: 'book', at: DateTime(2026)),
      const HistoryCard(tool: 'create_appointment', outcome: 'succeeded'),
      const HistoryText(fromColleague: false, text: 'done'),
    ]);
    expect(state.items.map((item) => item.runtimeType), [UserLine, PastCardLine, AssistantLine]);
    expect(state.apply(const TextEvent('more')).items.map((item) => item.id).toSet(), hasLength(4));
  });

  test('an ended conversation stays ended', () {
    expect(_after([const ConversationEndedEvent(), const TextEvent('late')]).ended, isTrue);
  });
}
