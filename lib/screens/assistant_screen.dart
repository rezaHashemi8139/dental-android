import 'package:material_ui/material_ui.dart';

import '../app_controller.dart';
import '../assistant/chat_state.dart';
import '../format/date_text.dart';
import '../theme/app_theme.dart';
import '../widgets/assistant_card.dart';
import '../widgets/common.dart';
import '../widgets/message_box.dart';

/// «دندان هوشمند» on the phone: one conversation in the colleague's session on the computer (FR-21). Camera,
/// gallery and microphone are absent until the computer's assistant takes them (D-088).
class AssistantScreen extends StatefulWidget {
  const AssistantScreen({super.key, required this.controller});

  final AppController controller;

  @override
  State<AssistantScreen> createState() => _AssistantScreenState();
}

class _AssistantScreenState extends State<AssistantScreen> {
  final _scroll = ScrollController();
  final _text = TextEditingController();
  late ChatState _shown = _controller.chat;
  late bool _wasRunning = _controller.running;
  late int _sent = _controller.sentCount;

  AppController get _controller => widget.controller;

  @override
  void initState() {
    super.initState();
    _controller.addListener(_onChange);
    _scrollToEnd();
  }

  @override
  void dispose() {
    _controller.removeListener(_onChange);
    _scroll.dispose();
    _text.dispose();
    super.dispose();
  }

  void _onChange() {
    // The box empties once the computer took the text, so an ended conversation keeps it (desktop AC-83).
    if (_controller.sentCount != _sent) {
      _sent = _controller.sentCount;
      if (_sent > 0) _text.clear();
    }
    if (_controller.chat.items.length != _shown.items.length ||
        _controller.chat.ended != _shown.ended ||
        _controller.running != _wasRunning) {
      _scrollToEnd();
    }
    _shown = _controller.chat;
    _wasRunning = _controller.running;
  }

  void _scrollToEnd() => WidgetsBinding.instance.addPostFrameCallback((_) {
    if (_scroll.hasClients && !_controller.chat.isEmpty) _scroll.jumpTo(_scroll.position.maxScrollExtent);
  });

  @override
  Widget build(BuildContext context) {
    final session = _controller.session;
    if (session == null) return const SizedBox.shrink();
    return Scaffold(
      body: SafeArea(
        child: Column(
          children: [
            _Header(controller: _controller),
            Expanded(
              // A plain column, not a lazy list: the end is then exact, and a conversation is short.
              child: SingleChildScrollView(
                controller: _scroll,
                padding: const EdgeInsets.fromLTRB(16, 12, 16, 16),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  spacing: 10,
                  children: _conversation(context),
                ),
              ),
            ),
            MessageBox(controller: _controller, text: _text),
          ],
        ),
      ),
    );
  }

  List<Widget> _conversation(BuildContext context) {
    final chat = _controller.chat;
    if (chat.isEmpty && !_controller.running && !chat.ended) {
      return [_Welcome(controller: _controller, onExample: (text) => _text.text = text)];
    }
    // While a tool runs, its line is the spinner below.
    final hideLastStep = _controller.running && chat.working != null && chat.items.lastOrNull is StepLine;
    final items = hideLastStep ? chat.items.sublist(0, chat.items.length - 1) : chat.items;
    return [
      for (final item in items)
        Semantics(key: ValueKey(item.id), container: true, liveRegion: item == items.last, child: _line(context, item)),
      if (_controller.running) _Working(tool: chat.working),
      if (chat.ended) _Ended(controller: _controller),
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

/// Whose session and which computer (FR-6), or the reconnect line (FR-19).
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
                        Text(session.fullName, maxLines: 1, overflow: TextOverflow.ellipsis, style: small),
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
          IconButton(
            key: const Key('newConversation'),
            onPressed: controller.canDecide && !controller.chat.isEmpty ? controller.newConversation : null,
            tooltip: l.assistantNewConversation,
            constraints: const BoxConstraints(minWidth: touchTarget, minHeight: touchTarget),
            icon: const Icon(Icons.add_comment_outlined, size: 20),
          ),
          TextButton.icon(
            key: const Key('disconnect'),
            style: TextButton.styleFrom(padding: const EdgeInsets.symmetric(horizontal: 10)),
            onPressed: controller.disconnect,
            icon: const Icon(Icons.power_off_outlined, size: 18),
            label: Text(l.mobileAssistantDisconnect, style: const TextStyle(fontSize: 14)),
          ),
        ],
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
        if (session.acceptsMedia) Text(l.mobileAssistantWelcomeMedia, textAlign: TextAlign.center, style: small),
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
            DateText(context.l).time(at),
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
              child: Text(
                line.text,
                semanticsLabel: '${context.l.mobileAssistantYou} ${line.text}',
                style: const TextStyle(height: 1.7),
              ),
            ),
          ),
        ),
      ],
    );
  }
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

/// The conversation expired (desktop FR-16).
class _Ended extends StatelessWidget {
  const _Ended({required this.controller});

  final AppController controller;

  @override
  Widget build(BuildContext context) {
    final colors = AppColors.of(context);
    return Container(
      margin: const EdgeInsets.only(top: 8),
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(color: colors.muted, borderRadius: BorderRadius.circular(14)),
      child: Column(
        spacing: 10,
        children: [
          Icon(Icons.schedule, color: colors.mutedForeground),
          Text(context.l.assistantEnded, style: const TextStyle(fontWeight: FontWeight.w500)),
          FilledButton.icon(
            key: const Key('startNew'),
            onPressed: controller.canDecide ? controller.newConversation : null,
            icon: const Icon(Icons.add_comment_outlined, size: 18),
            label: Text(context.l.assistantStartNew),
          ),
        ],
      ),
    );
  }
}
