import 'package:material_ui/material_ui.dart';

import '../app_controller.dart';
import '../theme/app_theme.dart';
import '../widgets/common.dart';

/// The camera permission is refused: no computer was asked for a code (AC-16).
class CameraDeniedScreen extends StatelessWidget {
  const CameraDeniedScreen({super.key, required this.controller});

  final AppController controller;

  @override
  Widget build(BuildContext context) {
    final l = context.l;
    final colors = AppColors.of(context);
    return Scaffold(
      body: SafeArea(
        child: Column(
          children: [
            SubHeader(title: l.mobileConnectQrLogin, onBack: controller.openQrList),
            Expanded(
              child: Center(
                child: SingleChildScrollView(
                  padding: const EdgeInsets.all(20),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    spacing: 12,
                    children: [
                      Center(
                        child: Container(
                          width: 64,
                          height: 64,
                          decoration: BoxDecoration(color: colors.muted, borderRadius: BorderRadius.circular(20)),
                          child: Icon(Icons.no_photography_outlined, size: 30, color: colors.mutedForeground),
                        ),
                      ),
                      Text(
                        l.mobileQrCameraTitle,
                        textAlign: TextAlign.center,
                        style: const TextStyle(fontSize: 19, fontWeight: FontWeight.w600),
                      ),
                      Text(l.mobileQrCameraText, textAlign: TextAlign.center, style: const TextStyle(height: 1.8)),
                      Text(
                        l.mobileQrCameraAlternative,
                        textAlign: TextAlign.center,
                        style: TextStyle(fontSize: 14, height: 1.7, color: colors.mutedForeground),
                      ),
                      FilledButton.icon(
                        style: FilledButton.styleFrom(minimumSize: const Size.fromHeight(48)),
                        onPressed: controller.camera.openPhoneSettings,
                        icon: const Icon(Icons.settings_outlined, size: 18),
                        label: Text(l.mobileQrPhoneSettings),
                      ),
                      OutlinedButton(
                        style: OutlinedButton.styleFrom(minimumSize: const Size.fromHeight(48)),
                        onPressed: controller.backToConnect,
                        child: Text(l.mobileConnectPasswordLogin),
                      ),
                    ],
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
