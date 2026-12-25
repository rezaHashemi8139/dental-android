import 'dart:typed_data';

import '../bridge/assistant_models.dart';

/// The conversation as a list of lines, built from the bridge's events (port of the desktop's
/// src/lib/assistant-chat.ts). No I/O, so it is unit-tested.
sealed class ChatItem {
  const ChatItem(this.id);

  final int id;
}

class UserLine extends ChatItem {
  const UserLine(super.id, this.text, {this.at, this.photos = 0, this.pictures = const []});

  final String text;
  final DateTime? at;

  /// How many photos came with it.
  final int photos;

  /// The photos themselves, while this conversation stays in memory. Empty in one read from the computer, which keeps
  /// only their number.
  final List<Uint8List> pictures;
}

class AssistantLine extends ChatItem {
  const AssistantLine(super.id, this.text);

  final String text;
}

class CardLine extends ChatItem {
  const CardLine(super.id, this.callId, this.card);

  final String callId;
  final AssistantCard card;
}

class NoticeLine extends ChatItem {
  const NoticeLine(super.id, this.key, {this.retry = false});

  final String key;
  final bool retry;
}

/// A tool the turn ran, kept as a step line.
class StepLine extends ChatItem {
  const StepLine(super.id, this.tool);

  final String tool;
}

/// A card of a stored conversation: its tool and outcome, not its details.
class PastCardLine extends ChatItem {
  const PastCardLine(super.id, this.tool, this.outcome);

  final String tool;
  final String outcome;
}

class ChatState {
  const ChatState({
    this.conversation,
    this.items = const [],
    this.from = 1,
    this.more = false,
    this.working,
    this.state = ConversationState.open,
    this.nextId = 1,
  });

  /// What the computer sent to be shown; null for an empty new conversation.
  factory ChatState.of(ConversationView? view) {
    if (view == null || view.state == ConversationState.gone) return empty;
    final stored = ChatState(conversation: view.id, state: view.state).withOlder(view.part);
    return view.live.fold(stored, (state, event) => state.apply(event));
  }

  static const empty = ChatState();

  /// Its id on the computer; null until something is written in it.
  final String? conversation;
  final List<ChatItem> items;

  /// The number of the first message in [items], and whether the computer has earlier ones.
  final int from;
  final bool more;

  /// The tool being run while a turn runs.
  final String? working;
  final ConversationState state;
  final int nextId;

  bool get isEmpty => items.isEmpty;
  bool get ended => state == ConversationState.ended;

  /// Only to read: its turn or card is on the computer.
  bool get busy => state == ConversationState.busy;

  /// A card waits for a button here, which is void once another conversation is opened.
  bool get cardWaits =>
      !busy &&
      items.any(
        (item) => switch (item) {
          CardLine(
            card: ConfirmCard() || ChooserCard(answered: false) || PaymentConfirmCard() || PaymentAmountCard(),
          ) =>
            true,
          _ => false,
        },
      );

  /// Only the latest line can offer a retry.
  bool get retryOffered => switch (items.lastOrNull) {
    NoticeLine(:final retry) => retry,
    _ => false,
  };

  ChatState _copy({
    List<ChatItem>? items,
    HistoryPart? older,
    String? working,
    bool clearWorking = false,
    ConversationState? state,
    int? nextId,
  }) => ChatState(
    conversation: conversation,
    items: items ?? this.items,
    from: older?.from ?? from,
    more: older?.more ?? more,
    working: clearWorking ? null : (working ?? this.working),
    state: state ?? this.state,
    nextId: nextId ?? this.nextId + 1,
  );

  /// With the stored messages before [items].
  ChatState withOlder(HistoryPart part) {
    var id = nextId;
    final older = [
      for (final item in part.messages)
        switch (item) {
          HistoryText(fromColleague: true, :final text, :final at, :final photos) => UserLine(
            id++,
            text,
            at: at,
            photos: photos,
          ),
          HistoryText(:final text) => AssistantLine(id++, text),
          HistoryCard(:final tool, :final outcome) => PastCardLine(id++, tool, outcome),
        },
    ];
    return _copy(items: [...older, ...items], older: part, nextId: id);
  }

  /// Applies one event that arrived at [at]: a card replaces the earlier card of the same call (a
  /// confirmation becoming done).
  ChatState apply(AssistantEvent event, {DateTime? at}) {
    final id = nextId;
    final items = _goesOn(event) ? _choosersAnswered() : this.items;
    return switch (event) {
      SentEvent(:final text, :final photos) => _copy(
        items: [
          ...items,
          UserLine(id, text, at: at, photos: photos),
        ],
      ),
      TextEvent(:final text) => _copy(items: [...items, AssistantLine(id, text)], clearWorking: true),
      WorkingEvent(:final tool) => _copy(items: [...items, StepLine(id, tool)], working: tool),
      NoticeEvent(:final key, :final retry) => _copy(
        items: [
          ...items,
          NoticeLine(id, key, retry: retry),
        ],
        clearWorking: true,
      ),
      ConversationEndedEvent() => _copy(clearWorking: true, state: ConversationState.ended),
      CardEvent(:final callId, :final card) => _copy(items: _placeCard(items, id, callId, card)),
      UnknownEvent() => this,
    };
  }

  /// Shows [pictures] in the message they were just sent with, the latest one of the colleague.
  ChatState withPictures(List<Uint8List> pictures) {
    final index = items.lastIndexWhere((item) => item is UserLine);
    if (pictures.isEmpty || index < 0) return this;
    final line = items[index] as UserLine;
    if (line.photos != pictures.length) return this;
    return _copy(
      items: [...items]..[index] = UserLine(line.id, line.text, at: line.at, photos: line.photos, pictures: pictures),
      nextId: nextId,
    );
  }

  /// The computer waits at a chooser, so whatever its turn says next means it was answered. An undo is no part of the turn.
  static bool _goesOn(AssistantEvent event) => switch (event) {
    SentEvent() || TextEvent() || WorkingEvent() || NoticeEvent() => true,
    CardEvent(:final callId) => callId != undoCallId,
    ConversationEndedEvent() || UnknownEvent() => false,
  };

  List<ChatItem> _choosersAnswered() => [
    for (final item in items)
      switch (item) {
        CardLine(:final id, :final callId, card: ChooserCard(answered: false) && final card) => CardLine(
          id,
          callId,
          card.asAnswered(),
        ),
        _ => item,
      },
  ];

  static List<ChatItem> _placeCard(List<ChatItem> items, int id, String callId, AssistantCard card) {
    final line = CardLine(id, callId, card);
    final earlier = callId == undoCallId ? -1 : items.indexWhere((i) => i is CardLine && i.callId == callId);
    if (earlier < 0) return [...items, line];
    return [for (var i = 0; i < items.length; i++) i == earlier ? line : items[i]];
  }

  /// After an undo went through, its card no longer offers Undo (the computer refuses a second one).
  ChatState spendUndo(String token) => _copy(
    items: [
      for (final item in items)
        switch (item) {
          CardLine(:final callId, card: DoneCard(:final undoToken) && final card) when undoToken == token => CardLine(
            item.id,
            callId,
            card.withoutUndo(),
          ),
          CardLine(:final callId, card: PaymentRecordedCard(:final undoToken) && final card) when undoToken == token =>
            CardLine(item.id, callId, card.withoutUndo()),
          _ => item,
        },
    ],
  );

  /// The turn stopped or failed: no tool is running any more.
  ChatState idle() => _copy(clearWorking: true);
}
