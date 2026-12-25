import 'package:material_ui/material_ui.dart';

import '../app_controller.dart';
import '../theme/app_theme.dart';
import 'common.dart';
import 'question.dart' show BottomPanel;

/// «تنظیمات»: which computer (FR-6), the ways out of this conversation, and what the assistant does.
class SettingsSheet extends StatelessWidget {
  const SettingsSheet({super.key, required this.controller});

  final AppController controller;

  @override
  Widget build(BuildContext context) {
    final l = context.l;
    final colors = AppColors.of(context);
    final session = controller.session!;
    final small = TextStyle(fontSize: 12, height: 1.7, color: colors.mutedForeground);
    Widget choice(String key, IconData icon, String title, VoidCallback? onTap) => ListTile(
      key: Key(key),
      dense: true,
      enabled: onTap != null,
      leading: Icon(icon, size: 22, color: onTap == null ? null : colors.primary),
      title: Text(title, style: const TextStyle(fontSize: 15, fontWeight: FontWeight.w500)),
      onTap: () {
        controller.closeSettings();
        onTap!();
      },
    );
    return BottomPanel(
      title: l.mobileAssistantSettings,
      closeKey: const Key('closeSettings'),
      closeLabel: l.assistantAccessClose,
      onClose: controller.closeSettings,
      children: [
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: 8),
          child: HostnameMessage(
            (name) => l.mobileAssistantConnectedTo(computer: name),
            session.hostname,
            style: small,
            maxLines: 1,
          ),
        ),
        choice('chats', Icons.history, l.mobileChatsOpen, controller.reconnecting ? null : controller.openChats),
        choice(
          'newConversation',
          Icons.add_comment_outlined,
          l.assistantNewConversation,
          controller.canLeave && !controller.chat.isEmpty ? controller.newConversation : null,
        ),
        choice(
          'sendFile',
          Icons.upload_file_outlined,
          l.mobileFilesSend,
          controller.reconnecting || controller.files.isSending ? null : controller.files.send,
        ),
        choice('disconnect', Icons.power_off_outlined, l.mobileAssistantDisconnect, controller.disconnect),
        const Divider(),
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            spacing: 6,
            children: [
              Text(l.mobileAssistantWelcomeText, style: small),
              if (controller.media.photos > 0 && controller.media.voice)
                Text(l.mobileAssistantWelcomeMedia, style: small),
              HostnameMessage((name) => l.mobileAssistantWelcomeWhere(computer: name), session.hostname, style: small),
            ],
          ),
        ),
      ],
    );
  }
}
