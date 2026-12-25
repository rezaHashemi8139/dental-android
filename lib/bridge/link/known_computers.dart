// The computers that know this phone. After a login with the password the computer gives the phone a key; only with it does
// it show a QR code the next time. A key belongs to one colleague on one installation, and is sent to no other: which one a
// computer is, the server signed in its certificate. Keys are never printed, and never reach the screens.
import 'dart:convert';
import 'dart:typed_data';

import '../../platform/phone_keys.dart';
import 'certificate.dart';
import 'crypto.dart';
import 'link.dart';

/// More than a colleague ever uses; the oldest goes first.
const _maxKnown = 32;
const _maxName = 64;
const _idLabel = 'dental/phone/v1/id:';

class KnownComputers {
  KnownComputers([this._phone = const PhoneKeys()]);

  final PhoneKeys _phone;

  /// The key of each [PeerCertificate.account], the oldest first.
  Map<String, String>? _keys;

  /// Changes are made one after the other.
  Future<void> _last = Future.value();

  /// The key for the colleague of [certificate] on that computer; null: it does not know this phone.
  Future<String?> keyFor(PeerCertificate certificate) async {
    await _last;
    return (await _read())[certificate.account];
  }

  /// The computer of [certificate] gave this phone [key]. When the phone cannot keep it, it serves until the app closes.
  Future<void> remember(PeerCertificate certificate, String key) => _change(certificate, (keys, account) {
    keys
      ..remove(account)
      ..[account] = key;
    while (keys.length > _maxKnown) {
      keys.remove(keys.keys.first);
    }
  });

  /// The computer of [certificate] does not know [key] any more. A newer one stays.
  Future<void> forget(PeerCertificate certificate, String key) => _change(certificate, (keys, account) {
    if (keys[account] == key) keys.remove(account);
  });

  /// How this phone describes itself, so that the computer can tell whether it was here before. The id is a hash of Android's,
  /// null when Android gives none. It proves nothing, as any app could send it: only the key does.
  Future<Json> phone() async {
    var facts = const <String, String?>{};
    try {
      facts = await _phone.device();
    } catch (_) {}
    String short(String? text) => String.fromCharCodes((text ?? '').trim().runes.take(_maxName));
    final id = facts['id'] ?? '';
    return {
      'id': id.isEmpty ? null : hex(sha256(utf8.encode('$_idLabel$id'))),
      'name': short(facts['name']),
      'model': short(facts['model']),
    };
  }

  Future<void> _change(PeerCertificate certificate, void Function(Map<String, String> keys, String account) change) {
    final account = certificate.account;
    if (account == null) return Future.value();
    return _last = _last.then((_) async {
      final keys = await _read();
      change(keys, account);
      try {
        await _phone.write(utf8.encode(jsonEncode(keys)));
      } catch (_) {}
    });
  }

  Future<Map<String, String>> _read() async => _keys ??= await _kept();

  /// Anything unreadable counts as nothing: the colleague logs in with the password again.
  Future<Map<String, String>> _kept() async {
    try {
      final Uint8List? bytes = await _phone.read();
      if (bytes == null) return {};
      return (jsonDecode(utf8.decode(bytes)) as Map<String, dynamic>).cast<String, String>().map(MapEntry.new);
    } catch (_) {
      return {};
    }
  }
}

/// Whether [key] has the form of a computer's key: 32 bytes in lower-case hex.
bool isPhoneKey(String key) => RegExp(r'^[0-9a-f]{64}$').hasMatch(key);
