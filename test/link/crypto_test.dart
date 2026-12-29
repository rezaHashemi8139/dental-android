import 'dart:convert';
import 'dart:typed_data';

import 'package:cryptography/dart.dart';
import 'package:dental_mobile/bridge/link/certificate.dart';
import 'package:dental_mobile/bridge/link/crypto.dart';
import 'package:dental_mobile/bridge/link/link.dart';
import 'package:dental_mobile/bridge/link/link_error.dart';
import 'package:dental_mobile/bridge/link/server_key.dart';
import 'package:flutter_test/flutter_test.dart';

import '../support/test_computer.dart';

// The fixed vectors of the desktop (dental-desktop src-tauri/src/protocol_vectors.rs), made by its Rust code. Both sides of a
// link must give the same bytes, so a change here is a change of the protocol.

Uint8List unhex(String text) =>
    Uint8List.fromList([for (var i = 0; i < text.length; i += 2) int.parse(text.substring(i, i + 2), radix: 16)]);

Uint8List all(int byte, [int length = 32]) => Uint8List(length)..fillRange(0, length, byte);

Future<Uint8List> publicOf(int secret) async => (await KeyPair.fromSecret(all(secret))).public;

final refused = throwsA(isA<LinkRefused>());

void main() {
  test('key agreement', () async {
    final pair = await KeyPair.fromSecret(all(5));
    expect(hex(pair.public), '50a61409b1ddd0325e9b16b700e719e9772c07000b1bd7786e907c653d20495d');
    expect(
      hex(await pair.agree(await publicOf(6))),
      'edfa360a9633ca9b6fe655be8849389323ae3a3444866567f463c8e2c80bbb5a',
    );
    expect(keyFingerprint(pair.public), '321284bf5f0c1019f64cc3217db73606');
  });

  test('a low-order key is refused', () async {
    final pair = await KeyPair.generate();
    for (final point in [
      all(0),
      all(0)..[0] = 1,
      unhex('e0eb7a7c3b41b8ae1656e3faf19fc46ada098deb9c32b1fd866205165f49b800'),
      unhex('5f9c95bca3508c24b1d0b1559c83ef5b04445cc4581c8e86d8224eddd09f1157'),
      unhex('ecffffffffffffffffffffffffffffffffffffffffffffffffffffffffffff7f'),
      unhex('edffffffffffffffffffffffffffffffffffffffffffffffffffffffffffff7f'),
      unhex('eeffffffffffffffffffffffffffffffffffffffffffffffffffffffffffff7f'),
      all(1, 31),
    ]) {
      await expectLater(pair.agree(point), refused, reason: hex(point));
    }
  });

  test('channel keys', () async {
    final keys = await channelKeys(all(1, 64), all(2), ascii.encode('dental/phone/v1/channel'));
    expect(hex(keys.toComputer), 'ab66bfb36183a3f510b3494c4fb51476fc433c2505f5e76f657e2bda46ff3e0d');
    expect(hex(keys.toPhone), 'c3dfd83c1f2ed411b9d8afcf6a3fcdffbe1f62b2ca8adf39812312af4501621f');
  });

  test('the keys of a handshake', () async {
    final phone = await KeyPair.fromSecret(all(31));
    final computerEphemeral = await publicOf(41);
    final ee = await phone.agree(computerEphemeral);
    final es = await phone.agree(await publicOf(5));
    final keys = await linkKeys(ee, es, phone.public, computerEphemeral, ascii.encode('certificate'));
    expect(hex(keys.toComputer), '5ccf9b9b101bad52a7faab238e47d37cd0d02421972a96d59fbf2bb594ae5250');
    expect(hex(keys.toPhone), '0135913f04a171e31ac9fbdf9a9f79c187a30f0fc43df3c1ee2038d66b472208');
  });

  test('sealed frames', () {
    final frames = {
      'first': '4f60e5931c068e0114dde867506c875b88324cd01b',
      '': '4b67158f84f3f1d8b1d9be1b9c3246de',
      '{"type":"send","text":"سلام"}':
          '3a443d95edce6067e1c84b8bda67ca7941e73622db4fcbafadbca5e10d96c5991a3bab7ccf8e6e6a424dbc836f98f25e67',
    };
    final sealing = ChannelCipher(all(3)), opening = ChannelCipher(all(3));
    frames.forEach((plain, sealed) {
      expect(hex(sealing.seal(utf8.encode(plain))), sealed);
      expect(utf8.decode(opening.open(unhex(sealed))), plain);
    });
    expect(() => ChannelCipher(all(3)).open(unhex(frames['']!)), refused, reason: 'out of order');
  });

  test('a changed frame does not open', () {
    final plain = all(9, 100);
    final sealed = ChannelCipher(all(3)).seal(plain);
    expect(plain, all(9, 100), reason: 'the plain bytes are left as they were');
    expect(ChannelCipher(all(3)).open(sealed), plain);
    for (var index = 0; index < sealed.length; index++) {
      final changed = Uint8List.fromList(sealed)..[index] ^= 1;
      expect(() => ChannelCipher(all(3)).open(changed), refused, reason: 'byte $index');
    }
    for (final length in [0, 15, 16, sealed.length - 1]) {
      expect(() => ChannelCipher(all(3)).open(sealed.sublist(0, length)), refused, reason: 'length $length');
    }
  });

  test('a piece of an attachment', () {
    expect(pieceFrame(258, ascii.encode('RIF')), [0, 0, 0, 0, 0, 0, 0, 1, 2, 0x52, 0x49, 0x46]);
  });

  group('the certificate', () {
    final signed = unhex(
      '0a6e0a10070707070707070707070707070707071210010101010101010101010101010101011a100a0a0a0a0a0a0a0a0a0a0a0a0a0a0a0a'
      '2207557365722031302a2050a61409b1ddd0325e9b16b700e719e9772c07000b1bd7786e907c653d20495d3a0308d00f4206757365723130'
      '12409708f9b8353d72fdeba4058855a9125c85907e4aa417b9326b2894cb5fcc513032c3178133438090361edf44123b66666ae6d1f8f1f8'
      'cb6941605251d7cb1605',
    );

    test('of the desktop opens', () async {
      final certificate = await openCertificate(await testServerKey(), signed);
      expect((certificate.fullName, certificate.username), ('User 10', 'user10'));
      expect((certificate.issuedAt, certificate.expiresAt), (0, 2000));
      expect(certificate.publicKey, await publicOf(5));
      // The computer of the tests signs the same one.
      expect(await signedCertificate(const TestCertificate(fullName: 'User 10')), signed);
    });

    // Made by the desktop (demo.rs of the crate `phone-protocol`).
    test('of a computer in demo mode opens for the demo account only', () async {
      final certificate = await openCertificate(
        await testServerKey(),
        unhex(
          '0a282a200505050505050505050505050505050505050505050505050505050505050505420464656d6f'
          '124019fa512ce0a44c43793477b5d3b3057ff23143bfbdc610738f98b607fde1b34dcc4f989702706cacfeec61da53c6e0fad1ea20'
          '2e3b8817c2aa4908d9ed220603',
        ),
      );
      expect((certificate.username, certificate.isDemo), (demoUsername, true));
      expect((await openCertificate(await testServerKey(), signed)).isDemo, false);
      for (final username in ['user10', '']) {
        final other = await signedCertificate(TestCertificate(demo: true, username: username));
        await expectLater(openCertificate(await testServerKey(), other), refused, reason: username);
      }
    });

    test('of another server, or changed, is refused', () async {
      final server = await testServerKey();
      final other = (await (await DartEd25519().newKeyPairFromSeed(all(9))).extractPublicKey()).bytes;
      await expectLater(openCertificate(other, signed), refused);
      // Every fourth byte of what is signed, and of the signature.
      for (var index = 2; index < signed.length; index += 4) {
        final changed = Uint8List.fromList(signed)..[index] ^= 1;
        await expectLater(openCertificate(server, changed), refused, reason: 'byte $index');
      }
      for (final length in [0, 1, 112, signed.length - 1]) {
        await expectLater(openCertificate(server, signed.sublist(0, length)), refused, reason: 'length $length');
      }
    });
  });

  test('RFC 8032 signatures', () async {
    for (final (key, message, signature) in [
      (
        'd75a980182b10ab7d54bfed3c964073a0ee172f3daa62325af021a68f707511a',
        '',
        'e5564300c360ac729086e2cc806e828a84877f1eb8e5d974d873e065224901555fb8821590a33bacc61e39701cf9b46bd25bf5f0595bbe24655141438e7a100b',
      ),
      (
        'fc51cd8e6218a1a38da47ed00230f0580816ed13ba3303ac5deb911548908025',
        'af82',
        '6291d657deec24024827e69c3abe01a30ce548a284743a445e3680d7db5ac3ac18ff9b538d16f290ae67f760984dc6594a7c15e9716ed28dc027beceea1ec40a',
      ),
    ]) {
      expect(await verifySignature(unhex(key), unhex(message), unhex(signature)), isTrue);
      expect(await verifySignature(unhex(key), unhex('${message}00'), unhex(signature)), isFalse);
      expect(await verifySignature(unhex(key), unhex(message), unhex(signature).sublist(1)), isFalse);
    }
  });

  /// MC-5: the password goes only where the server signed exactly this account, and only before it expires.
  test('the password goes only to the signed username', () {
    bool may(String signed, String typed, [int now = 0]) =>
        PeerCertificate(publicKey: Uint8List(32), username: signed, expiresAt: 2000).mayGetPasswordOf(typed, now);
    expect(may('n.tavakoli', 'n.tavakoli', 1999) && may('n.tavakoli', ' N.Tavakoli ', 1999), isTrue);
    expect(may('n.tavakoli', 'n.tavakoli', 2000), isFalse, reason: 'expired');
    for (final (signed, typed) in [
      ('', ''),
      ('', ' '),
      ('n.tavakoli', ''),
      ('n.tavakoli', 'n.tavakol'),
      ('n.tavakoli', 'n.tavakoli2'),
      // A Cyrillic letter, and the Kelvin sign, which lowercases to an ASCII k.
      ('n.tav\u{430}koli', 'n.tavakoli'),
      ('n.tav\u{430}koli', 'n.tav\u{430}koli'),
      ('n.tavakoli', 'n.tava\u{212a}oli'),
    ]) {
      expect(may(signed, typed), isFalse, reason: '$signed $typed');
    }
  });
}
