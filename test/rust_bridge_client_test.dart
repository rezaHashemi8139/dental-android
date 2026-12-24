import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:dental_mobile/bridge/assistant_models.dart';
import 'package:dental_mobile/bridge/bridge_client.dart';
import 'package:dental_mobile/bridge/computer_finder.dart';
import 'package:dental_mobile/bridge/rust/api.dart' as rust_api;
import 'package:dental_mobile/bridge/rust/api.dart' show RequestKind;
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
  Future<bool> crateApiRequest({
    required int number,
    required int id,
    required RequestKind kind,
    required String value,
    required bool confirm,
    required int at,
  }) async {
    calls.add('$id ${kind.name} $value $at');
    return true;
  }

  @override
  Future<bool> crateApiAttach({
    required int number,
    required int id,
    required rust_api.AttachmentKind kind,
    required List<int> data,
  }) async {
    calls.add('$id attach ${kind.name} ${data.length}');
    return true;
  }

  @override
  Future<void> crateApiDropAttachments({required int number}) async => calls.add('drop $number');

  @override
  Future<void> crateApiForgetConversation({required int number}) async => calls.add('forget $number');

  @override
  Future<void> crateApiFoundAddresses({required int number, required List<String> addresses}) async =>
      calls.add('found ${addresses.join()}');

  @override
  Future<void> crateApiDisconnect({required int number}) async => calls.add('disconnect $number');

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _Finder implements ComputerFinder {
  @override
  List<String> get addresses => const ['192.168.1.5:47616'];

  late void Function() changed;

  @override
  Future<void> start(void Function() changed) async => this.changed = changed;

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
    #crateApiRequest => rust.crateApiRequest(
      number: invocation.namedArguments[#number],
      id: invocation.namedArguments[#id],
      kind: invocation.namedArguments[#kind],
      value: invocation.namedArguments[#value],
      confirm: invocation.namedArguments[#confirm],
      at: invocation.namedArguments[#at],
    ),
    #crateApiAttach => rust.crateApiAttach(
      number: invocation.namedArguments[#number],
      id: invocation.namedArguments[#id],
      kind: invocation.namedArguments[#kind],
      data: invocation.namedArguments[#data],
    ),
    #crateApiDropAttachments => rust.crateApiDropAttachments(number: invocation.namedArguments[#number]),
    #crateApiForgetConversation => rust.crateApiForgetConversation(number: invocation.namedArguments[#number]),
    #crateApiFoundAddresses => rust.crateApiFoundAddresses(
      number: invocation.namedArguments[#number],
      addresses: invocation.namedArguments[#addresses],
    ),
    #crateApiDisconnect => rust.crateApiDisconnect(number: invocation.namedArguments[#number]),
    _ => super.noSuchMethod(invocation),
  };
}

void main() {
  final current = _Current();
  late _Rust rust;
  late RustBridgeClient bridge;
  late _Finder finder;
  late List<Object> closings;

  setUpAll(() => RustLib.initMock(api: current));
  setUp(() {
    current.rust = rust = _Rust();
    bridge = RustBridgeClient(finder: finder = _Finder(), load: () async {});
    closings = [];
    bridge.qrClosed.listen(closings.add, onError: closings.add);
  });
  tearDown(() => bridge.setVisible(visible: false).catchError((Object _) {}));

  final connected = jsonEncode({
    'connected': {
      'session': 7,
      'fullName': 'User 10',
      'hostname': 'DESKTOP-TEST',
      'offline': false,
      'canCreatePatients': true,
      'photos': 0,
      'voice': false,
      'conversation': null,
    },
  });

  Future<List<SessionEvent>> openSession() async {
    await bridge.requestQr('id');
    rust.submitAnswer = connected;
    final outcome = await bridge.submitQr('code') as QrConnected;
    rust.calls.clear();
    final events = <SessionEvent>[];
    outcome.session.events.listen(events.add);
    return events;
  }

  test('a request that reads is answered with what came for it', () async {
    await openSession();
    final after = ListedConversation(id: 'a', title: '', updatedAt: DateTime.fromMillisecondsSinceEpoch(70));
    final page = bridge.conversations(after: after);
    final part = bridge.messagesBefore('a', 5);
    await pumpEventQueue();
    expect(rust.calls, ['1 conversations a 70', '2 messages a 5']);
    rust.updates
      ..add(
        '{"type":"messages","request":2,"messages":[{"kind":"assistant","text":"x","createdAt":1,"images":0}],"from":4,"more":true}',
      )
      ..add('{"type":"done","request":2}')
      ..add('{"type":"conversations","request":1,"items":[{"id":"b","title":"B","updatedAt":60}],"more":false}')
      ..add('{"type":"done","request":1}');
    expect(((await part).from, (await part).more), (4, true));
    expect((await page).items.single.updatedAt.millisecondsSinceEpoch, 60);
  });

  test('an attachment tells how far it is, and a stopped one ends at once', () async {
    final events = await openSession();
    rust.updates.add('{"type":"status","offline":false,"canCreatePatients":true,"photos":3,"voice":true}');
    await pumpEventQueue();
    final media = (events.last as MediaAccessChanged).media;
    expect((media.photos, media.voice), (3, true));

    final progress = <int>[];
    final photo = bridge.attach(AttachmentKind.photo, Uint8List(9), onProgress: progress.add);
    await pumpEventQueue();
    rust.updates
      ..add('{"type":"progress","request":1,"bytes":5}')
      ..add('{"type":"done","request":1}');
    await photo;
    expect(progress, [5]);

    final stopped = expectLater(bridge.attach(AttachmentKind.audioFile, Uint8List(9)), throwsA(BridgeFailure.stopped));
    await pumpEventQueue();
    await bridge.dropAttachments();
    await stopped;
    expect(rust.calls, ['1 attach photo 9', '2 attach audioFile 9', 'drop 7']);
  });

  test('a card this app does not know', () async {
    final events = await openSession();
    rust.updates.add('{"type":"assistant","event":{"kind":"card","callId":"c1","card":{"type":"unknown"}}}');
    await pumpEventQueue();
    expect(((events.single as AssistantUpdate).event as CardEvent).card, isA<UnknownCard>());
  });

  test('a refused delete says why', () async {
    await openSession();
    final deleting = expectLater(
      bridge.deleteConversation('a'),
      throwsA(isA<BridgeFailure>().having((failure) => failure.key, 'key', 'assistant.errors.deleteWhileRunning')),
    );
    await pumpEventQueue();
    rust.updates.add(
      '{"type":"failed","request":1,"message":{"key":"assistant.errors.deleteWhileRunning","params":{}}}',
    );
    await deleting;
  });

  test('while the link is down the computer is searched for, and the conversation comes anew', () async {
    final events = await openSession();
    rust.updates.add('{"type":"link","reconnecting":true}');
    await pumpEventQueue();
    finder.changed();
    expect(rust.calls, contains('found 192.168.1.5:47616'));
    await bridge.forgetConversation();
    expect(rust.calls.last, 'forget 7');
    rust.updates.add(
      '{"type":"conversation","conversation":{"id":"a","state":"busy","messages":[],"from":1,"more":false,'
      '"live":[{"kind":"text","text":"x"}]}}',
    );
    await pumpEventQueue();
    final view = (events.last as ConversationOpened).conversation!;
    expect((view.id, view.state, view.live.length), ('a', ConversationState.busy, 1));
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
