// Keys, the server's signature and the encryption of a link, as the desktop's crate `phone-protocol` (crypto.rs) has them.
// test/link/crypto_test.dart holds the desktop's fixed vectors (src-tauri/src/protocol_vectors.rs): both sides must give
// the same bytes.
//
// Keys are overwritten when they are done with, as far as Dart allows: its garbage collector may have moved a copy before.
import 'dart:math';
import 'dart:typed_data';

import 'package:cryptography/cryptography.dart'
    show KeyPairType, Mac, SecretKeyData, Signature, SimpleKeyPair, SimplePublicKey;
import 'package:cryptography/dart.dart';

import 'link_error.dart';

const keyLength = 32;
const _nonceLength = 24;
const _macLength = 16;

final _random = Random.secure();

/// From the system's generator.
Uint8List randomBytes(int length) {
  final bytes = Uint8List(length);
  for (var i = 0; i < length; i++) {
    bytes[i] = _random.nextInt(256);
  }
  return bytes;
}

void wipe(Uint8List bytes) => bytes.fillRange(0, bytes.length, 0);

Uint8List sha256(List<int> data) => Uint8List.fromList(const DartSha256().hashSync(data).bytes);

Uint8List concat(List<List<int>> parts) {
  final builder = BytesBuilder(copy: false);
  parts.forEach(builder.add);
  return builder.takeBytes();
}

String hex(List<int> bytes) => [for (final byte in bytes) byte.toRadixString(16).padLeft(2, '0')].join();

/// An X25519 key pair.
class KeyPair {
  KeyPair._(this._pair, this.public);

  static Future<KeyPair> generate() async {
    final secret = randomBytes(keyLength);
    try {
      return await fromSecret(secret);
    } finally {
      wipe(secret);
    }
  }

  static Future<KeyPair> fromSecret(List<int> secret) async {
    final pair = await const DartX25519().newKeyPairFromSeed(secret);
    return KeyPair._(pair, Uint8List.fromList((await pair.extractPublicKey()).bytes));
  }

  final SimpleKeyPair _pair;
  final Uint8List public;

  /// X25519 with [public]; refuses a key that would make the result predictable (low order), which gives only zeros.
  Future<Uint8List> agree(List<int> public) async {
    if (public.length != keyLength) throw const LinkRefused('invalid public key');
    final shared = await const DartX25519().sharedSecretKey(
      keyPair: _pair,
      remotePublicKey: SimplePublicKey(public, type: KeyPairType.x25519),
    );
    final bytes = Uint8List.fromList(await shared.extractBytes());
    if (bytes.fold(0, (all, byte) => all | byte) == 0) throw const LinkRefused('invalid public key');
    return bytes;
  }
}

/// Whether [signature] of [message] is one of the Ed25519 key [publicKey].
///
/// The package refuses points that do not decode and an `s` of the group's order or more. Its last step (2.9.0) compares
/// only the x of the two points, so it would also take `s·B = T − (R + h·A)`, with T the point of order 2. That is no way
/// to forge one: such a pair satisfies `8(−s)·B = 8R + 8h·A` with the same h, which is Ed25519's own cofactored check, and
/// finding one is as hard as any forgery.
Future<bool> verifySignature(List<int> publicKey, List<int> message, List<int> signature) async {
  if (publicKey.length != keyLength || signature.length != 64) return false;
  final key = SimplePublicKey(publicKey, type: KeyPairType.ed25519);
  return DartEd25519(sha512: const DartSha512()).verify(message, signature: Signature(signature, publicKey: key));
}

/// The keys of the two directions of a channel.
typedef ChannelKeys = ({Uint8List toComputer, Uint8List toPhone});

/// HKDF-SHA256 of the handshake's shared secrets.
Future<ChannelKeys> channelKeys(List<int> shared, List<int> salt, List<int> info) async {
  final derived = await const DartHkdf(
    hmac: DartHmac(DartSha256()),
    outputLength: 2 * keyLength,
  ).deriveKey(secretKey: SecretKeyData(shared), nonce: salt, info: info);
  final bytes = Uint8List.fromList(await derived.extractBytes());
  final keys = (toComputer: bytes.sublist(0, keyLength), toPhone: bytes.sublist(keyLength));
  wipe(bytes);
  return keys;
}

/// Encrypts or decrypts one direction of a channel with XChaCha20-Poly1305. Frames must be opened in the order they were
/// sealed: each uses the next counter as its nonce, so a frame replayed, dropped or reordered fails to open.
class ChannelCipher {
  /// Takes over [key]: [close] overwrites it.
  ChannelCipher(this._key) : _secret = SecretKeyData(_key);

  static const _cipher = DartXchacha20.poly1305Aead();

  final Uint8List _key;
  final SecretKeyData _secret;
  int _counter = 0;

  Uint8List _nextNonce() {
    final nonce = Uint8List(_nonceLength);
    ByteData.sublistView(nonce).setUint64(0, _counter++, Endian.little);
    return nonce;
  }

  DartCipherState _state({required bool sealing}) =>
      _cipher.newState()..initializeSync(isEncrypting: sealing, secretKey: _secret, nonce: _nextNonce());

  Uint8List seal(Uint8List plain) {
    final state = _state(sealing: true);
    final text = state.convertSync(plain);
    return Uint8List(text.length + _macLength)
      ..setAll(0, text)
      ..setAll(text.length, state.mac.bytes);
  }

  Uint8List open(Uint8List sealed) {
    final state = _state(sealing: false);
    if (sealed.length < _macLength) throw const LinkRefused('channel frame cannot be opened');
    final end = sealed.length - _macLength;
    final plain = state.convertSync(Uint8List.sublistView(sealed, 0, end));
    // In constant time.
    if (state.mac != Mac(Uint8List.sublistView(sealed, end))) {
      if (plain is Uint8List) wipe(plain);
      throw const LinkRefused('channel frame cannot be opened');
    }
    return plain is Uint8List ? plain : Uint8List.fromList(plain);
  }

  void close() => wipe(_key);
}
