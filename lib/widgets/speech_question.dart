import 'package:material_ui/material_ui.dart';

import '../app_controller.dart';
import '../theme/app_theme.dart';
import 'common.dart';
import 'file_panel.dart' show fileSize;
import 'question.dart';

/// Before a recording: whether the computer may download what turns speech into text, and how far it is. The download goes
/// on when this is closed.
class SpeechQuestion extends StatelessWidget {
  const SpeechQuestion({super.key, required this.controller});

  final AppController controller;

  @override
  Widget build(BuildContext context) {
    final speech = controller.media.speech;
    final offer = speech?.offer;
    if (speech == null || offer == null) return const SizedBox.shrink();
    final l = context.l;
    final percent = controller.speechDownload;
    final failure = controller.speechFailure;
    final size = fileSize(l, offer.size);
    return Question(
      title: speech.installed ? l.speechModelUpdateTitle : l.speechModelTitle,
      confirm: percent == null ? l.speechModelDownload : l.speechModelDownloading(percent: '$percent'),
      onConfirm: controller.canInstallSpeech ? controller.installSpeech : null,
      cancel: percent == null ? l.speechModelLater : l.speechModelClose,
      onCancel: controller.closeSpeechOffer,
      children: [
        HostnameMessage(
          (name) => speech.installed
              ? l.mobileSpeechUpdateDescription(computer: name, size: size)
              : l.mobileSpeechDescription(computer: name, size: size),
          controller.session!.hostname,
          style: const TextStyle(height: 1.7),
        ),
        if (percent != null) ...[
          ExcludeSemantics(
            child: LinearProgressIndicator(value: percent / 100, borderRadius: BorderRadius.circular(4)),
          ),
          Text(
            l.speechModelBackground,
            style: TextStyle(fontSize: 13, height: 1.7, color: AppColors.of(context).mutedForeground),
          ),
        ] else if (failure != null)
          StatusLine(
            tone: AlertTone.error,
            icon: Icons.error_outline,
            child: Text(context.message(failure.key, failure.values)),
          ),
      ],
    );
  }
}
