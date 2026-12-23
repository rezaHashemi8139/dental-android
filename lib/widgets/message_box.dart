import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../app_controller.dart';
import '../theme/app_theme.dart';
import 'common.dart';

/// Desktop FR-5: the longest message.
const maxMessageLength = 2000;

/// The message box, its send or stop button, why it is closed, and the notice that is always there (AC-61).
class MessageBox extends StatelessWidget {
  const MessageBox({super.key, required this.controller, required this.text});

  final AppController controller;
  final TextEditingController text;

  static const _maxLines = 5;

  @override
  Widget build(BuildContext context) {
    final l = context.l;
    final colors = AppColors.of(context);
    final running = controller.running;
    final closed = controller.reconnecting || controller.computerOffline || controller.chat.ended;
    return Container(
      padding: const EdgeInsets.fromLTRB(12, 8, 12, 8),
      decoration: BoxDecoration(
        color: colors.background,
        border: Border(top: BorderSide(color: colors.border)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        spacing: 6,
        children: [
          if (controller.reconnecting)
            _Line(warn: true, child: Text(l.mobileAssistantReconnectLine))
          else if (controller.computerOffline)
            _Line(
              child: HostnameMessage((name) => l.mobileAssistantOffline(computer: name), controller.session!.hostname),
            ),
          if (controller.turnError case final error?)
            Semantics(
              liveRegion: true,
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                spacing: 8,
                children: [
                  Padding(
                    padding: const EdgeInsets.only(top: 3),
                    child: Icon(Icons.error_outline, size: 16, color: colors.errorForeground),
                  ),
                  Expanded(
                    child: Text(
                      context.message(error.key, error.values),
                      style: TextStyle(fontSize: 13, height: 1.7, color: colors.errorForeground),
                    ),
                  ),
                ],
              ),
            ),
          if (controller.canSend && controller.chat.retryOffered)
            Align(
              alignment: AlignmentDirectional.centerStart,
              child: OutlinedButton.icon(
                key: const Key('retry'),
                onPressed: controller.retry,
                icon: const Icon(Icons.refresh, size: 18),
                label: Text(l.assistantRetry),
              ),
            ),
          Opacity(
            opacity: closed ? 0.55 : 1,
            child: DecoratedBox(
              decoration: BoxDecoration(
                border: Border.all(color: colors.fieldBorder),
                borderRadius: BorderRadius.circular(22),
              ),
              child: Padding(
                padding: const EdgeInsets.fromLTRB(4, 2, 4, 4),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Semantics(
                      label: l.mobileAssistantMessageLabel,
                      child: TextField(
                        key: const Key('message'),
                        controller: text,
                        enabled: !closed,
                        minLines: 1,
                        maxLines: _maxLines,
                        // Enter is a new line: a message goes only with the send button.
                        keyboardType: TextInputType.multiline,
                        textInputAction: TextInputAction.newline,
                        inputFormatters: [LengthLimitingTextInputFormatter(maxMessageLength)],
                        // AC-51: the keyboard must not learn from messages.
                        enableIMEPersonalizedLearning: false,
                        // Null, not the default empty list: only null keeps the text from Android's autofill service.
                        autofillHints: null,
                        style: const TextStyle(fontSize: 16, height: 1.6),
                        decoration: InputDecoration(
                          hintText: running ? l.mobileAssistantBusyPlaceholder : l.assistantPlaceholder,
                          hintMaxLines: 2,
                          hintStyle: TextStyle(color: colors.mutedForeground),
                          isDense: true,
                          contentPadding: const EdgeInsets.fromLTRB(10, 10, 10, 4),
                          border: InputBorder.none,
                          enabledBorder: InputBorder.none,
                          focusedBorder: InputBorder.none,
                          disabledBorder: InputBorder.none,
                        ),
                      ),
                    ),
                    Align(
                      alignment: AlignmentDirectional.centerEnd,
                      child: running ? _stopButton(context) : _sendButton(context),
                    ),
                  ],
                ),
              ),
            ),
          ),
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            spacing: 6,
            children: [
              Padding(
                padding: const EdgeInsets.only(top: 3),
                child: Icon(Icons.info_outline, size: 13, color: colors.mutedForeground),
              ),
              Expanded(
                child: Text(
                  l.assistantNotice,
                  style: TextStyle(fontSize: 12, height: 1.6, color: colors.mutedForeground),
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }

  Widget _stopButton(BuildContext context) => OutlinedButton.icon(
    key: const Key('stop'),
    style: OutlinedButton.styleFrom(shape: const StadiumBorder()),
    onPressed: controller.reconnecting ? null : controller.stop,
    icon: const Icon(Icons.stop, size: 18),
    label: Text(context.l.assistantStop),
  );

  Widget _sendButton(BuildContext context) => ListenableBuilder(
    listenable: text,
    builder: (context, _) => IconButton.filled(
      key: const Key('send'),
      style: IconButton.styleFrom(
        fixedSize: const Size.square(touchTarget),
        backgroundColor: AppColors.brandEnd,
        foregroundColor: AppColors.onBrand,
      ),
      tooltip: context.l.assistantSend,
      onPressed: controller.canSend && text.text.trim().isNotEmpty ? () => controller.send(text.text) : null,
      icon: const Icon(Icons.send, size: 20),
    ),
  );
}

/// Why the box is closed.
class _Line extends StatelessWidget {
  const _Line({required this.child, this.warn = false});

  final Widget child;
  final bool warn;

  @override
  Widget build(BuildContext context) {
    final colors = AppColors.of(context);
    final foreground = warn ? colors.warnForeground : colors.foreground;
    return Semantics(
      liveRegion: true,
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
        decoration: BoxDecoration(
          color: warn ? colors.warnBackground : colors.muted,
          borderRadius: BorderRadius.circular(12),
        ),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          spacing: 8,
          children: [
            Padding(
              padding: const EdgeInsets.only(top: 3),
              child: Icon(Icons.wifi_off, size: 16, color: warn ? foreground : colors.mutedForeground),
            ),
            Expanded(
              child: DefaultTextStyle.merge(
                style: TextStyle(fontSize: 13, height: 1.7, color: foreground),
                child: child,
              ),
            ),
          ],
        ),
      ),
    );
  }
}
