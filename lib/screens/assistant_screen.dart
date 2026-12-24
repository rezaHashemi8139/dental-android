import 'dart:async';

import 'package:material_ui/material_ui.dart';

import '../app_controller.dart';
import '../assistant/chat_state.dart';
import '../bridge/assistant_models.dart';
import '../format/date_text.dart';
import '../theme/app_theme.dart';
import '../widgets/assistant_card.dart';
import '../widgets/common.dart';
import '../widgets/message_box.dart';
import '../widgets/question.dart';

/// «دندان هوشمند» on the phone: one conversation in the colleague's session on the computer (FR-21). Camera,
/// gallery and microphone are absent while the clinic's assistant does not take them (D-088).
class AssistantScreen extends StatefulWidget {
  const AssistantScreen({super.key, required this.controller});

  final AppController controller;

  @override
  State<AssistantScreen> createState() => _AssistantScreenState();
}

class _AssistantScreenState extends State<AssistantScreen> {
  final _scroll = ScrollController();
  late Object _shown = _newest;

  AppController get _controller => widget.controller;

  @override
  void initState() {
    super.initState();
    _controller.addListener(_onChange);
    _scroll.addListener(_readOlder);
    _readOlder();
  }

  @override
  void dispose() {
    _controller.removeListener(_onChange);
    _scroll.dispose();
    super.dispose();
  }

  /// What is at the end of the conversation; earlier messages do not change it.
  Object get _newest {
    final chat = _controller.chat;
    return (chat.conversation, chat.items.lastOrNull?.id, chat.state, _controller.running);
  }

  void _onChange() {
    if (_newest != _shown) {
      _shown = _newest;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (_scroll.hasClients) _scroll.jumpTo(0);
      });
    }
    _readOlder();
  }

  /// Reads earlier messages when the colleague comes near the top, or when they do not fill the screen. After a
  /// failure only the button tries again.
  void _readOlder() => WidgetsBinding.instance.addPostFrameCallback((_) {
    if (!_scroll.hasClients || _controller.olderFailed) return;
    final position = _scroll.position;
    if (position.maxScrollExtent - position.pixels < position.viewportDimension) unawaited(_controller.loadOlder());
  });

  @override
  Widget build(BuildContext context) {
    final session = _controller.session;
    if (session == null) return const SizedBox.shrink();
    final chat = _controller.chat;
    final asking = _controller.leaving != null || _controller.picking;
    return Stack(
      children: [
        ExcludeFocus(
          excluding: asking,
          child: Scaffold(
            body: SafeArea(
              child: Column(
                children: [
                  _Header(controller: _controller),
                  Expanded(
                    child: LayoutBuilder(
                      // Measured from its end: it opens at the newest message, and earlier ones do not move it.
                      // A plain column, not a lazy list, whose guessed heights would.
                      builder: (context, box) => SingleChildScrollView(
                        controller: _scroll,
                        reverse: true,
                        child: ConstrainedBox(
                          constraints: BoxConstraints(minHeight: box.maxHeight),
                          child: Padding(
                            padding: const EdgeInsets.fromLTRB(16, 12, 16, 16),
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.stretch,
                              spacing: 10,
                              children: _conversation(context),
                            ),
                          ),
                        ),
                      ),
                    ),
                  ),
                  if (chat.ended || chat.busy)
                    ReadOnlyBand(controller: _controller)
                  else
                    MessageBox(controller: _controller),
                ],
              ),
            ),
          ),
        ),
        if (_controller.leaving != null)
          LeaveQuestion(controller: _controller)
        else if (_controller.picking)
          PickerSheet(controller: _controller),
      ],
    );
  }

  List<Widget> _conversation(BuildContext context) {
    final chat = _controller.chat;
    if (chat.isEmpty && !_controller.running && chat.state == ConversationState.open) {
      return [_Welcome(controller: _controller, onExample: (text) => _controller.draft.text = text)];
    }
    // While a tool runs, its line is the spinner below.
    final hideLastStep = _controller.running && chat.working != null && chat.items.lastOrNull is StepLine;
    final items = hideLastStep ? chat.items.sublist(0, chat.items.length - 1) : chat.items;
    return [
      if (chat.more) _Older(controller: _controller),
      for (final item in items)
        Semantics(key: ValueKey(item.id), container: true, liveRegion: item == items.last, child: _line(context, item)),
      if (_controller.running) _Working(tool: chat.working),
    ];
  }

  Widget _line(BuildContext context, ChatItem item) {
    final colors = AppColors.of(context);
    return switch (item) {
      UserLine() => _UserBubble(line: item),
      AssistantLine(:final text) => _Reply(text: text),
      CardLine(:final card) => AssistantCardView(card: card, controller: _controller),
      NoticeLine(:final key) => _IconLine(
        icon: Icons.warning_amber,
        color: colors.warnForeground,
        text: context.message(key),
        size: 14,
      ),
      StepLine(:final tool) => _IconLine(
        icon: Icons.check,
        iconColor: colors.paid,
        color: colors.mutedForeground,
        text: context.message('assistant.log.tools.$tool'),
      ),
      PastCardLine(:final tool, :final outcome) => _IconLine(
        icon: Icons.history,
        color: colors.mutedForeground,
        text: '${context.message('assistant.log.tools.$tool')} · ${context.message('assistant.log.outcomes.$outcome')}',
      ),
    };
  }
}

/// Whose session and which computer (FR-6), or that it is connecting again (FR-19).
class _Header extends StatelessWidget {
  const _Header({required this.controller});

  final AppController controller;

  @override
  Widget build(BuildContext context) {
    final l = context.l;
    final colors = AppColors.of(context);
    final session = controller.session!;
    final small = TextStyle(fontSize: 13, height: 1.45, color: colors.mutedForeground);
    const name = TextStyle(fontSize: 15, height: 1.45, fontWeight: FontWeight.w600);
    return Container(
      constraints: const BoxConstraints(minHeight: 60),
      padding: const EdgeInsetsDirectional.fromSTEB(16, 6, 6, 6),
      decoration: BoxDecoration(
        border: Border(bottom: BorderSide(color: colors.border)),
      ),
      child: Row(
        children: [
          if (controller.reconnecting)
            SmallSpinner(color: colors.warnForeground)
          else
            Container(
              width: 10,
              height: 10,
              decoration: BoxDecoration(
                shape: BoxShape.circle,
                color: AppColors.emerald,
                boxShadow: [BoxShadow(color: AppColors.emerald.withValues(alpha: 0.22), spreadRadius: 3)],
              ),
            ),
          const SizedBox(width: 10),
          Expanded(
            child: Semantics(
              liveRegion: controller.reconnecting,
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: controller.reconnecting
                    ? [
                        Text(
                          l.mobileAssistantReconnecting,
                          maxLines: 2,
                          overflow: TextOverflow.ellipsis,
                          style: name.copyWith(color: colors.warnForeground),
                        ),
                        HostnameText(session.hostname, style: small),
                      ]
                    : [
                        Text(session.fullName, maxLines: 1, overflow: TextOverflow.ellipsis, style: name),
                        HostnameMessage(
                          (name) => l.mobileAssistantConnectedTo(computer: name),
                          session.hostname,
                          style: small,
                          maxLines: 1,
                        ),
                      ],
              ),
            ),
          ),
          _HeaderButton(
            key: const Key('chats'),
            icon: Icons.history,
            label: l.mobileChatsOpen,
            onPressed: controller.reconnecting ? null : controller.openChats,
          ),
          _HeaderButton(
            key: const Key('newConversation'),
            icon: Icons.add_comment_outlined,
            label: l.mobileAssistantNewShort,
            name: l.assistantNewConversation,
            onPressed: controller.canLeave && !controller.chat.isEmpty ? controller.newConversation : null,
          ),
          _HeaderButton(
            key: const Key('disconnect'),
            icon: Icons.power_off_outlined,
            label: l.mobileAssistantDisconnect,
            onPressed: controller.disconnect,
          ),
        ],
      ),
    );
  }
}

/// An icon with its name under it.
class _HeaderButton extends StatelessWidget {
  const _HeaderButton({super.key, required this.icon, required this.label, this.name, required this.onPressed});

  final IconData icon;
  final String label;

  /// For screen readers, when the label is short.
  final String? name;
  final VoidCallback? onPressed;

  @override
  Widget build(BuildContext context) => TextButton(
    style: TextButton.styleFrom(
      minimumSize: const Size(46, 48),
      padding: const EdgeInsets.symmetric(horizontal: 2),
      foregroundColor: AppColors.of(context).foreground,
    ),
    onPressed: onPressed,
    child: Column(
      mainAxisSize: MainAxisSize.min,
      spacing: 3,
      children: [
        Icon(icon, size: 19),
        // Larger text would push the name out of the header.
        MediaQuery.withClampedTextScaling(
          maxScaleFactor: 1.3,
          child: Text(label, semanticsLabel: name, style: const TextStyle(fontSize: 12, height: 1.3)),
        ),
      ],
    ),
  );
}

/// Above the first message while the computer has earlier ones (FR-33).
class _Older extends StatelessWidget {
  const _Older({required this.controller});

  final AppController controller;

  @override
  Widget build(BuildContext context) {
    final l = context.l;
    return SizedBox(
      height: touchTarget,
      child: Center(
        child: controller.olderFailed
            ? OutlinedButton.icon(
                key: const Key('retryOlder'),
                onPressed: controller.reconnecting ? null : controller.loadOlder,
                icon: const Icon(Icons.refresh, size: 18),
                label: Text(l.assistantRetry),
              )
            : controller.loadingOlder
            ? Semantics(
                label: l.mobileChatsReading,
                child: SmallSpinner(color: AppColors.of(context).mutedForeground),
              )
            : null,
      ),
    );
  }
}

/// The assistant's round mark.
class _Mark extends StatelessWidget {
  const _Mark({this.size = 24, this.corner});

  final double size;
  final double? corner;

  @override
  Widget build(BuildContext context) => Container(
    width: size,
    height: size,
    decoration: BoxDecoration(
      borderRadius: BorderRadius.circular(corner ?? size / 2),
      gradient: const LinearGradient(
        begin: Alignment.topLeft,
        end: Alignment.bottomRight,
        colors: [AppColors.brandStart, AppColors.brandEnd],
      ),
    ),
    child: Icon(Icons.auto_awesome, size: size * 0.58, color: AppColors.onBrand),
  );
}

class _Welcome extends StatelessWidget {
  const _Welcome({required this.controller, required this.onExample});

  final AppController controller;

  /// Puts the example in the message box; the colleague sends it.
  final ValueChanged<String> onExample;

  @override
  Widget build(BuildContext context) {
    final l = context.l;
    final small = TextStyle(fontSize: 13, height: 1.8, color: AppColors.of(context).mutedForeground);
    final session = controller.session!;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      spacing: 10,
      children: [
        const SizedBox(height: 2),
        const Center(child: _Mark(size: 44, corner: 14)),
        Text(
          l.mobileAssistantWelcomeTitle,
          textAlign: TextAlign.center,
          style: const TextStyle(fontSize: 19, fontWeight: FontWeight.w600, height: 1.5),
        ),
        Text(l.mobileAssistantWelcomeText, textAlign: TextAlign.center, style: const TextStyle(height: 1.8)),
        if (controller.media.photos > 0 && controller.media.voice)
          Text(l.mobileAssistantWelcomeMedia, textAlign: TextAlign.center, style: small),
        Center(
          child: HostnameMessage(
            (name) => l.mobileAssistantWelcomeWhere(computer: name),
            session.hostname,
            style: small,
            textAlign: TextAlign.center,
          ),
        ),
        Text(l.mobileAssistantExamplesLabel, textAlign: TextAlign.center, style: small),
        for (final (icon, text) in [
          (Icons.edit_calendar_outlined, l.mobileAssistantExample1),
          (Icons.calendar_today_outlined, l.mobileAssistantExample2),
          (Icons.person_search_outlined, l.mobileAssistantExample3),
        ])
          OutlinedButton.icon(
            style: OutlinedButton.styleFrom(
              alignment: AlignmentDirectional.centerStart,
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
              textStyle: const TextStyle(fontFamily: appFont, fontSize: 15, fontWeight: FontWeight.w400, height: 1.6),
            ),
            onPressed: controller.canSend ? () => onExample(text) : null,
            icon: Icon(icon, size: 16),
            label: Text(text),
          ),
      ],
    );
  }
}

class _UserBubble extends StatelessWidget {
  const _UserBubble({required this.line});

  final UserLine line;

  @override
  Widget build(BuildContext context) {
    final colors = AppColors.of(context);
    const round = Radius.circular(16);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      spacing: 6,
      children: [
        if (line.at case final at?)
          Text(
            DateText(context.l).moment(at),
            textAlign: TextAlign.center,
            style: TextStyle(fontSize: 12, color: colors.mutedForeground),
          ),
        FractionallySizedBox(
          widthFactor: 0.86,
          alignment: AlignmentDirectional.centerEnd,
          child: Align(
            alignment: AlignmentDirectional.centerEnd,
            child: Container(
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
              decoration: BoxDecoration(
                color: colors.userBubble,
                borderRadius: const BorderRadiusDirectional.only(
                  topStart: round,
                  topEnd: round,
                  bottomStart: Radius.circular(4),
                  bottomEnd: round,
                ),
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisSize: MainAxisSize.min,
                children: [
                  // Photos can go without words.
                  if (line.text.isNotEmpty)
                    Text(
                      line.text,
                      semanticsLabel: '${context.l.mobileAssistantYou} ${line.text}',
                      style: const TextStyle(height: 1.7),
                    ),
                  if (line.photos > 0) _Photos(line.photos),
                ],
              ),
            ),
          ),
        ),
      ],
    );
  }
}

/// How many photos went with a message. The photos themselves stay on the computer.
class _Photos extends StatelessWidget {
  const _Photos(this.number);

  final int number;

  @override
  Widget build(BuildContext context) => Row(
    mainAxisSize: MainAxisSize.min,
    spacing: 6,
    children: [
      const Icon(Icons.image_outlined, size: 15),
      Text(context.l.mobileChatsPhotos(number: '$number'), style: const TextStyle(fontSize: 13, height: 1.7)),
    ],
  );
}

/// The assistant's reply: plain text only, never Markdown, links or images (AC-22).
class _Reply extends StatelessWidget {
  const _Reply({required this.text});

  final String text;

  @override
  Widget build(BuildContext context) => Column(
    crossAxisAlignment: CrossAxisAlignment.start,
    spacing: 2,
    children: [
      Row(
        spacing: 8,
        children: [
          const _Mark(),
          Text(
            context.l.assistantTitle,
            style: TextStyle(fontSize: 12, fontWeight: FontWeight.w500, color: AppColors.of(context).mutedForeground),
          ),
        ],
      ),
      Text(text, style: const TextStyle(height: 1.85)),
    ],
  );
}

class _IconLine extends StatelessWidget {
  const _IconLine({required this.icon, required this.color, required this.text, this.iconColor, this.size = 13});

  final IconData icon;
  final Color color;
  final Color? iconColor;
  final String text;
  final double size;

  @override
  Widget build(BuildContext context) => Row(
    crossAxisAlignment: CrossAxisAlignment.start,
    spacing: 6,
    children: [
      Padding(
        padding: const EdgeInsets.only(top: 4),
        child: Icon(icon, size: 14, color: iconColor ?? color),
      ),
      Expanded(
        child: Text(
          text,
          style: TextStyle(fontSize: size, height: 1.7, color: color),
        ),
      ),
    ],
  );
}

/// The tool being run, or the assistant thinking (FR-24: no word-by-word reply).
class _Working extends StatelessWidget {
  const _Working({required this.tool});

  final String? tool;

  @override
  Widget build(BuildContext context) {
    final tool = this.tool;
    return Semantics(
      liveRegion: true,
      child: Row(
        spacing: 8,
        children: [
          SmallSpinner(size: 14, color: AppColors.of(context).mutedForeground),
          Expanded(
            child: Text(
              tool == null ? context.l.assistantThinking : context.message('assistant.working.$tool'),
              style: const TextStyle(fontSize: 13, height: 1.7),
            ),
          ),
        ],
      ),
    );
  }
}
