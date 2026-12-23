import 'package:material_ui/material_ui.dart';

import '../app_controller.dart';
import '../bridge/bridge_client.dart';
import '../theme/app_theme.dart';
import '../widgets/common.dart';
import 'connect_screen.dart' show versionMessage;

/// Method b: which computer shows its code (Flow B; FR-10).
class QrListScreen extends StatelessWidget {
  const QrListScreen({super.key, required this.controller});

  final AppController controller;

  @override
  Widget build(BuildContext context) {
    final l = context.l;
    final colors = AppColors.of(context);
    return Scaffold(
      body: SafeArea(
        child: Column(
          children: [
            SubHeader(title: l.mobileConnectQrLogin, onBack: controller.backToConnect),
            Expanded(
              child: ListView(
                padding: const EdgeInsets.fromLTRB(16, 18, 16, 16),
                children: [
                  Text(l.mobileQrChoose, style: const TextStyle(fontSize: 19, fontWeight: FontWeight.w600)),
                  const SizedBox(height: 6),
                  Text(l.mobileQrListHint, style: TextStyle(fontSize: 14, height: 1.7, color: colors.mutedForeground)),
                  const SizedBox(height: 14),
                  if (controller.qrMessage case final message?) ...[
                    _QrMessageBox(message: message),
                    const SizedBox(height: 14),
                  ],
                  ..._computers(context),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }

  List<Widget> _computers(BuildContext context) {
    final l = context.l;
    final searchAgain = SearchAgainButton(onPressed: controller.searchAgain);
    return switch (controller.discovery.status) {
      DiscoveryStatus.searching => [_LoadingRows(label: l.mobileConnectSearching)],
      DiscoveryStatus.noComputer => [
        AlertBox(
          tone: AlertTone.warn,
          icon: Icons.wifi_off,
          title: l.mobileErrorsNoComputer,
          lines: [l.mobileErrorsNoComputerHint],
          action: searchAgain,
        ),
      ],
      DiscoveryStatus.otherVersion => [
        AlertBox(
          tone: AlertTone.warn,
          icon: Icons.info_outline,
          title: versionMessage(l, controller.discovery.otherVersion),
          action: searchAgain,
        ),
      ],
      // Verified computers may exist without one whose role allows the phone: the list is empty all the same.
      DiscoveryStatus.noAccount || DiscoveryStatus.found when controller.discovery.computers.isEmpty => [
        AlertBox(
          tone: AlertTone.warn,
          icon: Icons.desktop_windows_outlined,
          title: l.mobileErrorsNoAccount,
          lines: [l.mobileErrorsSignInFirst],
          action: searchAgain,
        ),
      ],
      DiscoveryStatus.noAccount || DiscoveryStatus.found => [
        for (final computer in controller.discovery.computers) ...[
          _ComputerRow(
            key: ValueKey(computer.id),
            computer: computer,
            onTap: controller.requestingQr ? null : () => controller.pickComputer(computer),
          ),
          const SizedBox(height: 8),
        ],
        Center(
          child: TextButton.icon(
            onPressed: controller.searchAgain,
            icon: const Icon(Icons.refresh, size: 18),
            label: Text(l.mobileConnectSearchAgain),
          ),
        ),
      ],
    };
  }
}

class _QrMessageBox extends StatelessWidget {
  const _QrMessageBox({required this.message});

  final QrListMessage message;

  @override
  Widget build(BuildContext context) {
    final l = context.l;
    return switch (message) {
      QrListMessage.stale => AlertBox(tone: AlertTone.info, icon: Icons.refresh, title: l.mobileQrStale),
      QrListMessage.expired => AlertBox(
        tone: AlertTone.warn,
        icon: Icons.schedule,
        title: l.mobileErrorsQrInvalid,
        lines: [l.mobileQrPickAgain],
      ),
      QrListMessage.cancelledOnComputer => AlertBox(
        tone: AlertTone.warn,
        icon: Icons.schedule,
        title: l.mobileErrorsQrCancelled,
      ),
      QrListMessage.busy => AlertBox(tone: AlertTone.warn, icon: Icons.schedule, title: l.mobileErrorsQrBusy),
      QrListMessage.failed => AlertBox(
        tone: AlertTone.error,
        icon: Icons.error_outline,
        title: l.mobileErrorsUnexpected,
      ),
    };
  }
}

/// The colleague's full name first, the Windows hostname under it.
class _ComputerRow extends StatelessWidget {
  const _ComputerRow({super.key, required this.computer, required this.onTap});

  final Computer computer;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    final colors = AppColors.of(context);
    final shape = RoundedRectangleBorder(
      borderRadius: BorderRadius.circular(14),
      side: BorderSide(color: colors.foreground.withValues(alpha: 0.16)),
    );
    return Material(
      color: colors.card,
      shape: shape,
      child: InkWell(
        customBorder: shape,
        onTap: onTap,
        child: Container(
          constraints: const BoxConstraints(minHeight: 68),
          padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
          child: Row(
            children: [
              ExcludeSemantics(
                child: CircleAvatar(
                  radius: 20,
                  backgroundColor: AppColors.brandEnd,
                  foregroundColor: AppColors.onBrand,
                  child: Text(
                    computer.fullName.characters.firstOrNull ?? '',
                    style: const TextStyle(fontWeight: FontWeight.w600),
                  ),
                ),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      computer.fullName,
                      style: const TextStyle(fontSize: 15, fontWeight: FontWeight.w600, height: 1.5),
                    ),
                    Row(
                      spacing: 6,
                      children: [
                        Icon(Icons.desktop_windows_outlined, size: 14, color: colors.mutedForeground),
                        Flexible(
                          child: HostnameText(
                            computer.hostname,
                            style: TextStyle(fontSize: 13, height: 1.6, color: colors.mutedForeground),
                          ),
                        ),
                      ],
                    ),
                  ],
                ),
              ),
              Icon(Icons.chevron_right, color: colors.mutedForeground),
            ],
          ),
        ),
      ),
    );
  }
}

/// Three grey rows while the search runs.
class _LoadingRows extends StatelessWidget {
  const _LoadingRows({required this.label});

  final String label;

  static const _rows = 3;

  @override
  Widget build(BuildContext context) {
    final colors = AppColors.of(context);
    Widget bar(double width, double height) => Container(
      width: width,
      height: height,
      decoration: BoxDecoration(color: colors.muted, borderRadius: BorderRadius.circular(height)),
    );
    return Semantics(
      liveRegion: true,
      label: label,
      child: Column(
        children: [
          for (var i = 0; i < _rows; i++)
            Container(
              height: 68,
              margin: const EdgeInsets.only(bottom: 8),
              padding: const EdgeInsets.symmetric(horizontal: 14),
              decoration: BoxDecoration(
                border: Border.all(color: colors.border),
                borderRadius: BorderRadius.circular(14),
              ),
              child: Row(
                children: [
                  bar(40, 40),
                  const SizedBox(width: 12),
                  Column(
                    mainAxisAlignment: MainAxisAlignment.center,
                    crossAxisAlignment: CrossAxisAlignment.start,
                    spacing: 8,
                    children: [bar(150, 14), bar(110, 12)],
                  ),
                ],
              ),
            ),
        ],
      ),
    );
  }
}
