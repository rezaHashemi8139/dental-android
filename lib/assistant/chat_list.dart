import '../bridge/assistant_models.dart';

/// The colleague's conversations as far as they are read (FR-32); held only while the list is on screen.
class ChatList {
  const ChatList({this.items = const [], this.more = false, this.loading = false, this.failed = false});

  static const empty = ChatList();

  final List<ListedConversation> items;

  /// There are older ones.
  final bool more;

  /// A page is being read: the first one while [items] is empty.
  final bool loading;

  /// The last page could not be read.
  final bool failed;

  ChatList get asLoading => ChatList(items: items, more: more, loading: true);

  ChatList get asFailed => ChatList(items: items, more: more, failed: true);

  /// With the page after the last row. One written to since then moved to the top and is listed already.
  ChatList withNext(ConversationPage page) {
    final known = {for (final item in items) item.id};
    return ChatList(
      items: [
        ...items,
        for (final item in page.items)
          if (!known.contains(item.id)) item,
      ],
      more: page.more,
    );
  }

  ChatList without(String id) => ChatList(
    items: [
      for (final item in items)
        if (item.id != id) item,
    ],
    more: more,
    loading: loading,
    failed: failed,
  );
}
