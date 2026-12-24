import 'package:material_ui/material_ui.dart';

import '../app_controller.dart';
import '../assistant/attachments.dart';
import '../bridge/bridge_client.dart';
import '../theme/app_theme.dart';
import 'common.dart';
import 'message_box.dart';

/// The longest recording (FR-27); it ends there by itself.
const _maxRecording = Duration(minutes: 2);

/// In the place of the message box while there is a recording, an audio file or its text (FR-27, FR-36). What was typed
/// before waits in the box. Listens to [AppController.attachments] through its parent.
class VoiceBox extends StatelessWidget {
  const VoiceBox({super.key, required this.controller, required this.step});

  final AppController controller;
  final VoiceStep step;

  Attachments get _attachments => controller.attachments;

  @override
  Widget build(BuildContext context) => switch (step) {
    final Recording step => _recording(context, step),
    PreparingSound() => _preparing(context),
    final SoundReady step => _ready(context, step),
    final Transcribing step => _transcribing(context, step),
    TranscriptReady() => _transcript(context),
  };

  Widget _recording(BuildContext context, Recording step) {
    final l = context.l;
    final colors = AppColors.of(context);
    return _Panel(
      hint: l.mobileVoiceHint,
      children: [
        Row(
          spacing: 8,
          children: [
            _bin(context, l.mobileVoiceDiscard),
            Icon(Icons.fiber_manual_record, size: 14, color: colors.destructive),
            Expanded(
              child: Semantics(liveRegion: true, child: Text(l.assistantVoiceRecording, style: _label)),
            ),
            Text(
              l.assistantVoiceTime(time: _clock(step.length), limit: _clock(_maxRecording)),
              style: _time,
            ),
          ],
        ),
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: 8),
          child: LinearProgressIndicator(
            value: step.level.clamp(0, 1).toDouble(),
            minHeight: 6,
            borderRadius: BorderRadius.circular(3),
            backgroundColor: colors.muted,
          ),
        ),
        FilledButton.icon(
          key: const Key('finishRecording'),
          onPressed: _attachments.finishRecording,
          icon: const Icon(Icons.stop, size: 18),
          label: Text(l.assistantVoiceFinish),
        ),
      ],
    );
  }

  Widget _preparing(BuildContext context) => _Panel(
    children: [
      Row(
        spacing: 10,
        children: [
          const SizedBox(width: 4),
          SmallSpinner(color: AppColors.of(context).mutedForeground),
          Expanded(
            child: Semantics(liveRegion: true, child: Text(context.l.mobileAudioPreparing, style: _label)),
          ),
          _close(context),
        ],
      ),
    ],
  );

  Widget _ready(BuildContext context, SoundReady step) {
    final l = context.l;
    final isFile = step.kind == AttachmentKind.audioFile;
    final playing = step.position != null;
    final length = step.length;
    return _Panel(
      name: isFile ? l.mobileAssistantAudioFile : null,
      hint: isFile ? l.mobileAudioHint : l.mobileVoiceReadyHint,
      children: [
        Row(
          spacing: 6,
          children: [
            if (isFile) _close(context) else _bin(context, l.mobileVoiceDiscard),
            IconButton.outlined(
              key: const Key('play'),
              onPressed: _attachments.togglePlaying,
              tooltip: playing ? l.mobileVoiceStopListening : l.assistantVoiceListen,
              icon: Icon(playing ? Icons.stop : Icons.play_arrow),
            ),
            Expanded(
              child: LinearProgressIndicator(
                value: length == Duration.zero
                    ? 0
                    : ((step.position ?? Duration.zero).inMilliseconds / length.inMilliseconds).clamp(0, 1).toDouble(),
                minHeight: 6,
                borderRadius: BorderRadius.circular(3),
                backgroundColor: AppColors.of(context).muted,
              ),
            ),
            Text(_clock(length), style: _time),
            SendButton(
              key: const Key('sendSound'),
              label: isFile ? l.mobileAudioSend : l.mobileVoiceSend,
              onPressed: controller.canSend ? _attachments.transcribe : null,
            ),
          ],
        ),
      ],
    );
  }

  Widget _transcribing(BuildContext context, Transcribing step) => _Panel(
    children: [
      Row(
        spacing: 10,
        children: [
          const SizedBox(width: 4),
          SmallSpinner(color: AppColors.of(context).mutedForeground),
          Expanded(
            child: Semantics(liveRegion: true, child: Text(context.l.assistantVoiceTranscribing, style: _label)),
          ),
          StopButton(onPressed: controller.reconnecting ? null : controller.stop),
        ],
      ),
      if (step.sent < 1) LinearProgressIndicator(value: step.sent),
    ],
  );

  /// Nothing is asked before the colleague sends this text (FR-27).
  Widget _transcript(BuildContext context) {
    final l = context.l;
    final text = _attachments.transcript;
    return ListenableBuilder(
      listenable: text,
      builder: (context, _) {
        final tooLong = text.text.trim().characters.length > maxMessageLength;
        final sendable = controller.canSend && !tooLong && text.text.trim().isNotEmpty;
        return _Panel(
          name: l.mobileAudioTranscript,
          hint: l.mobileAudioTranscriptHint,
          children: [
            Semantics(
              label: l.mobileAudioTranscript,
              child: TextField(
                key: const Key('transcript'),
                controller: text,
                enabled: !controller.running,
                minLines: 2,
                maxLines: 6,
                keyboardType: TextInputType.multiline,
                textInputAction: TextInputAction.newline,
                enableIMEPersonalizedLearning: false,
                autofillHints: null,
                style: const TextStyle(fontSize: 16, height: 1.6),
                decoration: const InputDecoration(isDense: true),
              ),
            ),
            if (tooLong)
              StatusLine(tone: AlertTone.warn, icon: Icons.warning_amber, child: Text(l.assistantVoiceShorten)),
            Row(
              children: [
                OutlinedButton(
                  key: const Key('dropTranscript'),
                  onPressed: controller.running ? null : _attachments.drop,
                  child: Text(l.mobileQrCancel),
                ),
                const Spacer(),
                if (controller.running)
                  StopButton(onPressed: controller.reconnecting ? null : controller.stop)
                else
                  SendButton(
                    key: const Key('sendTranscript'),
                    label: l.assistantSend,
                    onPressed: sendable ? () => controller.send(text.text, withPhotos: true) : null,
                  ),
              ],
            ),
          ],
        );
      },
    );
  }

  Widget _bin(BuildContext context, String label) => IconButton(
    key: const Key('dropSound'),
    onPressed: _attachments.drop,
    tooltip: label,
    icon: const Icon(Icons.delete_outline),
  );

  /// A picked file is only let go, not deleted: no bin.
  Widget _close(BuildContext context) => IconButton(
    key: const Key('dropSound'),
    onPressed: _attachments.drop,
    tooltip: context.l.mobileAudioRemove,
    icon: const Icon(Icons.close),
  );

  static const _label = TextStyle(fontSize: 14, height: 1.6, fontWeight: FontWeight.w500);
  static const _time = TextStyle(fontSize: 13, fontFeatures: [FontFeature.tabularFigures()]);

  static String _clock(Duration time) {
    final seconds = time.inMilliseconds / Duration.millisecondsPerSecond;
    final whole = seconds.floor();
    return '${whole ~/ 60}:${(whole % 60).toString().padLeft(2, '0')}';
  }
}

class _Panel extends StatelessWidget {
  const _Panel({required this.children, this.name, this.hint});

  final String? name;
  final List<Widget> children;
  final String? hint;

  @override
  Widget build(BuildContext context) {
    final colors = AppColors.of(context);
    return Container(
      padding: const EdgeInsets.all(8),
      decoration: BoxDecoration(
        border: Border.all(color: colors.fieldBorder),
        borderRadius: BorderRadius.circular(22),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        spacing: 8,
        children: [
          if (name case final name?)
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 8),
              child: Row(
                spacing: 8,
                children: [
                  Icon(Icons.graphic_eq, size: 16, color: colors.primary),
                  Expanded(child: Text(name, style: VoiceBox._label)),
                ],
              ),
            ),
          ...children,
          if (hint case final hint?)
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 8),
              child: Text(hint, style: TextStyle(fontSize: 12, height: 1.6, color: colors.mutedForeground)),
            ),
        ],
      ),
    );
  }
}
