import 'package:permission_handler/permission_handler.dart';

/// The camera permission, for the QR scanner only (FR-11).
class CameraAccess {
  const CameraAccess();

  /// Asks if Android has not asked yet; true when the camera may be used.
  Future<bool> ensure() async => (await Permission.camera.request()).isGranted;

  Future<void> openPhoneSettings() async {
    await openAppSettings();
  }
}
