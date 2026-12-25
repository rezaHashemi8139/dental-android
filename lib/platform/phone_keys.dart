import 'package:flutter/services.dart';

/// The one thing the app keeps on the phone: the keys it asks computers for a QR code with, as bytes that only this phone can
/// open. The phone's side is PhoneKeys.kt; what the bytes hold is lib/bridge/link/known_computers.dart.
class PhoneKeys {
  const PhoneKeys();

  static const _channel = MethodChannel('ir.dental.mobile/keys');

  /// Null: nothing is kept. Throws when the phone cannot say.
  Future<Uint8List?> read() => _channel.invokeMethod<Uint8List>('read');

  /// Replaces what is kept.
  Future<void> write(Uint8List bytes) => _channel.invokeMethod<void>('write', bytes);

  /// `id`: Android's own id of this phone for this app, the same after a new installation; `name`: what its owner called it;
  /// `model`: its maker and model. What Android does not say is null.
  Future<Map<String, String?>> device() async => await _channel.invokeMapMethod<String, String?>('device') ?? const {};
}
