import 'package:flutter/services.dart';
import 'package:flutter_zxing/scanner.dart';
import 'package:material_ui/material_ui.dart';

import '../app_controller.dart';
import '../theme/app_theme.dart';
import '../widgets/common.dart';

/// Builds the camera view, which calls `onText` for each code it reads. Replaced in tests.
typedef CameraViewBuilder = Widget Function(ValueChanged<String> onText);

/// Scans the code on the chosen computer (FR-11..FR-13). Always dark. A code of another computer keeps the
/// scanner open (AC-64).
class ScannerScreen extends StatelessWidget {
  const ScannerScreen({super.key, required this.controller, this.cameraView = QrCameraView.new});

  final AppController controller;
  final CameraViewBuilder cameraView;

  static const _finderSize = 236.0;
  static const _soft = Color(0xFFE5E5E5);

  @override
  Widget build(BuildContext context) {
    final l = context.l;
    final computer = controller.qrComputer;
    final read = controller.scanState == ScanState.read;
    return AnnotatedRegion<SystemUiOverlayStyle>(
      value: SystemUiOverlayStyle.light,
      child: Scaffold(
        backgroundColor: AppColors.scannerBackground,
        body: DefaultTextStyle.merge(
          style: const TextStyle(color: AppColors.scannerText),
          child: Stack(
            fit: StackFit.expand,
            children: [
              cameraView(controller.submitScan),
              const IgnorePointer(child: ColoredBox(color: Color(0x47000000))),
              SafeArea(
                child: Column(
                  children: [
                    Align(
                      alignment: AlignmentDirectional.centerStart,
                      child: IconButton(
                        onPressed: controller.cancelScan,
                        tooltip: l.mobileQrBack,
                        color: AppColors.scannerText,
                        icon: const Icon(Icons.arrow_back),
                      ),
                    ),
                    Expanded(
                      child: Center(
                        child: SingleChildScrollView(
                          padding: const EdgeInsets.symmetric(horizontal: 24),
                          child: Column(
                            children: [
                              if (computer != null) _where(context, computer.hostname, computer.fullName),
                              const SizedBox(height: 16),
                              Text(
                                l.mobileQrScanTitle,
                                textAlign: TextAlign.center,
                                style: const TextStyle(fontSize: 19, fontWeight: FontWeight.w600, height: 1.5),
                              ),
                              const SizedBox(height: 14),
                              Semantics(
                                label: l.mobileQrViewfinder,
                                image: true,
                                child: CustomPaint(
                                  size: const Size.square(_finderSize),
                                  painter: _FinderPainter(ok: read),
                                  child: SizedBox.square(
                                    dimension: _finderSize,
                                    child: read
                                        ? const Center(
                                            child: CircleAvatar(
                                              radius: 32,
                                              backgroundColor: AppColors.scannerOk,
                                              child: Icon(Icons.check, size: 34, color: AppColors.scannerText),
                                            ),
                                          )
                                        : null,
                                  ),
                                ),
                              ),
                              const SizedBox(height: 16),
                              if (computer != null) _hint(context, computer.hostname),
                            ],
                          ),
                        ),
                      ),
                    ),
                    Padding(
                      padding: const EdgeInsets.fromLTRB(20, 12, 20, 12),
                      child: OutlinedButton(
                        key: const Key('cancelScan'),
                        style: OutlinedButton.styleFrom(
                          minimumSize: const Size.fromHeight(48),
                          foregroundColor: AppColors.scannerText,
                          backgroundColor: const Color(0x40000000),
                          side: const BorderSide(color: Color(0x73FFFFFF)),
                        ),
                        onPressed: read ? null : controller.cancelScan,
                        child: Text(l.mobileQrCancel, style: const TextStyle(fontSize: 16)),
                      ),
                    ),
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  /// Which computer to look at comes first (AC-72).
  Widget _where(BuildContext context, String hostname, String fullName) => Semantics(
    liveRegion: true,
    child: Container(
      width: double.infinity,
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
      decoration: BoxDecoration(color: const Color(0x3DFFFFFF), borderRadius: BorderRadius.circular(14)),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const Padding(
            padding: EdgeInsets.only(top: 2),
            child: Icon(Icons.desktop_windows_outlined, size: 20, color: AppColors.scannerText),
          ),
          const SizedBox(width: 10),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                HostnameMessage(
                  (name) => context.l.mobileQrShownOn(computer: name),
                  hostname,
                  style: const TextStyle(fontSize: 14, height: 1.7, fontWeight: FontWeight.w600),
                ),
                Text(fullName, style: const TextStyle(fontSize: 13, height: 1.6, color: _soft)),
              ],
            ),
          ),
        ],
      ),
    ),
  );

  Widget _hint(BuildContext context, String hostname) {
    final l = context.l;
    const style = TextStyle(fontSize: 14, height: 1.7, color: _soft);
    return Semantics(
      liveRegion: true,
      child: switch (controller.scanState) {
        ScanState.scanning => Text(l.mobileQrScanHint, textAlign: TextAlign.center, style: style),
        ScanState.read => Row(
          mainAxisAlignment: MainAxisAlignment.center,
          spacing: 8,
          children: [
            const SmallSpinner(color: _soft),
            Flexible(child: Text(l.mobileQrRead, style: style)),
          ],
        ),
        ScanState.wrongComputer => Container(
          constraints: const BoxConstraints(maxWidth: 320),
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
          decoration: const BoxDecoration(
            color: AppColors.scannerWarnBackground,
            border: BorderDirectional(start: BorderSide(color: AppColors.amber, width: 4)),
          ),
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            spacing: 8,
            children: [
              const Padding(
                padding: EdgeInsets.only(top: 4),
                child: Icon(Icons.warning_amber, size: 16, color: AppColors.scannerWarnForeground),
              ),
              Expanded(
                child: HostnameMessage(
                  (name) => l.mobileQrWrongComputer(computer: name),
                  hostname,
                  style: style.copyWith(color: AppColors.scannerWarnForeground, fontWeight: FontWeight.w500),
                ),
              ),
            ],
          ),
        ),
      },
    );
  }
}

/// The four corners of the frame.
class _FinderPainter extends CustomPainter {
  const _FinderPainter({required this.ok});

  final bool ok;

  static const _okColor = Color(0xFF34D399);
  static const _corner = 44.0;
  static const _radius = 20.0;

  @override
  void paint(Canvas canvas, Size size) {
    final paint = Paint()
      ..color = ok ? _okColor : AppColors.scannerText
      ..style = PaintingStyle.stroke
      ..strokeWidth = 4
      ..strokeCap = StrokeCap.round;
    final corner = Path()
      ..moveTo(0, _corner)
      ..lineTo(0, _radius)
      ..arcToPoint(const Offset(_radius, 0), radius: const Radius.circular(_radius))
      ..lineTo(_corner, 0);
    for (final (x, y) in const [(1.0, 1.0), (-1.0, 1.0), (1.0, -1.0), (-1.0, -1.0)]) {
      canvas
        ..save()
        ..translate(x > 0 ? 0 : size.width, y > 0 ? 0 : size.height)
        ..scale(x, y)
        ..drawPath(corner, paint)
        ..restore();
    }
  }

  @override
  bool shouldRepaint(_FinderPainter old) => old.ok != ok;
}

/// The camera preview with zxing-cpp behind it: QR codes only, from the whole picture. Nothing is saved.
class QrCameraView extends StatefulWidget {
  const QrCameraView(this.onText, {super.key});

  final ValueChanged<String> onText;

  @override
  State<QrCameraView> createState() => _QrCameraViewState();
}

class _QrCameraViewState extends State<QrCameraView> {
  final _scanner = ScannerController(formats: const {BarcodeFormat.qrCode}, scanWindow: const ScanWindow.full());

  @override
  void dispose() {
    _scanner.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => BarcodeScanner(
    controller: _scanner,
    onDetect: (capture) => widget.onText(capture.barcode.text),
    overlayBuilder: (_, _) => const SizedBox.shrink(),
    placeholderBuilder: (_) => const ColoredBox(color: AppColors.scannerBackground),
    errorBuilder: (context, _) => Align(
      alignment: Alignment.bottomCenter,
      child: Padding(
        padding: const EdgeInsets.fromLTRB(20, 0, 20, 96),
        child: Text(
          context.l.mobileQrCameraFailed,
          textAlign: TextAlign.center,
          style: const TextStyle(color: AppColors.scannerText, height: 1.7),
        ),
      ),
    ),
  );
}
