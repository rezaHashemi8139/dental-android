import '../bridge/assistant_models.dart';

/// The conversation as a list of lines, built from the bridge's events (port of the desktop's
/// src/lib/assistant-chat.ts). No I/O, so it is unit-tested.
sealed class ChatItem {
  const ChatItem(this.id);

  final int id;
}

class UserLine extends ChatItem {
  const UserLine(super.id, this.text, {this.at});

  final String text;
  final DateTime? at;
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
  const ChatState({this.items = const [], this.working, this.ended = false, this.nextId = 1});

  factory ChatState.fromHistory(List<HistoryItem> history) {
    var id = 0;
    final items = history.map<ChatItem>((item) {
      id++;
      return switch (item) {
        HistoryText(fromColleague: true, :final text, :final at) => UserLine(id, text, at: at),
        HistoryText(:final text) => AssistantLine(id, text),
        HistoryCard(:final tool, :final outcome) => PastCardLine(id, tool, outcome),
      };
    }).toList();
    return ChatState(items: items, nextId: id + 1);
  }

  static const empty = ChatState();

  final List<ChatItem> items;

  /// The tool being run while a turn runs.
  final String? working;
  final bool ended;
  final int nextId;

  bool get isEmpty => items.isEmpty;

  /// Only the latest line can offer a retry.
  bool get retryOffered => switch (items.lastOrNull) {
    NoticeLine(:final retry) => retry,
    _ => false,
  };

  ChatState _copy({List<ChatItem>? items, String? working, bool clearWorking = false, bool? ended}) => ChatState(
    items: items ?? this.items,
    working: clearWorking ? null : (working ?? this.working),
    ended: ended ?? this.ended,
    nextId: nextId + 1,
  );

  /// Applies one event that arrived at [at]: a card replaces the earlier card of the same call (a
  /// confirmation becoming done).
  ChatState apply(AssistantEvent event, {DateTime? at}) {
    final id = nextId;
    return switch (event) {
      SentEvent(:final text) => _copy(
        items: [
          ...items,
          UserLine(id, text, at: at),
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
      ConversationEndedEvent() => _copy(clearWorking: true, ended: true),
      CardEvent(:final callId, :final card) => _copy(items: _placeCard(id, callId, card)),
    };
  }

  List<ChatItem> _placeCard(int id, String callId, AssistantCard card) {
    final line = CardLine(id, callId, card);
    final earlier = callId == undoCallId ? -1 : items.indexWhere((i) => i is CardLine && i.callId == callId);
    if (earlier < 0) return [...items, line];
    return [for (var i = 0; i < items.length; i++) i == earlier ? line : items[i]];
  }

  /// After an undo went through, its card no longer offers Undo (the computer refuses a second one).
  ChatState spendUndo(String token) => ChatState(
    items: [
      for (final item in items)
        if (item is CardLine && item.card is DoneCard && (item.card as DoneCard).undoToken == token)
          CardLine(item.id, item.callId, (item.card as DoneCard).withoutUndo())
        else
          item,
    ],
    working: working,
    ended: ended,
    nextId: nextId,
  );

  /// The turn stopped or failed: no tool is running any more.
  ChatState idle() => ChatState(items: items, ended: ended, nextId: nextId);
}
