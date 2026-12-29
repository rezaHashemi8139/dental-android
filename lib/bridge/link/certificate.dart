// The server's certificate of a colleague's X25519 key: PeerCertificate and SignedPeerCertificate of the server's
// crypto.proto, and how the phone checks them (certificate.rs and pairing.rs of the desktop's crate `phone-protocol`).
import 'dart:convert';
import 'dart:typed_data';

import 'crypto.dart';
import 'link_error.dart';
import 'server_key.dart';

/// Prefix of what the server signs for a certificate, so its signature never passes for one of something else.
final _signatureContext = ascii.encode('dental/peer-certificate/v1');

const _invalid = LinkRefused('invalid certificate');

/// A UUID.
const _idLength = 16;

/// Who is logged in on a computer, signed by the server, or by a computer in demo mode for itself.
class PeerCertificate {
  const PeerCertificate({
    required this.publicKey,
    this.account,
    this.fullName = '',
    this.username = '',
    this.issuedAt = 0,
    this.expiresAt = 0,
    this.isDemo = false,
  });

  /// The colleague's X25519 key on that computer, 32 bytes.
  final Uint8List publicKey;

  /// Stands for this colleague on this installation of the clinic, whatever the key of the current login is; null when the
  /// certificate does not say.
  final String? account;
  final String fullName;

  /// The login name as stored; empty in certificates from before the field existed.
  final String username;

  /// Unix seconds; 0 when missing.
  final int issuedAt;
  final int expiresAt;

  /// Anyone can make such a certificate: the computer gets no password but the demo's.
  final bool isDemo;

  /// Stands for [publicKey]: the id of a computer in the list, and what a QR code carries.
  String get fingerprint => keyFingerprint(publicKey);

  /// Whether the password typed for [typed] may be sent to this computer at [now], in unix seconds (MC-5): the
  /// certificate is unexpired and names exactly this account. Usernames are ASCII, so nothing that only looks alike
  /// matches.
  bool mayGetPasswordOf(String typed, int now) =>
      expiresAt > now &&
      username.isNotEmpty &&
      username.codeUnits.every((unit) => unit < 0x80) &&
      _asciiLower(typed.trim()) == _asciiLower(username);
}

/// Dart's own `toLowerCase` also turns the Kelvin sign into an ASCII k.
String _asciiLower(String text) =>
    String.fromCharCodes([for (final unit in text.codeUnits) unit >= 0x41 && unit <= 0x5a ? unit + 0x20 : unit]);

/// The first 16 bytes of the SHA-256 of a certificate's key, in hex.
String keyFingerprint(List<int> publicKey) => hex(sha256(publicKey).sublist(0, 16));

/// The certificate in [signed], a serialized SignedPeerCertificate, if the server signed it, or if it is the demo's.
Future<PeerCertificate> openCertificate(List<int> serverKey, Uint8List signed) async {
  var certificate = Uint8List(0), signature = Uint8List(0);
  _readFields(signed, (field, value) {
    if (field == 1) certificate = _bytes(value);
    if (field == 2) signature = _bytes(value);
  });
  final message = concat([_signatureContext, certificate]);
  final isDemo = !await verifySignature(serverKey, message, signature);
  if (isDemo && !await verifySignature(demoKey(), message, signature)) throw _invalid;

  var publicKey = Uint8List(0);
  // The clinic, the installation and the user.
  final ids = List.filled(3, Uint8List(0));
  var fullName = '', username = '';
  var issuedAt = 0, expiresAt = 0;
  _readFields(certificate, (field, value) {
    switch (field) {
      case 1 || 2 || 3:
        ids[field - 1] = _bytes(value);
      case 4:
        fullName = _text(value);
      case 5:
        publicKey = Uint8List.fromList(_bytes(value));
      case 6:
        issuedAt = _seconds(value);
      case 7:
        expiresAt = _seconds(value);
      case 8:
        username = _text(value);
    }
  });
  if (publicKey.length != keyLength || (isDemo && username != demoUsername)) throw _invalid;
  return PeerCertificate(
    publicKey: publicKey,
    account: ids.every((id) => id.length == _idLength) ? ids.map(hex).join('.') : null,
    fullName: fullName,
    username: username,
    issuedAt: issuedAt,
    expiresAt: expiresAt,
    isDemo: isDemo,
  );
}

// Protocol Buffers, as much of it as these messages need.

/// Calls [field] with the number and value of every field: an int for a varint, bytes for the rest.
void _readFields(Uint8List message, void Function(int number, Object value) field) {
  var at = 0;

  int varint() {
    var value = 0;
    for (var shift = 0; shift < 70; shift += 7) {
      if (at >= message.length) throw _invalid;
      final byte = message[at++];
      value |= (byte & 0x7f) << shift;
      if (byte < 0x80) return value;
    }
    throw _invalid;
  }

  Uint8List take(int length) {
    if (length < 0 || length > message.length - at) throw _invalid;
    return Uint8List.sublistView(message, at, at += length);
  }

  while (at < message.length) {
    final key = varint();
    final number = key >> 3;
    if (number <= 0) throw _invalid;
    field(number, switch (key & 7) {
      0 => varint(),
      1 => take(8),
      2 => take(varint()),
      5 => take(4),
      _ => throw _invalid,
    });
  }
}

Uint8List _bytes(Object value) => value is Uint8List ? value : throw _invalid;

String _text(Object value) {
  try {
    return utf8.decode(_bytes(value));
  } on FormatException {
    throw _invalid;
  }
}

/// The seconds of a google.protobuf.Timestamp.
int _seconds(Object value) {
  var seconds = 0;
  _readFields(_bytes(value), (field, value) {
    if (field == 1) seconds = value is int ? value : throw _invalid;
  });
  return seconds;
}
