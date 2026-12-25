import 'dart:convert';
import 'dart:typed_data';

import 'package:dental_mobile/bridge/link/certificate.dart';
import 'package:dental_mobile/bridge/link/known_computers.dart';
import 'package:flutter_test/flutter_test.dart';

import '../support/test_computer.dart';

PeerCertificate _of(String? account) => PeerCertificate(publicKey: Uint8List(32), account: account);

void main() {
  final one = _of('one'), two = _of('two');

  test('a key is kept for its own computer and colleague, also after a restart', () async {
    final phone = MemoryKeys();
    final known = KnownComputers(phone);
    expect(await known.keyFor(one), isNull);
    await known.remember(one, 'a');
    await known.remember(two, 'b');
    await known.remember(one, 'c');
    final restarted = KnownComputers(phone);
    expect([await restarted.keyFor(one), await restarted.keyFor(two)], ['c', 'b']);

    // Refused with the key of before: the newer one stays.
    await restarted.forget(one, 'a');
    expect(await restarted.keyFor(one), 'c');
    await restarted.forget(one, 'c');
    expect(await KnownComputers(phone).keyFor(one), isNull);
    expect(await KnownComputers(phone).keyFor(two), 'b');
  });

  test('a read right after a login sees its key', () async {
    final known = KnownComputers(MemoryKeys());
    known.remember(one, 'a').ignore();
    expect(await known.keyFor(one), 'a');
  });

  test('a certificate without ids is known to nobody', () async {
    final phone = MemoryKeys();
    final known = KnownComputers(phone);
    await known.remember(_of(null), 'a');
    expect((await known.keyFor(_of(null)), phone.kept), (null, null));
  });

  test('the oldest keys go first', () async {
    final phone = MemoryKeys();
    final known = KnownComputers(phone);
    for (var i = 0; i < 40; i++) {
      await known.remember(_of('$i'), 'k$i');
    }
    expect((jsonDecode(utf8.decode(phone.kept!)) as Map).length, 32);
    expect([await known.keyFor(_of('7')), await known.keyFor(_of('8'))], [null, 'k8']);
  });

  test('what the phone cannot read or keep only costs a login', () async {
    for (final text in ['', 'x', '[]', '{"one": 1}']) {
      expect(await KnownComputers(MemoryKeys()..kept = utf8.encode(text)).keyFor(one), isNull);
    }
    final known = KnownComputers(MemoryKeys()..broken = true);
    await known.remember(one, 'a');
    expect(await known.keyFor(one), 'a');
  });

  test('only 32 bytes in hex are a key', () {
    expect(isPhoneKey('0f' * 32), isTrue);
    for (final text in ['', '0f' * 31, '0F' * 32, '${'0f' * 32}\n']) {
      expect(isPhoneKey(text), isFalse);
    }
  });
}
