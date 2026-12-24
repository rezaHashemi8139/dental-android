/// The part of permission_handler the app uses. Every permission is refused, and nothing opens.
enum Permission {
  camera,
  microphone;

  Future<PermissionStatus> request() async => PermissionStatus.denied;
}

enum PermissionStatus {
  granted,
  denied;

  bool get isGranted => this == granted;

  bool get isPermanentlyDenied => false;
}

Future<bool> openAppSettings() async => false;
