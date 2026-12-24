import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../app_controller.dart';
import '../assistant/attachments.dart';
import '../bridge/bridge_client.dart';
import '../theme/app_theme.dart';
import 'common.dart';
import 'question.dart' show Question;
import 'voice_box.dart';

/// Desktop FR-5: the longest message.
const maxMessageLength = 2000;

/// The message box with its photos, sound and send or stop button, why it is closed, and the notice that is always there
/// (AC-61).
class MessageBox extends StatelessWidget {
  const MessageBox({super.key, required this.controller});

  final AppController controller;

  Attachments get _attachments => controller.attachments;

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: _attachments,
    builder: (context, _) {
      final l = context.l;
      final colors = AppColors.of(context);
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
                child: HostnameMessage(
                  (name) => l.mobileAssistantOffline(computer: name),
                  controller.session!.hostname,
                ),
              ),
            ?turnErrorLine(context, controller),
            if (_attachments.failure case final failure?) _failure(context, failure),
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
            if (_attachments.photos.isNotEmpty || _attachments.readingPhotos) _Photos(controller: controller),
            if (_attachments.sentPhotos case final sent? when sent < 1) LinearProgressIndicator(value: sent),
            Opacity(
              opacity: closed ? 0.55 : 1,
              child: switch (_attachments.voice) {
                final step? => VoiceBox(controller: controller, step: step),
                null => _TextBox(controller: controller, closed: closed),
              },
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
    },
  );

  /// Why a photo or sound did not come, or what a refused permission needs.
  Widget _failure(BuildContext context, BridgeFailure failure) {
    final l = context.l;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        StatusLine(
          tone: AlertTone.warn,
          icon: Icons.warning_amber,
          action: IconButton(
            key: const Key('closeMessage'),
            onPressed: _attachments.closeMessage,
            tooltip: l.mobileAssistantCloseMessage,
            icon: const Icon(Icons.close, size: 18),
          ),
          child: Text(context.message(failure.key, failure.values)),
        ),
        if (_attachments.offersSettings)
          Align(
            alignment: AlignmentDirectional.centerStart,
            child: TextButton.icon(
              key: const Key('phoneSettings'),
              onPressed: controller.camera.openPhoneSettings,
              icon: const Icon(Icons.settings_outlined, size: 18),
              label: Text(l.mobileQrPhoneSettings),
            ),
          ),
      ],
    );
  }
}

/// The photos of the next message, each with its ×.
class _Photos extends StatelessWidget {
  const _Photos({required this.controller});

  final AppController controller;

  static const _size = 64.0;

  @override
  Widget build(BuildContext context) {
    final l = context.l;
    final colors = AppColors.of(context);
    final attachments = controller.attachments;
    final small = TextStyle(fontSize: 13, color: colors.mutedForeground);
    return Wrap(
      spacing: 10,
      runSpacing: 8,
      crossAxisAlignment: WrapCrossAlignment.center,
      children: [
        for (final (index, photo) in attachments.photos.indexed)
          SizedBox.square(
            dimension: _size + 10,
            child: Stack(
              children: [
                PositionedDirectional(
                  bottom: 0,
                  start: 0,
                  child: ClipRRect(
                    borderRadius: BorderRadius.circular(10),
                    child: Image.memory(
                      photo,
                      width: _size,
                      height: _size,
                      cacheWidth: (_size * MediaQuery.devicePixelRatioOf(context)).round(),
                      fit: BoxFit.cover,
                      gaplessPlayback: true,
                      semanticLabel: l.mobilePhotosItem(number: '${index + 1}'),
                      errorBuilder: (_, _, _) => ColoredBox(
                        color: colors.muted,
                        child: const SizedBox.square(dimension: _size, child: Icon(Icons.image_outlined)),
                      ),
                    ),
                  ),
                ),
                PositionedDirectional(
                  top: 0,
                  end: 0,
                  child: IconButton.filled(
                    key: Key('removePhoto.$index'),
                    style: IconButton.styleFrom(
                      padding: EdgeInsets.zero,
                      fixedSize: const Size.square(32),
                      minimumSize: const Size.square(32),
                      tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                      backgroundColor: const Color(0xCC222222),
                      foregroundColor: AppColors.onBrand,
                    ),
                    onPressed: controller.running ? null : () => attachments.removePhoto(index),
                    tooltip: l.mobilePhotosRemove(number: '${index + 1}'),
                    icon: const Icon(Icons.close, size: 16),
                  ),
                ),
              ],
            ),
          ),
        if (attachments.readingPhotos)
          Row(
            mainAxisSize: MainAxisSize.min,
            spacing: 8,
            children: [
              SmallSpinner(color: colors.mutedForeground),
              Flexible(child: Text(l.mobilePhotosReading, style: small)),
            ],
          )
        else
          Text(
            l.mobilePhotosCount(count: '${attachments.photos.length}', number: '${attachments.access.photos}'),
            style: small,
          ),
      ],
    );
  }
}

class _TextBox extends StatelessWidget {
  const _TextBox({required this.controller, required this.closed});

  final AppController controller;
  final bool closed;

  Attachments get _attachments => controller.attachments;

  TextEditingController get _text => controller.draft;

  static const _maxLines = 5;

  @override
  Widget build(BuildContext context) {
    final l = context.l;
    final colors = AppColors.of(context);
    final running = controller.running;
    return DecoratedBox(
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
                controller: _text,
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
            Row(
              children: [
                ..._tools(context),
                const Spacer(),
                if (running)
                  StopButton(onPressed: controller.reconnecting ? null : controller.stop)
                else
                  ListenableBuilder(
                    listenable: _text,
                    builder: (context, _) {
                      final hasSomething = _text.text.trim().isNotEmpty || _attachments.photos.isNotEmpty;
                      return SendButton(
                        key: const Key('send'),
                        label: l.assistantSend,
                        onPressed: controller.canSend && hasSomething && !_attachments.readingPhotos
                            ? () => controller.send(_text.text, withPhotos: true)
                            : null,
                      );
                    },
                  ),
              ],
            ),
          ],
        ),
      ),
    );
  }

  /// What the clinic's assistant takes now. Without sound the gallery stands in the place of «+».
  List<Widget> _tools(BuildContext context) {
    final l = context.l;
    final MediaAccess(:photos, :voice) = _attachments.access;
    final enabled = controller.canSend;
    Widget tool(String key, IconData icon, String label, VoidCallback onPressed) => IconButton(
      key: Key(key),
      constraints: const BoxConstraints(minWidth: touchTarget, minHeight: touchTarget),
      onPressed: enabled ? onPressed : null,
      tooltip: label,
      icon: Icon(icon, size: 22),
    );
    return [
      if (voice)
        tool('pick', Icons.add, l.mobileAssistantFromPhone, controller.openPicker)
      else if (photos > 0)
        tool('gallery', Icons.image_outlined, l.mobileAssistantGallery, _attachments.pickPhotos),
      if (photos > 0) tool('camera', Icons.photo_camera_outlined, l.mobileAssistantCamera, controller.openCamera),
      if (voice) tool('microphone', Icons.mic_none, l.mobileAssistantMicrophone, _attachments.record),
    ];
  }
}

class SendButton extends StatelessWidget {
  const SendButton({super.key, required this.label, required this.onPressed});

  final String label;
  final VoidCallback? onPressed;

  @override
  Widget build(BuildContext context) => IconButton.filled(
    style: IconButton.styleFrom(
      fixedSize: const Size.square(touchTarget),
      backgroundColor: AppColors.brandEnd,
      foregroundColor: AppColors.onBrand,
    ),
    tooltip: label,
    onPressed: onPressed,
    icon: const Icon(Icons.send, size: 20),
  );
}

/// «+»: what is picked from the phone, with its limits. Not a page of its own, like [Question].
class PickerSheet extends StatelessWidget {
  const PickerSheet({super.key, required this.controller});

  final AppController controller;

  @override
  Widget build(BuildContext context) {
    final l = context.l;
    final colors = AppColors.of(context);
    final attachments = controller.attachments;
    Widget choice(String key, IconData icon, String title, String limit, VoidCallback pick) => ListTile(
      key: Key(key),
      leading: Icon(icon, color: colors.primary),
      title: Text(title, style: const TextStyle(fontWeight: FontWeight.w500)),
      subtitle: Text(limit, style: TextStyle(fontSize: 13, color: colors.mutedForeground)),
      onTap: () {
        controller.closePicker();
        pick();
      },
    );
    return BlockSemantics(
      child: FocusScope(
        autofocus: true,
        child: Stack(
          children: [
            Positioned.fill(
              child: GestureDetector(
                behavior: HitTestBehavior.opaque,
                onTap: controller.closePicker,
                child: const ColoredBox(color: Color(0x80000000)),
              ),
            ),
            Align(
              alignment: Alignment.bottomCenter,
              child: Semantics(
                scopesRoute: true,
                explicitChildNodes: true,
                namesRoute: true,
                label: l.mobileAssistantFromPhone,
                child: Material(
                  color: colors.card,
                  elevation: 12,
                  borderRadius: const BorderRadius.vertical(top: Radius.circular(22)),
                  child: SafeArea(
                    top: false,
                    child: SingleChildScrollView(
                      padding: const EdgeInsets.fromLTRB(12, 14, 12, 8),
                      child: Column(
                        mainAxisSize: MainAxisSize.min,
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          Padding(
                            padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
                            child: Text(
                              l.mobileAssistantFromPhone,
                              style: const TextStyle(fontSize: 15, fontWeight: FontWeight.w600),
                            ),
                          ),
                          if (attachments.access.photos > 0)
                            choice(
                              'gallery',
                              Icons.image_outlined,
                              l.mobileAssistantGallery,
                              l.mobileAssistantGalleryLimit(number: '${attachments.access.photos}'),
                              attachments.pickPhotos,
                            ),
                          choice(
                            'audioFile',
                            Icons.graphic_eq,
                            l.mobileAssistantAudioFile,
                            l.mobileAudioLimit,
                            attachments.pickSound,
                          ),
                          const SizedBox(height: 6),
                          OutlinedButton(
                            key: const Key('closePicker'),
                            onPressed: controller.closePicker,
                            child: Text(l.mobileQrCancel),
                          ),
                        ],
                      ),
                    ),
                  ),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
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
