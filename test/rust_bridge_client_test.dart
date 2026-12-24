import 'dart:async';
import 'dart:convert';

import 'package:dental_mobile/bridge/bridge_client.dart';
import 'package:dental_mobile/bridge/computer_finder.dart';
import 'package:dental_mobile/bridge/rust/frb_generated.dart';
import 'package:dental_mobile/bridge/rust_bridge_client.dart';
import 'package:flutter_test/flutter_test.dart';

/// The Rust side, answering what the test says.
class _Rust implements RustLibApi {
  String requestAnswer = '{"shown":1}';
  String submitAnswer = '{"wrongComputer":null}';
  Completer<String> closed = Completer();
  StreamController<String> updates = StreamController();
  final calls = <String>[];

  @override
  Future<String> crateApiRequestQr({required List<String> addresses, required String computer}) async {
    calls.add('request $computer at ${addresses.join()}');
    return requestAnswer;
  }

  @override
  Future<String> crateApiQrClosed({required int number}) => closed.future;

  @override
  Future<String> crateApiSubmitQr({required String scanned}) async {
    calls.add('submit $scanned');
    return submitAnswer;
  }

  @override
  Future<void> crateApiCloseQr() async => calls.add('close');

  @override
  Future<String> crateApiSearch({required List<String> addresses}) async {
    calls.add('search');
    return '{"status":"noAccount","otherVersion":null,"computers":[]}';
  }

  @override
  Stream<String> crateApiSessionUpdates({required int number}) => updates.stream;

  @override
  Future<void> crateApiDisconnect({required int number}) async => calls.add('disconnect $number');

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _Finder implements ComputerFinder {
  @override
  List<String> get addresses => const ['192.168.1.5:47616'];

  @override
  Future<void> start(void Function() changed) async {}

  @override
  Future<void> stop() async {}
}

/// Hands each test its own [_Rust]; flutter_rust_bridge takes a mock only once.
class _Current implements RustLibApi {
  late _Rust rust;

  @override
  dynamic noSuchMethod(Invocation invocation) => switch (invocation.memberName) {
    #crateApiRequestQr => rust.crateApiRequestQr(
      addresses: invocation.namedArguments[#addresses],
      computer: invocation.namedArguments[#computer],
    ),
    #crateApiQrClosed => rust.crateApiQrClosed(number: invocation.namedArguments[#number]),
    #crateApiSubmitQr => rust.crateApiSubmitQr(scanned: invocation.namedArguments[#scanned]),
    #crateApiCloseQr => rust.crateApiCloseQr(),
    #crateApiSearch => rust.crateApiSearch(addresses: invocation.namedArguments[#addresses]),
    #crateApiSessionUpdates => rust.crateApiSessionUpdates(number: invocation.namedArguments[#number]),
    #crateApiDisconnect => rust.crateApiDisconnect(number: invocation.namedArguments[#number]),
    _ => super.noSuchMethod(invocation),
  };
}

void main() {
  final current = _Current();
  late _Rust rust;
  late RustBridgeClient bridge;
  late List<Object> closings;

  setUpAll(() => RustLib.initMock(api: current));
  setUp(() {
    current.rust = rust = _Rust();
    bridge = RustBridgeClient(finder: _Finder(), load: () async {});
    closings = [];
    bridge.qrClosed.listen(closings.add, onError: closings.add);
  });
  tearDown(() => bridge.setVisible(visible: false).catchError((Object _) {}));

  final connected = jsonEncode({
    'connected': {
      'session': 7,
      'fullName': 'User 10',
      'hostname': 'DESKTOP-TEST',
      'acceptsMedia': false,
      'offline': false,
      'canCreatePatients': true,
      'history': <Object>[],
    },
  });

  test('a scanned code opens a session', () async {
    expect(await bridge.requestQr('id'), QrRequestOutcome.shown);
    expect(await bridge.submitQr('foreign'), isA<QrWrongComputer>());
    rust.submitAnswer = connected;
    final outcome = await bridge.submitQr('code') as QrConnected;
    expect((outcome.session.fullName, outcome.session.hostname), ('User 10', 'DESKTOP-TEST'));
    // Rust says that this phone was first: nothing for the scanner.
    rust.closed.complete('null');
    await pumpEventQueue();
    expect(closings, isEmpty);
    expect(rust.calls, ['request id at 192.168.1.5:47616', 'submit foreign', 'submit code']);

    // Its events and its end are those of any session.
    final events = <SessionEvent>[];
    outcome.session.events.listen(events.add);
    rust.updates.add('{"type":"ended","reason":"replaced"}');
    await pumpEventQueue();
    expect((events.single as SessionEnded).reason, EndReason.replaced);
  });

  test('the scanner hears why the computer closed the code', () async {
    for (final (answer, expected) in [
      ('"expired"', QrCloseReason.expired),
      ('"cancelledOnComputer"', QrCloseReason.cancelledOnComputer),
      ('"failed"', BridgeFailure.unexpected),
    ]) {
      closings.clear();
      rust.closed = Completer();
      await bridge.requestQr('id');
      rust.closed.complete(answer);
      await pumpEventQueue();
      expect(closings, [expected]);
    }
  });

  test('nothing comes for a code the colleague left', () async {
    await bridge.requestQr('id');
    await bridge.closeQr();
    rust.closed.complete('"expired"');
    await pumpEventQueue();
    expect(closings, isEmpty);
    expect(rust.calls.last, 'close');
  });

  test('a computer that shows no code', () async {
    rust.requestAnswer = '{"refused":"busy"}';
    expect(await bridge.requestQr('id'), QrRequestOutcome.busy);
    rust.requestAnswer = '{"refused":"failed"}';
    await expectLater(bridge.requestQr('id'), throwsA(BridgeFailure.unexpected));
    // The list is asked again before the screen says it was refreshed (FR-10).
    rust.requestAnswer = '{"refused":"unavailable"}';
    expect(await bridge.requestQr('id'), QrRequestOutcome.unavailable);
    expect(rust.calls.last, 'search');
  });

  test('a scan the computer refuses', () async {
    for (final (answer, reason) in [
      ('{"closed":"expired"}', QrCloseReason.expired),
      ('{"closed":"cancelledOnComputer"}', QrCloseReason.cancelledOnComputer),
    ]) {
      await bridge.requestQr('id');
      rust.submitAnswer = answer;
      expect((await bridge.submitQr('code') as QrRejected).reason, reason);
    }
    await bridge.requestQr('id');
    rust.submitAnswer = '{"closed":"failed"}';
    await expectLater(bridge.submitQr('code'), throwsA(BridgeFailure.unexpected));
  });
}
