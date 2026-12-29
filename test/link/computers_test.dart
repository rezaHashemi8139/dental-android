import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:dental_mobile/bridge/bridge_client.dart' show OtherVersion, QrCloseReason, Refused, RefusalReason;
import 'package:dental_mobile/bridge/link/certificate.dart';
import 'package:dental_mobile/bridge/link/computers.dart';
import 'package:dental_mobile/bridge/link/link.dart';
import 'package:dental_mobile/bridge/link/link_error.dart';
import 'package:dental_mobile/bridge/link/qr.dart';
import 'package:flutter_test/flutter_test.dart';

import '../support/test_computer.dart';

void main() {
  late Computers computers;
  setUpAll(() async => computers = await testComputers());

  Future<TestComputer> start([TestCertificate? certificate = const TestCertificate()]) async {
    final computer = await TestComputer.start(certificate);
    addTearDown(computer.stop);
    return computer;
  }

  /// One that says [bytes] to every phone.
  Future<Address> saying(List<int> bytes) async {
    final server = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
    addTearDown(server.close);
    server.listen((socket) {
      socket.listen((_) {}, onError: (Object _) {});
      socket.add(bytes);
      unawaited(socket.done.then((_) {}, onError: (Object _) {}));
    });
    return (host: '127.0.0.1', port: server.port);
  }

  test('only addresses of the local network are opened', () async {
    final found = Computers(key: const []).usable([
      // Usable, one twice.
      ...['192.168.1.5:47616', '192.168.1.5:47616', '10.0.2.2:47616', '172.16.0.9:1', '169.254.3.4:50'],
      ...['8.8.8.8:443', '127.0.0.1:47616', '0.0.0.0:47616', '172.32.0.1:47616', '224.0.0.251:5353'],
      ...['255.255.255.255:9', '192.168.1.6:0', '192.168.1.7', 'computer.local:47616', '[fe80::1]:47616'],
      ...['[::ffff:8.8.8.8]:443', '', '192.168.1.8:65536', '192.168.1.8:-1', '192.168.1.8: 1', '192.168.1:80'],
    ]);
    expect(
      [for (final (:host, :port) in found) '$host:$port'],
      ['192.168.1.5:47616', '10.0.2.2:47616', '172.16.0.9:1', '169.254.3.4:50'],
    );
    expect(Computers(key: const []).usable([for (var i = 1; i < 60; i++) '10.0.0.$i:1']).length, 32);
  });

  /// AC-7, AC-62: a computer counts only with a certificate of the server, unexpired, and its key.
  test('a computer that cannot prove itself is not found', () async {
    final copied = await start();
    copied.otherSecret = 6;
    final bad = [
      await start(const TestCertificate(signer: 9)),
      await start(const TestCertificate(expires: 1000)),
      copied,
    ];
    for (final computer in bad) {
      final found = await computers.askAll([computer.at]);
      expect((found.computers.length, found.noAccount, found.otherVersion), (0, false, null));
      expect(await computers.reach([computer.at], 'x'), isA<ReachedNobody>());
    }
  });

  test('nonsense from the network is refused in time', () async {
    final started = Stopwatch()..start();
    final addresses = [
      await saying('HTTP/1.1 200 OK\r\n\r\n'.codeUnits),
      await saying([0, 0, 0, 6, ...'DMOB'.codeUnits, bridgeVersion, 0]),
      await saying([0, 0, 0, 6, ...'DMOB'.codeUnits, bridgeVersion, 9]),
      // Silent, so it takes the whole time of a handshake.
      await saying([0, 0]),
    ];
    final found = await computers.askAll(addresses);
    expect((found.computers.length, found.noAccount, found.otherVersion), (0, false, null));
    expect(started.elapsed, lessThan(const Duration(seconds: 8)));
  });

  test('a frame is read whole, however it arrives, and never a large one', () async {
    final server = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
    addTearDown(server.close);
    final phone = await Socket.connect(server.address, server.port);
    final frames = FrameSocket(await server.first);
    addTearDown(frames.destroy);
    phone.add([0, 0]);
    await phone.flush();
    expect(await frames.wait(const Duration(seconds: 1)), isTrue);
    final read = frames.read(10, const Duration(seconds: 2));
    await Future<void>.delayed(const Duration(milliseconds: 100));
    phone.add([0, 3, 7, 8]);
    await phone.flush();
    await Future<void>.delayed(const Duration(milliseconds: 100));
    phone.add([9, 0, 0, 0, 0, 0, 0, 0, 11]);
    expect(await read, [7, 8, 9]);
    expect(await frames.read(10, const Duration(seconds: 1)), isEmpty);
    await expectLater(frames.read(10, const Duration(seconds: 1)), throwsA(isA<LinkRefused>()));
    expect(await frames.wait(Duration.zero), isFalse);
    phone.add([0, 0, 0, 5, 1]);
    // RC-6: one byte at a time does not hold it.
    final slow = Stopwatch()..start();
    final trickle = Timer.periodic(const Duration(milliseconds: 100), (_) => phone.add([]));
    await expectLater(frames.read(10, const Duration(milliseconds: 400)), throwsA(isA<LinkBroken>()));
    trickle.cancel();
    expect(slow.elapsed, lessThan(const Duration(seconds: 2)));
    phone.destroy();
    await expectLater(frames.read(10, const Duration(seconds: 1)), throwsA(isA<LinkBroken>()));
  });

  test('a sender faster than its reader is held back, and nothing is lost', () async {
    final server = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
    addTearDown(server.close);
    final phone = await Socket.connect(server.address, server.port);
    addTearDown(phone.destroy);
    final frames = FrameSocket(await server.first);
    addTearDown(frames.destroy);
    const frame = 512 * 1024, count = 40;
    for (var number = 0; number < count; number++) {
      phone.add([0, 8, 0, 0]);
      phone.add(Uint8List(frame)..fillRange(0, frame, number));
    }
    await Future<void>.delayed(const Duration(milliseconds: 300));
    for (var number = 0; number < count; number++) {
      final read = await frames.read(maxFrame, const Duration(seconds: 5));
      expect((read.length, read.first, read.last), (frame, number, number));
    }
  });

  test('which side is older', () async {
    final older = await start(), newer = await start();
    older.version = bridgeVersion - 1;
    newer.version = bridgeVersion + 1;
    Future<OtherVersion?> of(List<TestComputer> some) async =>
        (await computers.askAll([for (final computer in some) computer.at])).otherVersion;
    expect(await of([older]), OtherVersion.computerOlder);
    expect(await of([newer]), OtherVersion.phoneOlder);
    expect(await of([older, newer]), OtherVersion.unclear);
  });

  /// MC-3: it does not wait for the others, and the first address says whether the session's computer is another one now.
  test('a computer is found again by its key', () async {
    final wanted = await start(const TestCertificate(secret: 8)), other = await start(), closed = await start(null);
    final found = await computers.askAll([wanted.at]);
    final fingerprint = found.computers.single.certificate.fingerprint;
    found.close();
    final silent = await saying([0, 0]);
    final started = Stopwatch()..start();
    final reached = await computers.reach([silent, other.at, wanted.at], fingerprint) as ReachedOpen;
    expect(reached.computer.address, wanted.at);
    expect(started.elapsed, lessThan(const Duration(seconds: 4)));
    reached.computer.link.destroy();
    expect(await (await other.next()).isLeft(), isTrue);
    expect(await computers.reach([other.at], fingerprint), isA<ReachedOther>());
    expect(await computers.reach([closed.at], fingerprint), isA<ReachedOther>());
    expect(await computers.reach([], fingerprint), isA<ReachedNobody>());
  });

  group('the password', () {
    Future<Refused> refusal(List<TestComputer> some, [String username = 'user10']) async =>
        (await computers.login([for (final computer in some) computer.at], username, 'secret')).refused!;

    /// AC-7, AC-63, MC-5.
    test('is not sent without the right computer', () async {
      final other = await start(const TestCertificate(username: 'user11'));
      final unsigned = await start(const TestCertificate(username: ''));
      final closed = await start(null),
          old = await start()
            ..version = 1;
      expect((await refusal([])).reason, RefusalReason.noComputer);
      expect((await refusal([closed])).reason, RefusalReason.noAccount);
      expect((await refusal([other, closed])).reason, RefusalReason.notOpen);
      expect((await refusal([other, unsigned])).reason, RefusalReason.noSignedUsername);
      final versions = await refusal([old, closed]);
      expect((versions.reason, versions.otherVersion), (RefusalReason.otherVersion, OtherVersion.computerOlder));
      expect((await refusal([old, other])).otherVersion, OtherVersion.computerOlder);
      final desk = await other.next();
      expect(await desk.isLeft(), isTrue, reason: 'it was only asked who it is');
    });

    /// FR-5: with two, the one that logged in last; the others are closed before.
    test('goes to the last login, with the signed username', () async {
      final first = await start(const TestCertificate(username: 'User10', issued: 500));
      final last = await start(const TestCertificate(username: 'User10', issued: 900, secret: 8));
      final login = computers.login([last.at, first.at], ' uSER10 ', 'secret');
      final desk = await last.next();
      expect(await desk.receive(), {
        'type': 'login',
        'username': 'User10',
        'password': 'secret',
        'device': 'Test Phone',
        'phone': testPhone,
        'key': null,
      });
      expect(await (await first.next()).isLeft(), isTrue);
      desk.send({'type': 'connected'});
      final loggedIn = (await login).loggedIn!;
      expect(loggedIn.computer.address, last.at);
      loggedIn.computer.link.destroy();
    });

    /// Anyone can sign as a demo: it never gets the password of a real account called "demo".
    test('of the demo is the only one a computer in demo mode gets', () async {
      final demo = await start(const TestCertificate(demo: true, username: 'demo'));
      expect((await refusal([demo], 'demo')).reason, RefusalReason.notOpen);
      expect(await (await demo.next()).isLeft(), isTrue);
      final login = computers.login([demo.at], 'demo', 'demo');
      final desk = await demo.next();
      expect((await desk.receive())['password'], 'demo');
      desk.send({'type': 'connected'});
      (await login).loggedIn!.computer.link.destroy();
    });

    test('is refused with a reason', () async {
      final computer = await start();
      for (final (answer, reason, minutes) in [
        ({'key': 'mobile.errors.wrongPassword'}, RefusalReason.wrongPassword, 0),
        ({'key': 'mobile.errors.notOpen', 'params': <String, Object>{}}, RefusalReason.notOpen, 0),
        ({'key': 'mobile.errors.roleNotAllowed'}, RefusalReason.roleNotAllowed, 0),
        (
          {
            'key': 'mobile.errors.tooManyAttempts',
            'params': {'minutes': 7},
          },
          RefusalReason.locked,
          7,
        ),
        ({'key': 'mobile.errors.tooManyAttempts'}, RefusalReason.locked, 1),
        ({'key': 'mobile.errors.other'}, RefusalReason.failed, 0),
      ]) {
        final refused = refusal([computer]);
        final desk = await computer.next();
        await desk.receive();
        desk.send({'type': 'refused', 'message': answer});
        final Refused(reason: actual, :lockMinutes) = await refused;
        expect((actual, lockMinutes), (reason, minutes));
        expect(await desk.isLeft(), isTrue);
      }
      final broken = refusal([computer]);
      final desk = await computer.next();
      await desk.receive();
      desk.dropLink();
      expect((await broken).reason, RefusalReason.failed);
    });
  });

  group('the QR code', () {
    /// MC-8, AC-64: only the whole code of the asked computer has a secret to send.
    test('of the asked computer is used, and nothing else', () {
      final asked = Uint8List(32)..[0] = 1, other = Uint8List(32)..[0] = 2;
      const secret = '0123456789abcdef0123456789abcdef';
      final fingerprint = keyFingerprint(asked);
      expect(secretOf('DQR1.$secret.$fingerprint', asked), secret);
      for (final text in [
        '',
        'https://example.com',
        'DQR1.$secret.${keyFingerprint(other)}',
        'DQR2.$secret.$fingerprint',
        'DQR1$secret.$fingerprint',
        'DQR1.$secret',
        'DQR1.$secret.',
        'DQR1..$fingerprint',
        'DQR1.${secret.substring(1)}.$fingerprint',
        'DQR1.${secret}0.$fingerprint',
        'DQR1.${secret.toUpperCase()}.$fingerprint',
        'DQR1.${secret.replaceAll('0', 'x')}.$fingerprint',
        'DQR1.$secret\n.$fingerprint',
        'DQR1.$secret.${fingerprint.toUpperCase()}',
        'DQR1.$secret.$fingerprint.more',
        'DQR1.$secret.$fingerprint ',
      ]) {
        expect(secretOf(text, asked), isNull, reason: text);
      }
    });

    late TestComputer computer;
    late QrScanner scanner;
    late List<QrCloseReason?> closings;
    late String id, code;
    final key = 'c3' * 32;
    setUp(() async {
      computer = await start();
      closings = [];
      scanner = QrScanner(computers, onClosed: closings.add);
      addTearDown(scanner.close);
      final found = await computers.askAll([computer.at]);
      id = found.computers.single.certificate.fingerprint;
      await computers.known.remember(found.computers.single.certificate, key);
      found.close();
      await computer.next();
      code = 'DQR1.${'0' * 32}.$id';
    });

    Json refused(String key) => {
      'type': 'refused',
      'message': {'key': key},
    };

    Future<Desk> show() async {
      final asked = scanner.request([computer.at], id);
      final desk = await computer.next();
      expect(await desk.receive(), {'type': 'qrRequest', 'key': key, 'phone': testPhone});
      desk.send({'type': 'qrShown'});
      await asked;
      return desk;
    }

    test('is sent once', () async {
      final desk = await show();
      expect(await scanner.submit('something'), isA<ScannedForeign>());
      expect(scanner.isShown, isTrue);
      final submitted = scanner.submit(code);
      expect(await desk.receive(), {'type': 'qrSubmit', 'code': '0' * 32});
      expect((await scanner.submit(code) as ScannedClosed).reason, QrCloseReason.expired, reason: 'it is on its way');
      desk.send({'type': 'connected'});
      final connected = await submitted as ScannedConnected;
      expect((await scanner.submit(code) as ScannedClosed).reason, QrCloseReason.expired);
      expect((closings.length, scanner.isShown), (0, false));
      expect(await desk.isQuiet(), isTrue);
      connected.loggedIn.computer.link.destroy();
    });

    test('says why it does not show', () async {
      for (final (key, reason) in [
        ('mobile.errors.qrBusy', NoCode.busy),
        ('mobile.errors.notOpen', NoCode.unavailable),
        ('mobile.errors.qrCancelled', NoCode.unavailable),
        ('mobile.errors.other', NoCode.failed),
      ]) {
        final asked = expectLater(scanner.request([computer.at], id), throwsA(reason));
        final desk = await computer.next();
        await desk.receive();
        desk.send(refused(key));
        await asked;
        expect(await desk.isLeft(), isTrue);
      }
      // MC-3: another key than the listed one, or a role without the phone, is asked for nothing.
      await expectLater(scanner.request([computer.at], '0' * 32), throwsA(NoCode.unavailable));
      expect(await (await computer.next()).isLeft(), isTrue);
      computer.mobileAllowed = false;
      await expectLater(scanner.request([computer.at], id), throwsA(NoCode.unavailable));
      expect(await (await computer.next()).isLeft(), isTrue);
    });

    test('closes on the computer', () async {
      for (final (word, reason) in [
        (refused('mobile.errors.qrInvalid'), QrCloseReason.expired),
        (refused('mobile.errors.qrCancelled'), QrCloseReason.cancelledOnComputer),
        (refused('mobile.errors.other'), null),
        (null, null),
      ]) {
        closings.clear();
        final desk = await show();
        word == null ? desk.dropLink() : desk.send(word);
        while (closings.isEmpty) {
          await Future<void>.delayed(const Duration(milliseconds: 10));
        }
        expect((closings.single, scanner.isShown), (reason, false));
        expect((await scanner.submit(code) as ScannedClosed).reason, QrCloseReason.expired);
      }
      // The scan came later than its end: nothing is sent.
      final desk = await show();
      final submitted = scanner.submit(code);
      desk.send(refused('mobile.errors.qrInvalid'));
      expect((await submitted as ScannedClosed).reason, QrCloseReason.expired);
    });

    test('goes when the colleague leaves the scanner', () async {
      final desk = await show();
      scanner.close();
      expect(await desk.isLeft(), isTrue);

      // While the computer checks the scanned code: its session ends at once.
      final checking = await show();
      final submitted = scanner.submit(code);
      await checking.receive();
      scanner.close();
      checking.send({'type': 'connected'});
      expect((await submitted as ScannedClosed).reason, QrCloseReason.expired);
      expect(await checking.receive(), {'id': 0, 'type': 'disconnect'});

      // While it is asked for.
      final asked = expectLater(scanner.request([computer.at], id), throwsA(NoCode.failed));
      final early = await computer.next();
      await early.receive();
      scanner.close();
      early.send({'type': 'qrShown'});
      await asked;
      expect((await early.isLeft(), scanner.isShown, closings.length), (true, false, 0));
    });
  });
}
