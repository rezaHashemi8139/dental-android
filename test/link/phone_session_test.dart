import 'dart:async';
import 'dart:collection';
import 'dart:typed_data';

import 'package:dental_mobile/bridge/assistant_models.dart';
import 'package:dental_mobile/bridge/bridge_client.dart';
import 'package:dental_mobile/bridge/bridge_json.dart';
import 'package:dental_mobile/bridge/link/computers.dart';
import 'package:dental_mobile/bridge/link/link.dart';
import 'package:dental_mobile/bridge/link/phone_session.dart';
import 'package:dental_mobile/platform/elapsed_clock.dart';
import 'package:flutter_test/flutter_test.dart';

import '../support/files.dart';
import '../support/test_computer.dart';

const soon = Duration(seconds: 5);
const notYet = Duration(milliseconds: 700);

Json connected(String secret, int lastSeq) => {
  'type': 'connected',
  'computer': 'DESKTOP-TEST',
  'resumeSecret': secret,
  'resumed': true,
  'lastSeq': lastSeq,
  'lastRequest': 0,
  'running': <int>[],
  'offline': false,
  'canCreatePatients': true,
  'photos': 3,
  'voice': true,
  'conversation': null,
};

Json conversation(String id, String state) => {
  'id': id,
  'state': state,
  'messages': <Json>[],
  'from': 1,
  'more': false,
  'live': <Json>[],
};

Json text(int seq) => {
  'seq': seq,
  'type': 'assistant',
  'conversation': 'c1',
  'event': {'kind': 'text', 'text': '$seq'},
};

/// An event as a line, for short expectations.
String line(SessionEvent event) => switch (event) {
  AssistantUpdate(event: TextEvent(:final text)) => 'text $text',
  AssistantUpdate(:final event) => '${event.runtimeType}',
  ConversationOpened(:final conversation) => 'conversation ${conversation?.id} ${conversation?.state.name}',
  LinkChanged(:final reconnecting) => reconnecting ? 'down' : 'up',
  ComputerOfflineChanged(:final offline) => 'status offline=$offline',
  MediaAccessChanged(:final media) => 'photos=${media.photos} voice=${media.voice}',
  FileOffered(:final file, :final name, :final size) => 'file $file $name $size',
  FileOfferEnded(:final file, :final reason) => 'no file $file ${reason.key}',
  SessionEnded(:final reason) => 'ended ${reason.name}',
};

/// A session with a computer of the test, showing conversation c1.
class Phone {
  static Future<Phone> open({ElapsedClock? clock, Duration? hiddenSince}) async {
    final phone = Phone._();
    phone.computer = await TestComputer.start();
    phone.computers = await testComputers();
    addTearDown(() async {
      phone.session.disconnect();
      await phone.computer.stop();
    });
    final open = await phone.link();
    phone.session = PhoneSession(
      (computer: open, connected: {...connected('s1', 0), 'conversation': conversation('c1', 'open')}),
      clock: clock ?? () => Duration.zero,
      reach: (_) async {
        // Without an answer of the test nobody is there; a little later, so that waiting is not busy.
        if (phone.answers.isEmpty) await Future<void>.delayed(const Duration(milliseconds: 50));
        return phone.answers.isEmpty ? const ReachedNobody() : phone.answers.removeFirst();
      },
      hiddenSince: hiddenSince,
      onLink: (_) {},
      onEnd: (_) => phone.ended++,
    );
    phone.session.session.events.map(line).listen(phone._lines.add);
    return phone;
  }

  Phone._();

  late final TestComputer computer;
  late final Computers computers;
  late final PhoneSession session;
  late Desk desk;
  int ended = 0;

  /// What looking for the computer finds next.
  final answers = Queue<Reached>();
  final _lines = StreamController<String>();
  late final _next = StreamIterator(_lines.stream);
  Future<bool>? _moving;

  /// A new link: the computer as the phone sees it; its own side is [desk].
  Future<OpenComputer> link() async {
    final found = await computers.askAll([computer.at]);
    desk = await computer.next();
    return found.computers.single;
  }

  Future<String> next([Duration time = soon]) async {
    await (_moving ??= _next.moveNext()).timeout(time);
    _moving = null;
    return _next.current;
  }

  Future<List<String>> take(int count) async => [for (var i = 0; i < count; i++) await next()];

  Future<bool> get isQuiet async {
    try {
      await (_moving ??= _next.moveNext()).timeout(notYet);
      return false;
    } on TimeoutException {
      return true;
    }
  }

  /// The computer is found again: its side of the new link, and what the phone resumed with.
  Future<Json> back(Json answer) async {
    answers.add(ReachedOpen(await link()));
    final resume = await desk.receive();
    desk.send(answer);
    return resume;
  }

  Future<Object?> send(String text) => session.request({'type': 'send', 'text': text, 'timeZone': ''});
}

/// The key a request failed with; null when it is done.
Future<String?> failure(Future<Object?> request) async {
  try {
    await request;
    return null;
  } on BridgeFailure catch (failure) {
    return failure.key;
  }
}

Json message(String key) => {'key': key};

void main() {
  /// P-1, MC-10: whoever ends it, the session says so once, so that its keys can be dropped.
  test('a session says when it is over', () async {
    for (final (key, reason) in [
      ('mobile.ended.locked', 'computerSessionEnded'),
      ('mobile.ended.byComputer', 'byComputer'),
      ('mobile.ended.replaced', 'replaced'),
      ('mobile.errors.roleNotAllowed', 'roleRemoved'),
      ('mobile.other', 'linkLost'),
    ]) {
      final phone = await Phone.open();
      final waiting = failure(phone.session.request(const {'type': 'stop'}));
      phone.desk.send({'type': 'ended', 'message': message(key)});
      expect(await phone.next(), 'ended $reason');
      expect(phone.ended, 1);
      expect(await waiting, 'mobile.errors.unexpected');
      expect(await failure(phone.session.request(const {'type': 'stop'})), 'mobile.errors.unexpected');
    }
    final phone = await Phone.open();
    phone.session.disconnect();
    expect(phone.ended, 1);
    expect((await phone.desk.receive())['type'], 'disconnect');
    expect(await phone.desk.isLeft(), isTrue);
    expect(await phone.isQuiet, isTrue, reason: 'the screens asked for it');
  });

  /// AC-36, AC-44, AC-45: after a drop the phone resumes with its secret and the number of its last frame, gets what it
  /// missed once, and proves at once that the new secret arrived.
  test('a dropped link comes back', () async {
    final phone = await Phone.open();
    final sent = phone.send('سلام');
    expect(await phone.desk.receive(), {'id': 1, 'type': 'send', 'text': 'سلام', 'timeZone': ''});
    phone.desk.send(text(4));
    expect(await phone.next(), 'text 4');
    phone.desk.dropLink();
    expect(await phone.next(), 'down');
    expect(phone.session.reconnecting, isTrue);

    final answer = {
      ...connected('s2', 4),
      'lastRequest': 1,
      'running': [1],
    };
    expect(await phone.back(answer), {'type': 'resume', 'secret': 's1', 'lastSeq': 4});
    expect(await phone.take(3), ['status offline=false', 'photos=3 voice=true', 'up']);
    expect((await phone.desk.receive())['type'], 'ping');
    phone.desk
      ..send(text(4))
      ..send(text(5))
      ..send({'seq': 6, 'type': 'done', 'request': 1});
    expect(await phone.next(), 'text 5', reason: '4 was shown already');
    expect(await failure(sent), isNull);
  });

  /// A request lost with the link fails and is never sent again; one that ended meanwhile is settled.
  test('requests have one true outcome', () async {
    final phone = await Phone.open();
    final taps = <Future<String?>>[];
    for (var tap = 0; tap < 3; tap++) {
      taps.add(failure(phone.session.request(const {'type': 'decide', 'token': 't', 'confirm': true})));
      await phone.desk.receive();
    }
    final list = failure(phone.session.request(const {'type': 'conversations', 'after': null}));
    await phone.desk.receive();
    phone.desk.dropLink();
    expect(await phone.next(), 'down');
    expect(await list, 'mobile.errors.unexpected', reason: 'a list is asked for again by the screen');
    expect(await failure(phone.session.request(const {'type': 'stop'})), notArrived.key);

    await phone.back({...connected('s2', 0), 'lastRequest': 2});
    expect(await taps[2], notArrived.key);
    expect(await phone.take(3), ['status offline=false', 'photos=3 voice=true', 'up']);
    phone.desk
      ..send({'seq': 1, 'type': 'failed', 'request': 1, 'message': message('assistant.errors.cardExpired')})
      ..send({'type': 'pong'});
    expect(await taps[0], 'assistant.errors.cardExpired');
    expect(await taps[1], isNull, reason: 'its answer is kept no more, but it ended');
    expect((await phone.desk.receive())['type'], 'ping');
    expect(await phone.desk.isQuiet(), isTrue, reason: 'nothing was sent again');
  });

  test('a download on the computer outlives the link of the phone that asked for it', () async {
    final phone = await Phone.open();
    for (final (id, end) in [
      (1, {'type': 'done'}),
      (
        2,
        {
          'type': 'failed',
          'message': {
            'key': 'speechModel.errors.failed',
            'params': {'details': 'x'},
          },
        },
      ),
    ]) {
      final installing = failure(phone.session.request({'type': 'installSpeechModel'}));
      expect((await phone.desk.receive())['type'], 'installSpeechModel');
      phone.desk.dropLink();
      expect(await phone.next(), 'down');
      await phone.back({
        ...connected('s${id + 1}', id - 1),
        'lastRequest': id,
        'running': [id],
      });
      expect((await phone.take(3)).last, 'up');
      expect((await phone.desk.receive())['type'], 'ping');
      phone.desk.send({'type': 'pong'});
      phone.desk.send({...end, 'request': id, 'seq': id});
      expect(await installing, id == 1 ? null : 'speechModel.errors.failed');
    }
  });

  /// FR-19, AC-74: once the screens dropped their content, no event passes before the conversation came anew, on the same
  /// link or on the next one.
  test('a dropped conversation comes anew', () async {
    final phone = await Phone.open();
    phone.session.forgetConversation();
    expect(await phone.desk.receive(), {'id': 1, 'type': 'open', 'conversation': 'c1'});
    phone.desk
      ..send(text(1))
      ..send({...conversation('c1', 'ended'), 'type': 'conversation', 'seq': 2})
      ..send({'seq': 3, 'type': 'done', 'request': 1});
    expect(await phone.next(), 'conversation c1 ended');
    expect(await phone.isQuiet, isTrue);

    phone.desk.dropLink();
    expect(await phone.next(), 'down');
    phone.session.forgetConversation();
    final resume = await phone.back({
      ...connected('s2', 9),
      'resumed': false,
      'conversation': conversation('c1', 'gone'),
    });
    expect(resume['lastSeq'], isNull);
    expect(await phone.take(4), ['conversation c1 gone', 'status offline=false', 'photos=3 voice=true', 'up']);
    await phone.desk.receive();
    // The next message starts a new one, and goes into it.
    final sent = phone.send('سلام');
    expect(await phone.desk.receive(), {'id': 2, 'type': 'newConversation'});
    phone.desk
      ..send({...conversation('c2', 'open'), 'type': 'conversation', 'seq': 10})
      ..send({'seq': 11, 'type': 'done', 'request': 2});
    expect(await phone.next(), 'conversation c2 open');
    expect(await phone.desk.receive(), {'id': 3, 'type': 'send', 'text': 'سلام', 'timeZone': ''});
    phone.desk.send({'seq': 12, 'type': 'done', 'request': 3});
    expect(await failure(sent), isNull);
  });

  /// RC-5, AC-82: a refused newer secret falls back to the one before it, once; then the session is over.
  test('the older secret is the way back', () async {
    final phone = await Phone.open();
    phone.desk.dropLink();
    await phone.next();
    await phone.back(connected('s2', 0));
    await phone.take(3);
    // No pong: whether the computer still counts s1 is not known.
    phone.desk.dropLink();
    expect(await phone.next(), 'down');
    final refused = {'type': 'refused', 'message': message('mobile.ended.lost')};
    expect((await phone.back(refused))['secret'], 's2');
    expect((await phone.back(refused))['secret'], 's1');
    expect(await phone.next(), 'ended linkLost');
  });

  test('a phone removed on the computer while it was away does not come back', () async {
    final phone = await Phone.open();
    phone.desk.dropLink();
    await phone.next();
    await phone.back({'type': 'refused', 'message': message('mobile.ended.byComputer')});
    expect(await phone.next(), 'ended byComputer');
  });

  /// AC-78: another key or no open account at the computer's address, twice, means that its session is over; a computer
  /// that does not answer may come back.
  test('a closed account ends the session', () async {
    final phone = await Phone.open();
    phone.answers.addAll(const [ReachedOther(), ReachedNobody(), ReachedOther()]);
    phone.desk.dropLink();
    expect(await phone.next(), 'down');
    await expectLater(phone.next(const Duration(seconds: 4)), throwsA(isA<TimeoutException>()));
    phone.answers.add(const ReachedOther());
    phone.session.setAddresses(const []);
    expect(await phone.next(), 'ended computerSessionEnded');
  });

  /// AC-73, MC-2: 2 minutes in the background close the link, not the session: hours later it comes back, once the app is
  /// on screen. A login that finished in the background is the same.
  test('a locked phone comes back after hours', () async {
    var now = const Duration(seconds: 100);
    final phone = await Phone.open(clock: () => now, hiddenSince: now);
    expect(await phone.isQuiet, isTrue);
    now += hiddenLimit;
    expect(await phone.next(), 'down');
    now = const Duration(hours: 6);
    phone.answers.add(ReachedOpen(await phone.link()));
    expect(await phone.isQuiet, isTrue, reason: 'not in the background');
    phone.session.setVisible(visible: true);
    expect((await phone.desk.receive())['secret'], 's1');
    phone.desk.send(connected('s2', 0));
    expect(await phone.take(3), ['status offline=false', 'photos=3 voice=true', 'up']);
  });

  /// FR-37: at most two pieces are ahead of the computer, so «توقف» and pings never wait for the rest.
  test('an attachment goes in pieces', () async {
    final phone = await Phone.open();
    final data = Uint8List.fromList([for (var byte = 0; byte < pieceBytes * 3 + 7; byte++) byte & 0xff]);
    final progress = <int>[];
    final attached = failure(phone.session.attach(AttachmentKind.photo, data, onProgress: progress.add));
    expect(await phone.desk.receive(), {'id': 1, 'type': 'attach', 'kind': 'photo', 'size': data.length});
    final arrived = BytesBuilder();
    for (var piece = 0; piece < 2; piece++) {
      arrived.add(await phone.desk.receivePiece(1));
    }
    expect(await phone.desk.isQuiet(), isTrue);
    unawaited(failure(phone.session.request(const {'type': 'stop'})));
    expect((await phone.desk.receive())['type'], 'stop', reason: 'nothing else before the computer has a piece');
    final told = <int>[];
    while (arrived.length < data.length) {
      told.add(arrived.length - pieceBytes);
      phone.desk.send({'type': 'received', 'request': 1, 'bytes': told.last});
      arrived.add(await phone.desk.receivePiece(1));
    }
    expect(arrived.takeBytes(), data);
    phone.desk.send({'seq': 1, 'type': 'done', 'request': 1});
    expect(await attached, isNull);
    expect(progress, told);
  });

  /// AC-103: an attachment ends with its link, and nothing is sent again by itself. A stopped one tells the computer.
  test('an attachment ends with its link', () async {
    final phone = await Phone.open();
    Future<String?> attach(int size) => failure(phone.session.attach(AttachmentKind.recording, Uint8List(size)));
    final stopped = attach(pieceBytes * 3);
    await phone.desk.receive();
    await phone.desk.receivePiece(1);
    await phone.desk.receivePiece(1);
    expect(await attach(1), 'mobile.errors.unexpected', reason: 'one at a time');
    phone.session.dropAttachments();
    expect(await stopped, BridgeFailure.stopped.key);
    expect((await phone.desk.receive())['type'], 'dropAttachments');
    phone.desk
      ..send({'seq': 1, 'type': 'failed', 'request': 1, 'message': message('mobile.errors.unexpected')})
      ..send({'seq': 2, 'type': 'done', 'request': 2});
    expect(await phone.isQuiet, isTrue, reason: 'whoever stopped it knows');

    final cut = attach(10);
    await phone.desk.receive();
    phone.desk.dropLink();
    expect((await phone.next(), await cut), ('down', notArrived.key));
    await phone.back(connected('s2', 2));
    await phone.take(3);
    expect((await phone.desk.receive())['type'], 'ping');
    expect(await phone.desk.isQuiet(), isTrue, reason: 'nothing was sent again');
    phone.desk.dropLink();
    await phone.next();
    expect(await attach(10), notArrived.key);
  });

  /// Nothing goes over before the computer says where the file goes, then two pieces ahead of what it has written.
  test('a file goes to the computer', () async {
    final phone = await Phone.open();
    final content = someBytes(pieceBytes * 3 + 7);
    final told = <Object>[];
    final sent = failure(
      phone.session.sendFile(
        'a.pdf',
        content.length,
        MemoryFile(content),
        onAccepted: () => told.add('accepted'),
        onProgress: told.add,
      ),
    );
    expect(await phone.desk.receive(), {'id': 1, 'type': 'sendFile', 'name': 'a.pdf', 'size': content.length});
    expect(await phone.desk.isQuiet(), isTrue);
    phone.desk.send({'type': 'fileAccepted', 'request': 1});
    final arrived = BytesBuilder();
    arrived.add(await phone.desk.receivePiece(1));
    arrived.add(await phone.desk.receivePiece(1));
    expect(await phone.desk.isQuiet(), isTrue);
    for (var written = pieceBytes; arrived.length < content.length; written += pieceBytes) {
      phone.desk.send({'type': 'received', 'request': 1, 'bytes': written});
      arrived.add(await phone.desk.receivePiece(1));
    }
    expect(arrived.takeBytes(), content);
    phone.desk.send({'seq': 1, 'type': 'done', 'request': 1});
    expect(await sent, isNull);
    expect(told, ['accepted', pieceBytes, pieceBytes * 2]);
  });

  test('a file that is not wanted, stopped, unreadable or cut does not arrive', () async {
    final phone = await Phone.open();
    Future<String?> send(int size, [int? really]) =>
        failure(phone.session.sendFile('a', size, MemoryFile(someBytes(really ?? size))));

    final declined = send(5);
    await phone.desk.receive();
    expect(await send(1), 'mobile.errors.unexpected', reason: 'one at a time');
    phone.desk.send({'seq': 1, 'type': 'failed', 'request': 1, 'message': message('mobile.files.declined')});
    expect(await declined, 'mobile.files.declined');

    final stopped = send(5);
    await phone.desk.receive();
    phone.session.stopSending();
    expect(await stopped, BridgeFailure.stopped.key);
    expect(await phone.desk.receive(), {'type': 'stopFile', 'request': 2});
    phone.desk.send({'seq': 2, 'type': 'failed', 'request': 2, 'message': message('mobile.files.cancelled')});

    final shorter = send(5, 3);
    await phone.desk.receive();
    phone.desk.send({'type': 'fileAccepted', 'request': 3});
    expect(await shorter, 'mobile.files.unreadable');
    expect(await phone.desk.receive(), {'type': 'stopFile', 'request': 3});

    final cut = send(5);
    await phone.desk.receive();
    phone.desk.dropLink();
    expect((await phone.next(), await cut), ('down', 'mobile.files.broken'));
  });

  /// Android cuts the network while its own screen asks for a file.
  test('a file picked while the link was down waits for the next one', () async {
    final phone = await Phone.open();
    Future<String?> send() => failure(phone.session.sendFile('a', 5, MemoryFile(someBytes(5))));
    phone.desk.dropLink();
    expect(await phone.next(), 'down');
    final stopped = send();
    expect(await send(), 'mobile.errors.unexpected', reason: 'one at a time');
    phone.session.stopSending();
    expect(await stopped, BridgeFailure.stopped.key);

    final waiting = send();
    await phone.back(connected('s2', 0));
    expect(await phone.take(3), ['status offline=false', 'photos=3 voice=true', 'up']);
    expect((await phone.desk.receive())['type'], 'ping');
    expect((await phone.desk.receive())['type'], 'sendFile');
    phone.desk.send({'seq': 1, 'type': 'done', 'request': 1});
    expect(await waiting, isNull);

    phone.desk.dropLink();
    expect(await phone.next(), 'down');
    final ended = send();
    phone.session.disconnect();
    expect(await ended, 'mobile.files.broken');
  });

  test('a file picked in the background waits until the link proved itself', () async {
    final phone = await Phone.open(clock: elapsedClock());
    phone.session.setVisible(visible: false);
    final waiting = failure(phone.session.sendFile('a', 5, MemoryFile(someBytes(5))));
    expect(await phone.desk.isQuiet(), isTrue);
    phone.session.setVisible(visible: true);
    expect((await phone.desk.receive())['type'], 'ping');
    expect(await phone.desk.isQuiet(), isTrue);
    phone.desk.send({'type': 'pong'});
    expect((await phone.desk.receive())['type'], 'sendFile');
    phone.desk.send({'seq': 1, 'type': 'done', 'request': 1});
    expect(await waiting, isNull);
  });

  test('a file comes from the computer', () async {
    final phone = await Phone.open();
    final content = someBytes(pieceBytes + 9);
    phone.desk.send({'type': 'fileOffer', 'file': 1, 'name': 'a.pdf', 'size': content.length});
    expect(await phone.next(), 'file 1 a.pdf ${content.length}');
    expect(await phone.desk.isQuiet(), isTrue);
    final target = MemoryTarget();
    final progress = <int>[];
    final taken = failure(phone.session.takeFile(1, target, onProgress: progress.add));
    expect(await phone.desk.receive(), {'type': 'takeFile', 'file': 1});
    phone.desk
      ..sendPiece(1, content.sublist(0, pieceBytes))
      ..sendPiece(1, content.sublist(pieceBytes));
    expect(await phone.desk.receive(), {'type': 'fileReceived', 'file': 1, 'bytes': pieceBytes});
    expect(await phone.desk.receive(), {'type': 'fileReceived', 'file': 1, 'bytes': content.length});
    expect(await phone.desk.receive(), {'type': 'fileEnded', 'file': 1, 'end': 'saved'});
    expect(await taken, isNull);
    expect(target.content, content);
    expect((target.finished, target.discarded), (true, false));
    expect(progress, [pieceBytes, content.length]);

    // An empty one has no pieces.
    phone.desk.send({'type': 'fileOffer', 'file': 2, 'name': 'b', 'size': 0});
    expect(await phone.next(), 'file 2 b 0');
    final empty = MemoryTarget();
    expect(await failure(phone.session.takeFile(2, empty)), isNull);
    expect(empty.finished, isTrue);
  });

  test('an unfinished file from the computer is deleted, however it ends', () async {
    final phone = await Phone.open();
    var number = 0;
    Future<(Future<String?>, MemoryTarget)> take({bool full = false}) async {
      phone.desk.send({'type': 'fileOffer', 'file': ++number, 'name': 'a', 'size': 10});
      await phone.next();
      final target = MemoryTarget()..full = full;
      final taken = failure(phone.session.takeFile(number, target));
      expect((await phone.desk.receive())['type'], 'takeFile');
      phone.desk.sendPiece(number, someBytes(4));
      if (!full) expect((await phone.desk.receive())['type'], 'fileReceived');
      return (taken, target);
    }

    Future<void> ends(Future<String?> taken, MemoryTarget target, String key, String? told) async {
      expect((await taken, target.discarded, target.finished), (key, true, false));
      if (told != null) expect(await phone.desk.receive(), {'type': 'fileEnded', 'file': number, 'end': told});
    }

    var (taken, target) = await take();
    phone.session.stopTaking();
    await ends(taken, target, BridgeFailure.stopped.key, 'cancelled');
    // One that was on its way already.
    phone.desk.sendPiece(number, someBytes(4));

    (taken, target) = await take(full: true);
    await ends(taken, target, 'mobile.files.failed', 'failed');

    (taken, target) = await take();
    phone.desk.sendPiece(number, someBytes(7));
    await ends(taken, target, 'mobile.files.failed', 'failed');

    (taken, target) = await take();
    phone.desk.send({'type': 'fileWithdrawn', 'file': number, 'message': message('mobile.files.unreadable')});
    await ends(taken, target, 'mobile.files.unreadable', null);

    (taken, target) = await take();
    phone.desk.dropLink();
    await ends(taken, target, 'mobile.files.broken', null);
    expect(await phone.next(), 'down');
  });

  test('an offered file is declined or withdrawn', () async {
    final phone = await Phone.open();
    Future<void> offer(int file) async {
      phone.desk.send({'type': 'fileOffer', 'file': file, 'name': 'a', 'size': 1});
      expect(await phone.next(), 'file $file a 1');
    }

    await offer(1);
    phone.session.declineFile(1);
    expect(await phone.desk.receive(), {'type': 'fileEnded', 'file': 1, 'end': 'declined'});

    await offer(2);
    phone.desk.send({'type': 'fileWithdrawn', 'file': 2, 'message': message('mobile.files.cancelled')});
    expect(await phone.next(), 'no file 2 mobile.files.cancelled');
    final target = MemoryTarget();
    expect(await failure(phone.session.takeFile(2, target)), 'mobile.files.broken', reason: 'the place came too late');
    expect(target.discarded, isTrue);
  });

  /// Android cuts the network while its own screen asks where to save the file.
  test('an offer without an answer outlives its link', () async {
    final phone = await Phone.open();
    var links = 1;
    Future<void> drop() async {
      phone.desk.dropLink();
      expect(await phone.next(), 'down');
    }

    /// The next link, where [open] is the offer still open; what the screens get after its state.
    Future<void> back(int? open) async {
      final offer = open == null ? null : {'file': open, 'name': 'a', 'size': 0};
      await phone.back({...connected('s${++links}', 0), 'fileOffer': offer});
      expect(await phone.take(3), ['status offline=false', 'photos=3 voice=true', 'up']);
    }

    Future<void> pinged() async => expect((await phone.desk.receive())['type'], 'ping');

    // The place was chosen while the link was down.
    phone.desk.send({'type': 'fileOffer', 'file': 1, 'name': 'a', 'size': 0});
    expect(await phone.next(), 'file 1 a 0');
    await drop();
    var target = MemoryTarget();
    var taken = failure(phone.session.takeFile(1, target));
    await back(1);
    await pinged();
    expect(await phone.desk.receive(), {'type': 'takeFile', 'file': 1});
    expect((await taken, target.finished), (null, true));
    expect((await phone.desk.receive())['end'], 'saved');

    // The phone never got the offer itself; the computer took it back during the next break.
    await drop();
    await back(2);
    expect(await phone.next(), 'file 2 a 0');
    await pinged();
    await drop();
    target = MemoryTarget();
    taken = failure(phone.session.takeFile(2, target));
    await back(null);
    expect(await phone.next(), 'no file 2 mobile.files.broken');
    expect((await taken, target.discarded), ('mobile.files.broken', true));

    // Declined, or stopped after the choice, while nobody could be told.
    for (final file in [3, 4]) {
      await drop();
      await back(file);
      expect(await phone.next(), 'file $file a 0');
      await pinged();
      await drop();
      if (file == 3) {
        phone.session.declineFile(file);
      } else {
        target = MemoryTarget();
        taken = failure(phone.session.takeFile(file, target));
        phone.session.stopTaking();
        expect((await taken, target.discarded), (BridgeFailure.stopped.key, true));
      }
      await back(file);
      expect(await phone.desk.receive(), {'type': 'fileEnded', 'file': file, 'end': 'declined'});
      await pinged();
      expect(await phone.isQuiet, isTrue);
    }
  });

  /// FR-27: the computer goes on listening while the link is down, and what it heard comes after it.
  test('a text that was heard while the link was down arrives', () async {
    final phone = await Phone.open();
    final asked = phone.session.request(const {'type': 'transcribe', 'attachment': 1, 'timeZone': ''});
    await phone.desk.receive();
    phone.desk.dropLink();
    expect(await phone.next(), 'down');
    await phone.back({...connected('s2', 5), 'lastRequest': 1});
    phone.desk
      ..send({'seq': 4, 'type': 'transcript', 'request': 1, 'text': 'heard'})
      ..send({'seq': 5, 'type': 'done', 'request': 1})
      ..send({'type': 'pong'});
    expect(await asked, 'heard');
  });

  /// Android may cut a sleeping phone's link without a word: back on screen it is asked, and given up soon.
  test('a silent link is given up when the app returns', () async {
    final phone = await Phone.open(clock: elapsedClock());
    phone.session
      ..setVisible(visible: false)
      ..setVisible(visible: true);
    expect(await phone.next(proofTime * 2), 'down');
  });

  test('a frame this app cannot read drops the link, and the conversation comes anew', () async {
    for (final frame in [
      '{"seq":1,"type":"assistant","conversation":"c1","event":{"kind":"text"}}',
      '{"type":"somethingNew"}',
      '{"type":"done"}',
      '[1]',
      'no json',
    ]) {
      final phone = await Phone.open();
      phone.desk.sendText(frame);
      expect(await phone.next(), 'down', reason: frame);
      final resume = await phone.back({...connected('s2', 5), 'resumed': false});
      expect((resume['secret'], resume['lastSeq']), ('s1', null), reason: frame);
      expect(await phone.next(), 'conversation null null');
    }
  });

  test('a chooser says what it asks; without a word it asks which patient', () {
    for (final (asks, expected) in [
      (null, ChooserAsks.whichPatient),
      ('whichPatient', ChooserAsks.whichPatient),
      ('meantPatient', ChooserAsks.meantPatient),
      ('meantDoctor', ChooserAsks.meantDoctor),
    ]) {
      final event = eventFrom({
        'kind': 'card',
        'callId': 'x',
        'card': {'type': 'chooser', 'asks': ?asks, 'rows': <dynamic>[], 'noneToken': 'n'},
      }, mayCreatePatients: false);
      expect(((event as CardEvent).card as ChooserCard).asks, expected);
    }
  });

  test('what a newer computer shows is not an error', () async {
    final phone = await Phone.open();
    phone.desk
      ..send({
        'type': 'assistant',
        'conversation': 'c1',
        'event': {'kind': 'new', 'more': 1},
      })
      ..send({
        'type': 'assistant',
        'conversation': 'c1',
        'event': {
          'kind': 'card',
          'callId': 'x',
          'card': {'type': 'new'},
        },
      });
    expect(await phone.take(2), ['UnknownEvent', 'CardEvent']);
  });

  test('ending it while it comes back closes the new link too', () async {
    final phone = await Phone.open();
    phone.desk.dropLink();
    await phone.next();
    phone.answers.add(ReachedOpen(await phone.link()));
    await phone.desk.receive();
    phone.session.disconnect();
    phone.desk.send(connected('s2', 0));
    expect((await phone.desk.receive())['type'], 'disconnect');
    expect(await phone.desk.isLeft(), isTrue);
    expect(phone.ended, 1);
    expect(await phone.isQuiet, isTrue);
  });
}
