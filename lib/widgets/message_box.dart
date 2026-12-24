import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../app_controller.dart';
import '../theme/app_theme.dart';
import 'common.dart';

/// Desktop FR-5: the longest message.
const maxMessageLength = 2000;

/// The message box, its send or stop button, why it is closed, and the notice that is always there (AC-61).
class MessageBox extends StatelessWidget {
  const MessageBox({super.key, required this.controller});

  final AppController controller;

  TextEditingController get text => controller.draft;

  static const _maxLines = 5;

  @override
  Widget build(BuildContext context) {
    final l = context.l;
    final colors = AppColors.of(context);
    final running = controller.running;
    final closed = controller.reconnecting || controller.computerOffline;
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
            StatusLine(tone: AlertTone.warn, icon: Icons.wifi_off, child: Text(l.mobileAssistantReconnectLine))
          else if (controller.computerOffline)
            StatusLine(
              icon: Icons.wifi_off,
              child: HostnameMessage((name) => l.mobileAssistantOffline(computer: name), controller.session!.hostname),
            ),
          ?turnErrorLine(context, controller),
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
                      child: running
                          ? StopButton(onPressed: controller.reconnecting ? null : controller.stop)
                          : _sendButton(context),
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

/// Why the last request was refused; null when it was not.
Widget? turnErrorLine(BuildContext context, AppController controller) => switch (controller.turnError) {
  final error? => StatusLine(
    tone: AlertTone.error,
    icon: Icons.error_outline,
    child: Text(context.message(error.key, error.values)),
  ),
  null => null,
};

/// Stands in the place of the message box when nothing can be written: the conversation is over, or its turn or
/// card is on the computer (FR-33).
class ReadOnlyBand extends StatelessWidget {
  const ReadOnlyBand({super.key, required this.controller});

  final AppController controller;

  @override
  Widget build(BuildContext context) {
    final l = context.l;
    final colors = AppColors.of(context);
    final ended = controller.chat.ended;
    return Container(
      padding: const EdgeInsets.fromLTRB(16, 14, 16, 12),
      decoration: BoxDecoration(
        color: Color.alphaBlend(colors.muted.withValues(alpha: 0.6), colors.background),
        border: Border(top: BorderSide(color: colors.border)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        spacing: 12,
        children: [
          Semantics(
            liveRegion: true,
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              spacing: 10,
              children: [
                Padding(
                  padding: const EdgeInsets.only(top: 3),
                  child: Icon(ended ? Icons.schedule : Icons.desktop_windows_outlined, size: 18, color: colors.primary),
                ),
                Expanded(
                  child: Text(
                    ended ? l.assistantEnded : l.mobileChatsBusyOnComputer,
                    style: const TextStyle(fontSize: 14, height: 1.75),
                  ),
                ),
              ],
            ),
          ),
          ?turnErrorLine(context, controller),
          if (ended)
            FilledButton.icon(
              key: const Key('startNew'),
              style: FilledButton.styleFrom(minimumSize: const Size.fromHeight(48)),
              onPressed: controller.canLeave ? controller.newConversation : null,
              icon: const Icon(Icons.add_comment_outlined, size: 18),
              label: Text(l.assistantStartNew),
            ),
        ],
      ),
    );
  }
}
