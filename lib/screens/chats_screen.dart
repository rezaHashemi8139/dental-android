import 'dart:async';

import 'package:material_ui/material_ui.dart';

import '../app_controller.dart';
import '../bridge/assistant_models.dart';
import '../format/date_text.dart';
import '../theme/app_theme.dart';
import '../widgets/common.dart';
import '../widgets/question.dart';

/// «گفت‌وگوهای من»: the colleague's own conversations on the computer (FR-32..FR-34).
class ChatsScreen extends StatelessWidget {
  const ChatsScreen({super.key, required this.controller});

  final AppController controller;

  @override
  Widget build(BuildContext context) {
    final l = context.l;
    final asking = controller.deleting != null || controller.leaving != null;
    final chats = controller.chats;
    final empty = chats.items.isEmpty;
    return Stack(
      children: [
        ExcludeFocus(
          excluding: asking,
          child: Scaffold(
            body: SafeArea(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  SubHeader(
                    title: l.mobileChatsTitle,
                    onBack: controller.closeChats,
                    action: empty && !chats.loading && !chats.failed ? null : _NewButton(controller: controller),
                  ),
                  if (_notice(context) case final notice?)
                    Padding(padding: const EdgeInsets.fromLTRB(12, 10, 12, 2), child: notice),
                  Expanded(
                    child: switch (chats) {
                      _ when !empty => _Rows(controller: controller),
                      _ when chats.failed => _Failed(controller: controller),
                      _ when chats.loading || controller.reconnecting => const _Skeleton(),
                      _ => _Empty(controller: controller),
                    },
                  ),
                ],
              ),
            ),
          ),
        ),
        if (controller.deleting case final chosen?) _DeleteQuestion(controller: controller, chosen: chosen),
        if (controller.leaving != null) LeaveQuestion(controller: controller),
      ],
    );
  }

  /// What happened to the last tap, or why no conversation can be opened now.
  Widget? _notice(BuildContext context) {
    final l = context.l;
    final stop = controller.running
        ? StopButton(onPressed: controller.reconnecting ? null : controller.stop)
        : null;
    if (controller.chatsNotice case final notice?) {
      final (tone, icon) = switch (notice.key) {
        'mobile.chats.gone' => (AlertTone.info, Icons.info_outline),
        'mobile.chats.deleteUnknown' => (AlertTone.warn, Icons.wifi_off),
        'assistant.errors.deleteWhileRunning' || 'mobile.chats.waitForTurn' => (AlertTone.warn, Icons.warning_amber),
        _ => (AlertTone.error, Icons.error_outline),
      };
      return StatusLine(
        tone: tone,
        icon: icon,
        action: stop,
        child: Text(context.message(notice.key, notice.values)),
      );
    }
    if (controller.reconnecting) {
      return StatusLine(tone: AlertTone.warn, icon: Icons.wifi_off, child: Text(l.mobileAssistantReconnectLine));
    }
    return stop == null ? null : StatusLine(action: stop, child: Text(l.mobileChatsWaitForTurn));
  }
}

class _NewButton extends StatelessWidget {
  const _NewButton({required this.controller, this.filled = false});

  final AppController controller;
  final bool filled;

  @override
  Widget build(BuildContext context) {
    final onPressed = controller.canLeave ? controller.newConversation : null;
    const key = Key('newFromList');
    const icon = Icon(Icons.add_comment_outlined, size: 18);
    final label = Text(context.l.assistantNewConversation);
    return filled
        ? FilledButton.icon(key: key, onPressed: onPressed, icon: icon, label: label)
        : OutlinedButton.icon(
            key: key,
            style: OutlinedButton.styleFrom(
              padding: const EdgeInsets.symmetric(horizontal: 10),
              textStyle: const TextStyle(fontFamily: appFont, fontSize: 14, fontWeight: FontWeight.w500),
            ),
            onPressed: onPressed,
            icon: icon,
            label: label,
          );
  }
}

class _Rows extends StatelessWidget {
  const _Rows({required this.controller});

  final AppController controller;

  @override
  Widget build(BuildContext context) {
    final l = context.l;
    final colors = AppColors.of(context);
    final chats = controller.chats;
    return ListView.builder(
      key: const PageStorageKey('chats'),
      itemCount: chats.items.length + 2,
      itemBuilder: (context, index) {
        if (index == 0) {
          return Padding(
            padding: const EdgeInsets.fromLTRB(16, 12, 16, 8),
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              spacing: 8,
              children: [
                Padding(
                  padding: const EdgeInsets.only(top: 4),
                  child: Icon(Icons.desktop_windows_outlined, size: 15, color: colors.mutedForeground),
                ),
                Expanded(
                  child: HostnameMessage(
                    (name) => l.mobileChatsWhere(computer: name),
                    controller.session!.hostname,
                    style: TextStyle(fontSize: 13, height: 1.7, color: colors.mutedForeground),
                  ),
                ),
              ],
            ),
          );
        }
        if (index <= chats.items.length) {
          final chat = chats.items[index - 1];
          return _Row(key: ValueKey(chat.id), controller: controller, chat: chat, first: index == 1);
        }
        return _end(context);
      },
    );
  }

  /// The next page is read once the end of the list is built, which is a little before it is in sight.
  Widget _end(BuildContext context) {
    final l = context.l;
    final chats = controller.chats;
    if (chats.failed) {
      return Padding(
        padding: const EdgeInsets.all(12),
        child: StatusLine(
          tone: AlertTone.error,
          icon: Icons.error_outline,
          action: OutlinedButton(
            key: const Key('retryChats'),
            onPressed: controller.reconnecting ? null : controller.loadMoreChats,
            child: Text(l.assistantRetry),
          ),
          child: Text(l.mobileChatsLoadFailed),
        ),
      );
    }
    if (!chats.more || controller.reconnecting) return const SizedBox(height: 16);
    if (!chats.loading) {
      WidgetsBinding.instance.addPostFrameCallback((_) => unawaited(controller.loadMoreChats()));
    }
    return SizedBox(
      height: 56,
      child: Center(
        child: Semantics(
          label: l.mobileChatsReading,
          child: SmallSpinner(color: AppColors.of(context).mutedForeground),
        ),
      ),
    );
  }
}

class _Row extends StatelessWidget {
  const _Row({super.key, required this.controller, required this.chat, required this.first});

  final AppController controller;
  final ListedConversation chat;
  final bool first;

  @override
  Widget build(BuildContext context) {
    final l = context.l;
    final colors = AppColors.of(context);
    final current = chat.id == controller.chat.conversation;
    final open = controller.canLeave;
    final quiet = current ? colors.foreground.withValues(alpha: 0.74) : colors.mutedForeground;
    final title = chat.title.isEmpty ? l.assistantUntitled : chat.title;
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 8),
      decoration: BoxDecoration(
        color: current ? colors.primary.withValues(alpha: 0.12) : null,
        border: first ? null : Border(top: BorderSide(color: colors.border)),
      ),
      child: Row(
        spacing: 8,
        children: [
          Expanded(
            child: Semantics(
              selected: current,
              child: Material(
                type: MaterialType.transparency,
                child: InkWell(
                  key: Key('open.${chat.id}'),
                  borderRadius: BorderRadius.circular(10),
                  onTap: open ? () => controller.openChat(chat) : null,
                  child: ConstrainedBox(
                    constraints: const BoxConstraints(minHeight: 66),
                    child: Padding(
                      padding: const EdgeInsets.all(8),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        mainAxisAlignment: MainAxisAlignment.center,
                        spacing: 1,
                        children: [
                          Text(
                            title,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                              fontSize: 15,
                              height: 1.6,
                              fontWeight: FontWeight.w500,
                              // Muted, not faded: a row that cannot be opened now stays readable.
                              color: open ? colors.foreground : colors.mutedForeground,
                            ),
                          ),
                          Row(
                            spacing: 8,
                            children: [
                              Text(
                                DateText(l).shortly(chat.updatedAt),
                                style: TextStyle(fontSize: 13, height: 1.6, color: quiet),
                              ),
                              if (current) const _OpenMark(),
                            ],
                          ),
                        ],
                      ),
                    ),
                  ),
                ),
              ),
            ),
          ),
          IconButton(
            key: Key('delete.${chat.id}'),
            constraints: const BoxConstraints(minWidth: 48, minHeight: 48),
            tooltip: '${l.assistantDeleteConversation}: $title',
            color: quiet,
            onPressed: controller.reconnecting ? null : () => controller.askDelete(chat),
            icon: const Icon(Icons.delete_outline, size: 20),
          ),
        ],
      ),
    );
  }
}

/// «باز است»: the conversation on the phone now.
class _OpenMark extends StatelessWidget {
  const _OpenMark();

  @override
  Widget build(BuildContext context) => Container(
    padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
    decoration: BoxDecoration(color: AppColors.brandEnd, borderRadius: BorderRadius.circular(99)),
    child: Text(
      context.l.mobileChatsCurrent,
      style: const TextStyle(fontSize: 12, height: 1.5, fontWeight: FontWeight.w500, color: AppColors.onBrand),
    ),
  );
}

class _Failed extends StatelessWidget {
  const _Failed({required this.controller});

  final AppController controller;

  @override
  Widget build(BuildContext context) => SingleChildScrollView(
    padding: const EdgeInsets.fromLTRB(12, 10, 12, 12),
    child: AlertBox(
      tone: AlertTone.error,
      icon: Icons.error_outline,
      title: context.l.mobileChatsLoadFailed,
      action: OutlinedButton.icon(
        key: const Key('retryChats'),
        onPressed: controller.reconnecting ? null : controller.loadChats,
        icon: const Icon(Icons.refresh, size: 18),
        label: Text(context.l.assistantRetry),
      ),
    ),
  );
}

class _Empty extends StatelessWidget {
  const _Empty({required this.controller});

  final AppController controller;

  @override
  Widget build(BuildContext context) {
    final colors = AppColors.of(context);
    return Center(
      child: SingleChildScrollView(
        padding: const EdgeInsets.fromLTRB(24, 16, 24, 80),
        child: Column(
          spacing: 14,
          children: [
            Container(
              width: 64,
              height: 64,
              decoration: BoxDecoration(color: colors.muted, borderRadius: BorderRadius.circular(20)),
              child: Icon(Icons.forum_outlined, size: 30, color: colors.mutedForeground),
            ),
            Text(
              context.l.assistantNoConversations,
              textAlign: TextAlign.center,
              style: const TextStyle(fontSize: 16, fontWeight: FontWeight.w500),
            ),
            _NewButton(controller: controller, filled: true),
          ],
        ),
      ),
    );
  }
}

/// Grey rows while the first page is read.
class _Skeleton extends StatefulWidget {
  const _Skeleton();

  @override
  State<_Skeleton> createState() => _SkeletonState();
}

class _SkeletonState extends State<_Skeleton> with SingleTickerProviderStateMixin {
  static const _widths = [0.72, 0.88, 0.60, 0.80, 0.54, 0.76, 0.66];

  late final _pulse = AnimationController(vsync: this, duration: const Duration(milliseconds: 700), lowerBound: 0.35)
    ..value = 1;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (MediaQuery.disableAnimationsOf(context)) {
      _pulse.stop();
    } else {
      unawaited(_pulse.repeat(reverse: true).orCancel.catchError((Object _) {}));
    }
  }

  @override
  void dispose() {
    _pulse.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => Semantics(
    label: context.l.mobileChatsReading,
    liveRegion: true,
    child: FadeTransition(
      opacity: _pulse,
      child: ListView(
        physics: const NeverScrollableScrollPhysics(),
        padding: const EdgeInsets.only(top: 12),
        children: [
          for (final width in _widths)
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 16),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                spacing: 10,
                children: [_bar(context, width, 14), _bar(context, 0.22, 11)],
              ),
            ),
        ],
      ),
    ),
  );

  static Widget _bar(BuildContext context, double width, double height) => FractionallySizedBox(
    widthFactor: width,
    child: Container(
      height: height,
      decoration: BoxDecoration(color: AppColors.of(context).muted, borderRadius: BorderRadius.circular(8)),
    ),
  );
}

class _DeleteQuestion extends StatelessWidget {
  const _DeleteQuestion({required this.controller, required this.chosen});

  final AppController controller;
  final ListedConversation chosen;

  static const _titleLimit = 60;

  @override
  Widget build(BuildContext context) {
    final l = context.l;
    final title = chosen.title.isEmpty ? l.assistantUntitled : chosen.title;
    final short = title.characters.length > _titleLimit ? '${title.characters.take(_titleLimit)}…' : title;
    final card = chosen.id == controller.chat.conversation && controller.chat.cardWaits;
    return Question(
      title: l.assistantDeleteConversation,
      confirm: l.paymentsDeleteDialogConfirm,
      danger: true,
      working: controller.deletingNow,
      onConfirm: controller.reconnecting ? null : controller.deleteChat,
      onCancel: controller.keepChat,
      children: [
        Text(l.assistantDeleteDialogDescription(title: short), style: const TextStyle(fontSize: 15, height: 1.85)),
        if (card)
          StatusLine(
            tone: AlertTone.warn,
            icon: Icons.warning_amber,
            child: Text(l.assistantDeleteDialogWaitingCard),
          ),
        if (controller.reconnecting)
          StatusLine(tone: AlertTone.warn, icon: Icons.wifi_off, child: Text(l.mobileAssistantReconnectLine)),
      ],
    );
  }
}

/// Before another conversation is opened while a card waits: the card closes and nothing is recorded.
class LeaveQuestion extends StatelessWidget {
  const LeaveQuestion({super.key, required this.controller});

  final AppController controller;

  @override
  Widget build(BuildContext context) {
    final l = context.l;
    final starts = controller.leaving?.to == null;
    return Question(
      title: starts ? l.assistantNewConversation : l.mobileChatsLeaveCard,
      confirm: starts ? l.assistantNewConversation : l.mobileChatsLeaveCard,
      onConfirm: controller.canLeave ? controller.leaveCard : null,
      onCancel: controller.stay,
      children: [
        StatusLine(tone: AlertTone.warn, icon: Icons.warning_amber, child: Text(l.mobileChatsCardCloses)),
      ],
    );
  }
}
