import 'dart:async';

import 'package:dental_mobile/bridge/bridge_client.dart' show QrCloseReason;
import 'package:dental_mobile/bridge/link/computers.dart';
import 'package:dental_mobile/bridge/link/qr.dart';
import 'package:flutter_test/flutter_test.dart';

import '../support/test_computer.dart' show MemoryKeys;
import '../support/test_host.dart';

/// A scanner with what it was told of closed codes.
class Phone {
  /// Another phone each time, unless [keys] say which.
  static Future<Phone> start([MemoryKeys? keys]) async {
    final phone = Phone._(await hostComputers(phone: keys ?? MemoryKeys('phone ${_phones++}')));
    addTearDown(phone.scanner.close);
    return phone;
  }

  static var _phones = 0;

  Phone._(this._computers);

  final Computers _computers;
  late final scanner = QrScanner(_computers, onClosed: _closed.add);

  /// The colleague logs in with the password and disconnects: [desk] knows this phone from then on.
  Future<void> meet(HostComputer desk) async {
    final loggedIn = (await _computers.login([desk.at], 'user10', password)).loggedIn!;
    expect(await _computers.known.keyFor(loggedIn.computer.certificate), isNotNull);
    await loggedIn.computer.link.closeAfter(const {'id': 0, 'type': 'disconnect'});
  }

  /// Asks with this key from now on, whatever [desk] gave.
  Future<void> pretend(HostComputer desk, String key) async {
    final found = await _computers.askAll([desk.at]);
    await _computers.known.remember(found.computers.single.certificate, key);
    found.close();
  }

  final _closed = StreamController<QrCloseReason?>();
  late final _closings = StreamIterator(_closed.stream);

  Future<QrCloseReason?> closing([Duration time = const Duration(seconds: 5)]) async {
    if (!await _closings.moveNext().timeout(time)) throw StateError('no more');
    return _closings.current;
  }

  /// Null: the code shows.
  Future<NoCode?> request(HostComputer desk, [String? id]) async {
    try {
      await scanner.request([desk.at], id ?? desk.id);
      return null;
    } on NoCode catch (reason) {
      return reason;
    }
  }

  Future<String> submit(String code) async => switch (await scanner.submit(code)) {
    ScannedConnected(:final loggedIn) => () {
      loggedIn.computer.link.destroy();
      return 'connected';
    }(),
    ScannedForeign() => 'foreign',
    ScannedClosed(:final reason) => reason?.name ?? 'failed',
  };
}

void main() => group('against the desktop', _tests, skip: skipWithoutHost);

/// AC-10 to AC-17, AC-64.
void _tests() {
  test('only a phone that logged in before gets a code', () async {
    final desk = await HostComputer.start();
    final phone = await Phone.start(), stranger = await Phone.start();
    expect(await phone.request(desk), NoCode.unknownPhone);
    // A made-up key shows nothing, however often, and does not use up the codes of the phone it knows.
    for (var again = 0; again < 4; again++) {
      await stranger.pretend(desk, 'ab' * 32);
      expect(await stranger.request(desk), NoCode.unknownPhone);
      expect(await desk.code, isEmpty);
    }
    await phone.meet(desk);
    expect(await phone.request(desk), isNull);
    expect(await phone.submit(await desk.code), 'connected');

    // The computer deleted its phones.
    await desk.screenCloses();
    await desk.tell('forget');
    expect(await phone.request(desk), NoCode.unknownPhone);
    expect(await desk.code, isEmpty);
    await phone.meet(desk);
    expect(await phone.request(desk), isNull);
  });

  test('the computer knows a phone by its id', () async {
    final desk = await HostComputer.start();
    final keys = MemoryKeys('mine');
    final phone = await Phone.start(keys);
    await phone.meet(desk);

    // Its kept key on another phone opens nothing there.
    final copy = await Phone.start(MemoryKeys('theirs')..kept = keys.kept);
    expect(await copy.request(desk), NoCode.unknownPhone);
    expect(await desk.code, isEmpty);

    // Installed again without its key, it takes its own place: the key of before is void.
    final again = await Phone.start(MemoryKeys('mine'));
    expect(await again.request(desk), NoCode.unknownPhone);
    await again.meet(desk);
    expect(await phone.request(desk), NoCode.unknownPhone);
    expect(await again.request(desk), isNull);
    expect(await again.submit(await desk.code), 'connected');
  });

  test('a scanned code connects once', () async {
    final desk = await HostComputer.start();
    final phone = await Phone.start(), other = await Phone.start();
    await phone.meet(desk);
    await other.meet(desk);
    expect(await phone.request(desk), isNull);
    final code = await desk.code;

    // AC-15: another phone gets no code meanwhile, and this one still works. AC-13: nor can it use this one.
    expect(await other.request(desk), NoCode.busy);
    expect(await other.submit(code), 'expired');

    final connected = await phone.scanner.submit(code) as ScannedConnected;
    expect(connected.loggedIn.computer.certificate.fullName, 'User 10');
    await desk.screenCloses();

    // It is a session like after a password.
    final session = await HostSession.start(connected.loggedIn);
    await session.send('book');
    expect(session.bookingToken, isNotEmpty);

    // Used once: neither this link nor a new code takes it again.
    expect(await phone.submit(code), 'expired');
    expect(await phone.request(desk), isNull);
    expect(await phone.submit(code), 'expired');
    await desk.screenCloses();
  });

  test('a code of another computer is not sent', () async {
    final asked = await HostComputer.start(), other = await HostComputer.start();
    final phone = await Phone.start(), others = await Phone.start();
    await phone.meet(asked);
    await others.meet(other);
    await phone.request(asked);
    await others.request(other);
    final code = await asked.code;
    for (final text in [await other.code, 'https://example.com', '']) {
      expect(await phone.submit(text), 'foreign');
    }
    // Neither was burnt.
    expect(await asked.code, code);
    expect(await other.code, isNotEmpty);
    expect(await phone.submit(code), 'connected');

    // MC-3: another certificate key than the listed one is asked for nothing.
    others.scanner.close();
    await other.screenCloses();
    expect(await others.request(other, asked.id), NoCode.unavailable);
    expect(await other.code, isEmpty);
  });

  test('the computer closes a code', () async {
    // «انصراف»; then nobody gets a code for a minute.
    final phone = await Phone.start();
    var desk = await HostComputer.start();
    await phone.meet(desk);
    await phone.request(desk);
    final code = await desk.code;
    await desk.tell('cancel');
    expect(await phone.closing(), QrCloseReason.cancelledOnComputer);
    expect(await phone.submit(code), 'expired');
    expect(await phone.request(desk), NoCode.busy);

    // Locked while it shows, then asked again.
    desk = await HostComputer.start();
    await phone.meet(desk);
    await phone.request(desk);
    await desk.tell('lock');
    expect(await phone.closing(), QrCloseReason.expired);
    expect(await phone.request(desk), NoCode.unavailable);

    // `mobile.use` was taken away since it was listed.
    desk = await HostComputer.start();
    await phone.meet(desk);
    await desk.tell('role');
    expect(await phone.request(desk), NoCode.unavailable);
    expect(await desk.code, isEmpty);
  });

  test('a wrong secret burns the code', () async {
    final desk = await HostComputer.start();
    final phone = await Phone.start();
    await phone.meet(desk);
    await phone.request(desk);
    expect(await phone.submit('DQR1.${'0' * 32}.${desk.id}'), 'expired');
    await desk.screenCloses();

    // Leaving the scanner closes the code too. At most 3 codes in 5 minutes.
    for (var again = 0; again < 2; again++) {
      expect(await phone.request(desk), isNull);
      phone.scanner.close();
      await desk.screenCloses();
    }
    expect(await phone.request(desk), NoCode.busy);
  });

  test('a broken link closes the code', () async {
    final desk = await HostComputer.start();
    final network = await Network.to(desk);
    final phone = await Phone.start();
    await phone.meet(desk);
    await phone.scanner.request([network.at], desk.id);
    expect(await desk.code, isNotEmpty);
    network.cut();
    expect(await phone.closing(), isNull);
    await desk.screenCloses();
  });

  test('a code expires after 2 minutes', () async {
    final desk = await HostComputer.start();
    final phone = await Phone.start();
    await phone.meet(desk);
    final started = Stopwatch()..start();
    await phone.request(desk);
    expect(await phone.closing(const Duration(seconds: 140)), QrCloseReason.expired);
    expect(started.elapsed, greaterThan(const Duration(seconds: 110)));
    expect(await desk.code, isEmpty);
  }, timeout: const Timeout(Duration(minutes: 3)));
}
