import 'package:material_ui/material_ui.dart';

import '../app_controller.dart';
import '../theme/app_theme.dart';
import 'common.dart';

/// A question over the screen that asks it. Not a page or dialog of its own, which could outlive the content
/// it names (FR-19, FR-29f). A tap outside, like the back button, is «انصراف».
class Question extends StatelessWidget {
  const Question({
    super.key,
    required this.title,
    required this.children,
    required this.confirm,
    required this.onConfirm,
    required this.onCancel,
    this.cancel,
    this.danger = false,
    this.working = false,
  });

  final String title;
  final List<Widget> children;
  final String confirm;

  /// Null while it cannot be done.
  final VoidCallback? onConfirm;
  final VoidCallback onCancel;

  /// In place of «انصراف». Then a tap outside is no answer.
  final String? cancel;
  final bool danger;

  /// The answer is being carried out.
  final bool working;

  @override
  Widget build(BuildContext context) {
    final colors = AppColors.of(context);
    return BlockSemantics(
      child: FocusScope(
        child: Stack(
          children: [
            Positioned.fill(
              child: GestureDetector(
                behavior: HitTestBehavior.opaque,
                onTap: working || cancel != null ? null : onCancel,
                child: const ColoredBox(color: Color(0x80000000)),
              ),
            ),
            SafeArea(
              child: Center(
                child: Padding(
                  padding: const EdgeInsets.all(16),
                  child: ConstrainedBox(
                    constraints: const BoxConstraints(maxWidth: 380),
                    child: Semantics(
                      scopesRoute: true,
                      explicitChildNodes: true,
                      namesRoute: true,
                      label: title,
                      child: Material(
                        color: colors.card,
                        elevation: 12,
                        borderRadius: BorderRadius.circular(18),
                        child: Padding(
                          padding: const EdgeInsets.all(20),
                          child: Column(
                            mainAxisSize: MainAxisSize.min,
                            crossAxisAlignment: CrossAxisAlignment.stretch,
                            spacing: 12,
                            children: [
                              Text(
                                title,
                                style: const TextStyle(fontSize: 18, height: 1.5, fontWeight: FontWeight.w600),
                              ),
                              // Large text scrolls; the buttons stay in sight.
                              Flexible(
                                child: SingleChildScrollView(
                                  child: Column(
                                    crossAxisAlignment: CrossAxisAlignment.stretch,
                                    spacing: 12,
                                    children: children,
                                  ),
                                ),
                              ),
                              Row(
                                spacing: 10,
                                children: [
                                  Expanded(child: _confirmButton()),
                                  Expanded(
                                    child: OutlinedButton(
                                      key: const Key('cancelQuestion'),
                                      autofocus: true,
                                      style: OutlinedButton.styleFrom(minimumSize: const Size.fromHeight(48)),
                                      onPressed: working ? null : onCancel,
                                      child: Text(cancel ?? context.l.mobileQrCancel),
                                    ),
                                  ),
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
            ),
          ],
        ),
      ),
    );
  }

  Widget _confirmButton() => FilledButton(
    key: const Key('confirmQuestion'),
    style: FilledButton.styleFrom(
      minimumSize: const Size.fromHeight(48),
      backgroundColor: danger ? AppColors.danger : null,
    ),
    onPressed: working ? null : onConfirm,
    child: working ? const SmallSpinner(color: AppColors.onBrand) : Text(confirm, textAlign: TextAlign.center),
  );
}

/// A sheet from the bottom of the screen that opened it. Not a page of its own, like [Question]. A tap outside, like
/// the back button, closes it.
class BottomPanel extends StatelessWidget {
  const BottomPanel({
    super.key,
    required this.title,
    required this.children,
    required this.closeKey,
    required this.closeLabel,
    required this.onClose,
  });

  final String title;
  final List<Widget> children;
  final Key closeKey;
  final String closeLabel;
  final VoidCallback onClose;

  @override
  Widget build(BuildContext context) => BlockSemantics(
    child: FocusScope(
      autofocus: true,
      child: Stack(
        children: [
          Positioned.fill(
            child: GestureDetector(
              behavior: HitTestBehavior.opaque,
              onTap: onClose,
              child: const ColoredBox(color: Color(0x80000000)),
            ),
          ),
          Align(
            alignment: Alignment.bottomCenter,
            child: Semantics(
              scopesRoute: true,
              explicitChildNodes: true,
              namesRoute: true,
              label: title,
              child: Material(
                color: AppColors.of(context).card,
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
                          child: Text(title, style: const TextStyle(fontSize: 15, fontWeight: FontWeight.w600)),
                        ),
                        ...children,
                        const SizedBox(height: 6),
                        OutlinedButton(key: closeKey, onPressed: onClose, child: Text(closeLabel)),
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
      children: [StatusLine(tone: AlertTone.warn, icon: Icons.warning_amber, child: Text(l.mobileChatsCardCloses))],
    );
  }
}
