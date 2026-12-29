import 'dart:async';
import 'dart:typed_data';

import 'package:dental_mobile/bridge/assistant_models.dart';
import 'package:dental_mobile/bridge/bridge_client.dart';
import 'package:dental_mobile/bridge/computer_finder.dart';
import 'package:dental_mobile/bridge/lan_bridge_client.dart';
import 'package:dental_mobile/bridge/link/link.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/test_computer.dart';

class _Finder implements ComputerFinder {
  @override
  List<String> addresses = [];

  void Function()? changed;

  /// Whether it looks for computers now.
  bool get runs => changed != null;

  @override
  Future<void> start(void Function() changed) async => this.changed = changed;

  @override
  Future<void> stop() async => changed = null;
}

/// The whole client against a computer of the test, over real sockets on loopback.
void main() {
  late TestComputer computer;
  late _Finder finder;
  late LanBridgeClient bridge;
  late MemoryKeys keys;
  late List<Object> closings;
  late List<Discovery> states;

  setUp(() async {
    computer = await TestComputer.start();
    finder = _Finder()..addresses = [computer.address];
    bridge = LanBridgeClient(finder: finder, computers: await testComputers(keys = MemoryKeys()));
    closings = [];
    states = [];
    bridge.qrClosed.listen(closings.add, onError: closings.add);
    bridge.discovery.listen(states.add);
    addTearDown(() async {
      await bridge.closeQr();
      await bridge.setVisible(visible: false);
      await computer.stop();
    });
  });

  Future<void> until(bool Function() test) async {
    final started = Stopwatch()..start();
    while (!test()) {
      if (started.elapsed > const Duration(seconds: 8)) throw TimeoutException('it never came');
      await Future<void>.delayed(const Duration(milliseconds: 10));
    }
  }

  /// Searches once; returns the state that ends "searching".
  Future<Discovery> search() async {
    states.clear();
    finder.changed!();
    await until(() => states.isNotEmpty && states.last.status != DiscoveryStatus.searching);
    return states.last;
  }

  /// The computer's end of the next link that asks for something; those of a search only ask who is there.
  Future<(Desk, Json)> asking() async {
    while (true) {
      final desk = await computer.next();
      try {
        return (desk, await desk.receive());
      } catch (_) {
        // Closed after the welcome.
      }
    }
  }

  const connected = {
    'type': 'connected',
    'computer': 'DESKTOP-TEST',
    'resumeSecret': 's1',
    'resumed': false,
    'lastSeq': 0,
    'lastRequest': 0,
    'running': <int>[],
    'offline': false,
    'canCreatePatients': true,
    'photos': 0,
    'voice': false,
    'conversation': null,
  };

  Future<(Session, Desk, List<SessionEvent>)> login({String? key, String? newKey}) async {
    final outcome = bridge.login('user10', 'secret');
    final (desk, frame) = await asking();
    expect(frame, {
      'type': 'login',
      'username': 'user10',
      'password': 'secret',
      'device': 'Test Phone',
      'phone': testPhone,
      'key': key,
    });
    desk.send({...connected, 'phoneKey': newKey});
    final session = (await outcome as Connected).session;
    final events = <SessionEvent>[];
    session.events.listen(events.add);
    return (session, desk, events);
  }

  final firstKey = 'a1' * 32, secondKey = 'b2' * 32;

  /// The colleague logs in with the password and disconnects: the computer knows the phone now.
  Future<void> getKnown() async {
    final (session, _, _) = await login(newKey: firstKey);
    await bridge.disconnect(session);
  }

  test('the list has the computers whose colleague may use the phone', () async {
    final state = await search();
    expect(state.status, DiscoveryStatus.found);
    expect((state.computers.single.fullName, state.computers.single.hostname), ('Test User', 'DESKTOP-TEST'));
    states.clear();
    // The same answer again is not told.
    finder.changed!();
    await until(() => computer.opened == 2);
    await Future<void>.delayed(const Duration(milliseconds: 200));
    expect(states, isEmpty);

    computer.mobileAllowed = false;
    final without = await search();
    expect((without.status, without.computers.length), (DiscoveryStatus.found, 0));
    computer.certificate = null;
    expect((await search()).status, DiscoveryStatus.noAccount);
    computer.version = bridgeVersion + 1;
    final other = await search();
    expect((other.status, other.otherVersion), (DiscoveryStatus.otherVersion, OtherVersion.phoneOlder));
  });

  test('a session says whether its computer is in demo mode', () async {
    expect((await login()).$1.isDemo, isFalse);
    computer.certificate = const TestCertificate(demo: true, username: 'demo');
    final outcome = bridge.login('demo', 'demo');
    final (desk, _) = await asking();
    desk.send(connected);
    expect((await outcome as Connected).session.isDemo, isTrue);
  });

  test('a login opens a session, and the search stops until it ends', () async {
    final (session, desk, events) = await login();
    expect((session.fullName, session.hostname, session.conversation), ('Test User', 'DESKTOP-TEST', null));
    await until(() => !finder.runs);
    desk.send({
      'type': 'ended',
      'message': {'key': 'mobile.ended.replaced'},
    });
    await until(() => events.isNotEmpty);
    expect((events.single as SessionEnded).reason, EndReason.replaced);
    expect(finder.runs, isTrue);
    await expectLater(bridge.stopTurn(), throwsA(BridgeFailure.unexpected));
  });

  /// MC-10.
  test('a new login ends the old session first, without a word to its screens', () async {
    final (old, first, events) = await login();
    final (session, second, _) = await login();
    expect((await first.receive())['type'], 'disconnect');
    expect(events, isEmpty);
    await bridge.disconnect(old);
    final stopping = bridge.stopTurn();
    expect((await second.receive())['type'], 'stop', reason: 'only its own session');
    second.send({'type': 'done', 'request': 1});
    await stopping;
    await bridge.disconnect(session);
    expect((await second.receive())['type'], 'disconnect');
  });

  test('a computer whose answer has another shape is no login', () async {
    final outcome = bridge.login('user10', 'secret');
    final (desk, _) = await asking();
    desk.send({...connected, 'running': 'x'});
    await expectLater(outcome, throwsA(BridgeFailure.unexpected));
    expect(await desk.isLeft(), isTrue);
  });

  test('every request has the form the computer reads', () async {
    final (_, desk, _) = await login();
    final after = ListedConversation(id: 'a', title: '', updatedAt: DateTime.fromMillisecondsSinceEpoch(70));
    var id = 0;
    for (final (ask, frame) in [
      (() => bridge.newConversation(), {'type': 'newConversation'}),
      (() => bridge.stopTurn(), {'type': 'stop'}),
      (() => bridge.decide('t', confirm: false), {'type': 'decide', 'token': 't', 'confirm': false}),
      (
        () => bridge.pay('t', method: 'card', advance: true),
        {
          'type': 'decide',
          'token': 't',
          'confirm': true,
          'payment': {'method': 'card', 'advance': true},
        },
      ),
      (() => bridge.undo('t'), {'type': 'undo', 'token': 't'}),
      (() => bridge.recheck('t'), {'type': 'recheck', 'token': 't'}),
      (() => bridge.retryTurn(), {'type': 'retry'}),
      (() => bridge.installSpeechModel(), {'type': 'installSpeechModel'}),
      (() => bridge.openConversation('a'), {'type': 'open', 'conversation': 'a'}),
      (() => bridge.deleteConversation('a'), {'type': 'delete', 'conversation': 'a'}),
    ]) {
      final asked = ask();
      expect(await desk.receive(), {'id': ++id, ...frame});
      desk.send({'type': 'done', 'request': id});
      await asked;
    }
    // Those that read are answered with what came for them.
    final page = bridge.conversations(after: after), part = bridge.messagesBefore('a', 5);
    expect(await desk.receive(), {
      'id': ++id,
      'type': 'conversations',
      'after': {'updatedAt': 70, 'id': 'a'},
    });
    expect(await desk.receive(), {'id': ++id, 'type': 'messages', 'conversation': 'a', 'before': 5});
    desk
      ..send({
        'type': 'messages',
        'request': id,
        'messages': [
          {'kind': 'assistant', 'text': 'x', 'createdAt': 1, 'images': 0},
        ],
        'from': 4,
        'more': true,
      })
      ..send({'type': 'done', 'request': id})
      ..send({
        'type': 'conversations',
        'request': id - 1,
        'items': [
          {'id': 'b', 'title': 'B', 'updatedAt': 60},
        ],
        'more': false,
      })
      ..send({'type': 'done', 'request': id - 1});
    expect(((await part).from, (await part).more), (4, true));
    expect((await page).items.single.updatedAt.millisecondsSinceEpoch, 60);
  });

  test('a refused delete says why', () async {
    final (_, desk, _) = await login();
    final deleting = expectLater(
      bridge.deleteConversation('a'),
      throwsA(
        isA<BridgeFailure>().having((failure) => failure.key, 'key', 'assistant.errors.deleteWhileRunning').having(
          (failure) => failure.values,
          'values',
          {'count': '2'},
        ),
      ),
    );
    await desk.receive();
    desk.send({
      'type': 'failed',
      'request': 1,
      'message': {
        'key': 'assistant.errors.deleteWhileRunning',
        'params': {'count': 2},
      },
    });
    await deleting;
  });

  test('what the computer takes besides text may change', () async {
    final (_, desk, events) = await login();
    desk.send({'type': 'connectivity', 'offline': false, 'canCreatePatients': true, 'photos': 3, 'voice': true});
    await until(() => events.length == 2);
    final media = (events.last as MediaAccessChanged).media;
    expect((media.photos, media.voice, media.speech), (3, true, null));

    // What the computer lacks for speech, and how far its download is.
    for (final (offer, downloading) in [
      ({'version': '1.0.0', 'size': 5}, 40),
      (null, null),
    ]) {
      final before = events.length;
      desk.send({
        'type': 'connectivity',
        'offline': false,
        'canCreatePatients': true,
        'photos': 3,
        'voice': offer == null,
        'speechModel': {'installed': offer == null, 'offer': offer, 'downloading': downloading},
      });
      await until(() => events.length == before + 2);
      final speech = (events.last as MediaAccessChanged).media.speech!;
      expect(
        (speech.installed, speech.offer?.version, speech.offer?.size, speech.downloading),
        (offer == null, offer == null ? null : '1.0.0', offer == null ? null : 5, downloading),
      );
    }
  });

  /// The computer takes the attachment of request [id], [size] bytes long.
  Future<void> take(Desk desk, int id, String kind, int size) async {
    expect(await desk.receive(), {'id': id, 'type': 'attach', 'kind': kind, 'size': size});
    expect((await desk.receivePiece(id)).length, size);
    desk
      ..send({'type': 'received', 'request': id, 'bytes': size})
      ..send({'type': 'done', 'request': id});
  }

  /// FR-37.
  test('photos go ahead of their message, which names them', () async {
    final (_, desk, _) = await login();
    final progress = <double>[];
    final sending = bridge.sendTurn('look', photos: [Uint8List(30), Uint8List(10)], onProgress: progress.add);
    await take(desk, 1, 'photo', 30);
    await take(desk, 2, 'photo', 10);
    // The first message of a session starts its conversation.
    expect(await desk.receive(), {'id': 3, 'type': 'newConversation'});
    desk
      ..send({
        'type': 'conversation',
        'id': 'a',
        'state': 'open',
        'messages': <Json>[],
        'from': 1,
        'more': false,
        'live': <Json>[],
      })
      ..send({'type': 'done', 'request': 3});
    expect(await desk.receive(), {
      'id': 4,
      'type': 'send',
      'text': 'look',
      'timeZone': '',
      'photos': [1, 2],
    });
    desk.send({'type': 'done', 'request': 4});
    await sending;
    expect((progress.first, progress.last), (0, 1));
    expect(progress, containsAllInOrder([0.75, 1]));
    expect([...progress]..sort(), progress);

    // Without photos nothing of them is named.
    final words = bridge.sendTurn('words');
    expect(await desk.receive(), {'id': 5, 'type': 'send', 'text': 'words', 'timeZone': ''});
    desk.send({'type': 'done', 'request': 5});
    await words;
  });

  /// FR-27.
  test('a recording becomes text, also before the first message', () async {
    final (_, desk, _) = await login();
    final transcribing = bridge.transcribe(AttachmentKind.recording, Uint8List(9));
    await take(desk, 1, 'recording', 9);
    expect((await desk.receive())['type'], 'newConversation');
    desk
      ..send({
        'type': 'conversation',
        'id': 'a',
        'state': 'open',
        'messages': <Json>[],
        'from': 1,
        'more': false,
        'live': <Json>[],
      })
      ..send({'type': 'done', 'request': 2});
    expect(await desk.receive(), {'id': 3, 'type': 'transcribe', 'attachment': 1, 'timeZone': ''});
    desk
      ..send({'type': 'transcript', 'request': 3, 'text': 'heard'})
      ..send({'type': 'done', 'request': 3});
    expect(await transcribing, 'heard');
    final dropping = bridge.discardTranscript();
    expect(await desk.receive(), {'id': 4, 'type': 'discardTranscript'});
    desk.send({'type': 'done', 'request': 4});
    await dropping;

    // «توقف» while the computer listens is the computer's to answer.
    final stopped = expectLater(
      bridge.transcribe(AttachmentKind.audioFile, Uint8List(9)),
      throwsA(isA<BridgeFailure>().having((failure) => failure.key, 'key', BridgeFailure.stopped.key)),
    );
    await take(desk, 5, 'audioFile', 9);
    expect((await desk.receive())['type'], 'transcribe');
    final stopping = bridge.stopTurn();
    expect(await desk.receive(), {'id': 7, 'type': 'stop'});
    desk
      ..send({
        'type': 'failed',
        'request': 6,
        'message': {'key': BridgeFailure.stopped.key},
      })
      ..send({'type': 'done', 'request': 7});
    await stopping;
    await stopped;
  });

  test('photos that are stopped or refused take their message with them', () async {
    final (_, desk, _) = await login();
    final photos = [Uint8List(9), Uint8List(9)];
    final stopped = expectLater(bridge.sendTurn('x', photos: photos), throwsA(BridgeFailure.stopped));
    await take(desk, 1, 'photo', 9);
    expect((await desk.receive())['id'], 2);
    await desk.receivePiece(2);
    await expectLater(bridge.sendTurn('y', photos: photos), throwsA(BridgeFailure.unexpected), reason: 'one at a time');
    await bridge.stopTurn();
    await stopped;
    expect(await desk.receive(), {'id': 3, 'type': 'dropAttachments'});
    desk.send({'type': 'done', 'request': 3});

    final refused = expectLater(
      bridge.sendTurn('x', photos: photos),
      throwsA(isA<BridgeFailure>().having((failure) => failure.key, 'key', 'mobile.photos.max')),
    );
    await take(desk, 4, 'photo', 9);
    await desk.receive();
    await desk.receivePiece(5);
    desk.send({
      'type': 'failed',
      'request': 5,
      'message': {
        'key': 'mobile.photos.max',
        'params': {'number': 1},
      },
    });
    await refused;
    expect((await desk.receive())['type'], 'dropAttachments', reason: 'the first one is not kept there');
    expect(await desk.isQuiet(), isTrue, reason: 'no message without its photos');
  });

  test('while the link is down the computer is searched for, and the conversation comes anew', () async {
    final (_, desk, events) = await login();
    await until(() => !finder.runs);
    // Its address changes with the link.
    final moved = await TestComputer.start();
    addTearDown(moved.stop);
    await computer.stop();
    desk.dropLink();
    await until(() => finder.runs);
    expect((events.single as LinkChanged).reconnecting, isTrue);
    await bridge.forgetConversation();
    finder.addresses = [moved.address];
    finder.changed!();
    final back = await moved.next();
    expect(await back.receive(), {'type': 'resume', 'secret': 's1', 'lastSeq': null});
    back.send({
      ...connected,
      'conversation': {
        'id': 'a',
        'state': 'busy',
        'messages': <Json>[],
        'from': 1,
        'more': false,
        'live': [
          {'kind': 'sent', 'text': 'x', 'images': 2},
          {'kind': 'sent', 'text': 'y'},
        ],
      },
    });
    await until(() => !finder.runs);
    final view = events.whereType<ConversationOpened>().single.conversation!;
    expect((view.id, view.state), ('a', ConversationState.busy));
    expect([for (final sent in view.live.cast<SentEvent>()) sent.photos], [2, 0]);
  });

  test('a computer suggests what to ask, and an older one is not asked', () async {
    final (old, _, _) = await login();
    final read = <List<Suggestion>>[];
    await bridge.suggestions(read.add);
    expect(read, isEmpty);
    await bridge.disconnect(old);

    final outcome = bridge.login('user10', 'secret');
    final (desk, _) = await asking();
    desk.send({...connected, 'suggestions': true});
    await outcome;
    var asked = bridge.suggestions(read.add);
    final Json frame = await desk.receive();
    expect(frame['type'], 'suggestions');
    desk
      ..send({
        'type': 'suggestions',
        'request': frame['id'],
        'items': [
          {'kind': 'doctorToday', 'doctor': 'D'},
          {'kind': 'tomorrow'},
          {'kind': 'nextAppointment', 'patient': 'P'},
          {'kind': 'book', 'patient': 'Q', 'doctor': null},
        ],
      })
      ..send({
        'type': 'suggestions',
        'request': frame['id'],
        'items': [
          {'kind': 'text', 'text': ' One\n line '},
          {'kind': 'of a newer computer', 'x': 1},
          {'kind': 'text', 'text': ' '},
          {'kind': 'text', 'text': 'x' * 201},
        ],
      })
      ..send({'type': 'done', 'request': frame['id'], 'seq': 1});
    await asked;
    expect(read.length, 2);
    final [day as DaySuggestion, tomorrow as DaySuggestion, next as NextAppointmentSuggestion, book as BookSuggestion] =
        read.first;
    expect((day.doctor, day.tomorrow, tomorrow.doctor, tomorrow.tomorrow), ('D', false, null, true));
    expect((next.patient, book.patient, book.doctor), ('P', 'Q', null));
    expect((read.last.single as TextSuggestion).text, 'One line');

    // Only the end of it came.
    read.clear();
    asked = bridge.suggestions(read.add);
    desk.send({'type': 'done', 'request': (await desk.receive())['id'], 'seq': 2});
    await asked;
    expect(read, isEmpty);
  });

  test('a scanned code opens a session', () async {
    await getKnown();
    final id = (await search()).computers.single.id;
    final requested = bridge.requestQr(id);
    final (desk, frame) = await asking();
    expect(frame, {'type': 'qrRequest', 'key': firstKey, 'phone': testPhone});
    desk.send({'type': 'qrShown'});
    expect(await requested, QrRequestOutcome.shown);
    expect(await bridge.submitQr('foreign'), isA<QrWrongComputer>());
    final submitted = bridge.submitQr('DQR1.${'a' * 32}.$id');
    expect(await desk.receive(), {'type': 'qrSubmit', 'code': 'a' * 32});
    desk.send(connected);
    final session = (await submitted as QrConnected).session;
    expect((session.fullName, session.hostname), ('Test User', 'DESKTOP-TEST'));
    expect(closings, isEmpty);
    await bridge.disconnect(session);
    expect((await desk.receive())['type'], 'disconnect');
  });

  test('the scanner hears why the computer closed the code, but not of one the colleague left', () async {
    await getKnown();
    final id = (await search()).computers.single.id;
    Future<Desk> show() async {
      final requested = bridge.requestQr(id);
      final (desk, _) = await asking();
      desk.send({'type': 'qrShown'});
      await requested;
      return desk;
    }

    for (final (key, expected) in [
      ('mobile.errors.qrInvalid', QrCloseReason.expired),
      ('mobile.errors.qrCancelled', QrCloseReason.cancelledOnComputer),
      ('mobile.errors.other', BridgeFailure.unexpected),
    ]) {
      closings.clear();
      final desk = await show();
      desk.send({
        'type': 'refused',
        'message': {'key': key},
      });
      await until(() => closings.isNotEmpty);
      expect(closings, [expected]);
    }
    closings.clear();
    final desk = await show();
    await bridge.closeQr();
    expect(await desk.isLeft(), isTrue);
    expect(closings, isEmpty);
  });

  test('a computer shows a code only to a phone it knows', () async {
    // Never logged in with the password there: nothing is asked of it.
    var listed = (await search()).computers.single;
    expect(listed.known, isFalse);
    expect(await bridge.requestQr(listed.id), QrRequestOutcome.loginFirst);
    expect(keys.kept, isNull);

    await getKnown();
    listed = (await search()).computers.single;
    expect(listed.known, isTrue);

    // Its own login key changes with every login, and it still is the same computer. Another colleague there is not.
    computer.certificate = const TestCertificate(secret: 6);
    expect((await search()).computers.single.known, isTrue);
    computer.certificate = const TestCertificate(user: 11);
    expect((await search()).computers.single.known, isFalse);
    computer.certificate = const TestCertificate();
    await search();

    // The next login shows the key it has, and gets another.
    final (session, _, _) = await login(key: firstKey, newKey: secondKey);
    await bridge.disconnect(session);

    // The computer forgot the phone: so does the phone.
    listed = (await search()).computers.single;
    final requested = bridge.requestQr(listed.id);
    final (desk, frame) = await asking();
    expect(frame, {'type': 'qrRequest', 'key': secondKey, 'phone': testPhone});
    desk.send({
      'type': 'refused',
      'message': {'key': 'mobile.errors.phoneUnknown'},
    });
    expect(await requested, QrRequestOutcome.loginFirst);
    await until(() => states.isNotEmpty && states.last.computers.any((computer) => !computer.known));
    expect(await bridge.requestQr(listed.id), QrRequestOutcome.loginFirst);
  });

  test('a computer that shows no code', () async {
    await getKnown();
    final id = (await search()).computers.single.id;
    for (final (key, outcome) in [
      ('mobile.errors.qrBusy', completion(QrRequestOutcome.busy)),
      ('mobile.errors.other', throwsA(BridgeFailure.unexpected)),
    ]) {
      final requested = expectLater(bridge.requestQr(id), outcome);
      final (desk, _) = await asking();
      desk.send({
        'type': 'refused',
        'message': {'key': key},
      });
      await requested;
    }
    // The list is asked again before the screen says it was refreshed (FR-10).
    states.clear();
    computer.certificate = null;
    expect(await bridge.requestQr(id), QrRequestOutcome.unavailable);
    await Future<void>.value();
    expect(states.single.status, DiscoveryStatus.noAccount);
  });
}
