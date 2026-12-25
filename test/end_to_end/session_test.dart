import 'dart:typed_data';

import 'package:dental_mobile/bridge/assistant_models.dart';
import 'package:dental_mobile/bridge/bridge_client.dart';
import 'package:dental_mobile/bridge/computer_finder.dart';
import 'package:dental_mobile/bridge/lan_bridge_client.dart';
import 'package:dental_mobile/bridge/link/computers.dart' show Address;
import 'package:dental_mobile/bridge/link/phone_session.dart';
import 'package:dental_mobile/platform/elapsed_clock.dart';
import 'package:flutter_test/flutter_test.dart';

import '../support/test_host.dart';

Future<String?> failure(Future<Object?> request) async {
  try {
    await request;
    return null;
  } on BridgeFailure catch (failure) {
    return failure.key;
  }
}

Future<void> pause(int milliseconds) => Future.delayed(Duration(milliseconds: milliseconds));

class _At implements ComputerFinder {
  _At(Address address) : addresses = ['${address.host}:${address.port}'];

  @override
  final List<String> addresses;

  @override
  Future<void> start(void Function() changed) async {}

  @override
  Future<void> stop() async {}
}

/// A plain JPEG of 1600x1200 whose picture is [size] bytes of nonsense.
Uint8List _jpeg(int size) => Uint8List.fromList([
  ...[0xff, 0xd8],
  ...[0xff, 0xc0, 0, 11, 8, 1200 >> 8, 1200 & 0xff, 1600 >> 8, 1600 & 0xff, 1, 1, 0x11, 0],
  ...[0xff, 0xda, 0, 8, 1, 1, 0, 0, 63, 0],
  ...Uint8List(size),
  ...[0xff, 0xd9],
]);

/// The form of SpeechWav.kt: 16 kHz, one channel, 16 bits, [size] bytes of silence.
Uint8List _wav(int size) {
  final bytes = Uint8List(44 + size)
    ..setAll(0, 'RIFF'.codeUnits)
    ..setAll(8, 'WAVEfmt '.codeUnits)
    ..setAll(36, 'data'.codeUnits);
  ByteData.sublistView(bytes)
    ..setUint32(4, 36 + size, Endian.little)
    ..setUint32(16, 16, Endian.little)
    ..setUint16(20, 1, Endian.little)
    ..setUint16(22, 1, Endian.little)
    ..setUint32(24, 16000, Endian.little)
    ..setUint32(28, 32000, Endian.little)
    ..setUint16(32, 2, Endian.little)
    ..setUint16(34, 16, Endian.little)
    ..setUint32(40, size, Endian.little);
  return bytes;
}

void main() => group('against the desktop', _tests, skip: skipWithoutHost);

void _tests() {
  test('a colleague books from the phone', () async {
    final desk = await HostComputer.start();
    final computers = await hostComputers();
    final found = await computers.askAll([desk.at]);
    expect((found.computers.single.certificate.fullName, found.computers.single.hostname), ('User 10', 'DESKTOP-TEST'));
    found.close();

    // A computer whose certificate another key signed is not listed.
    expect((await (await hostComputers(key: List.filled(32, 7))).askAll([desk.at])).computers, isEmpty);
    Future<RefusalReason> refused(String username, String password) async =>
        (await computers.login([desk.at], username, password)).refused!.reason;
    expect(await refused('user11', password), RefusalReason.notOpen);
    expect(await refused('user10', 'wrong'), RefusalReason.wrongPassword);

    final phone = await HostSession.login(desk.at, username: ' USER10 ');
    expect((phone.session.session.conversation, phone.session.session.computerOffline), (null, false));

    // The first message starts the conversation by itself.
    await phone.send('book');
    expect((phone.shown.first as SentEvent).text, 'book');
    await phone.decide(phone.bookingToken, confirm: false);
    expect(phone.cards.whereType<CancelledCard>(), isNotEmpty);
    await phone.send('again');
    await phone.decide(phone.bookingToken, confirm: true);
    expect(phone.cards.whereType<DoneCard>().single.action, CardAction.create);
    expect(await desk.tell('appointments'), '1');

    // Nothing more comes after a disconnect, and the computer is free for the next login.
    final before = phone.events.length;
    phone.session.disconnect();
    await pause(1500);
    expect(phone.events.length, before);

    // A login from another phone ends the first one.
    final first = await HostSession.login(desk.at);
    await HostSession.login(desk.at);
    expect((await first.until<SessionEnded>()).reason, EndReason.replaced);
  });

  test('the computer suggests what to ask, then the assistant does', () async {
    final desk = await HostComputer.start();
    final phone = await HostSession.login(desk.at);
    Future<List<List<Suggestion>>> ask() async {
      final read = <List<Suggestion>>[];
      await phone.session.suggestions(read.add);
      return read;
    }

    Future<int> conversations() async =>
        (await phone.session.request({'type': 'conversations', 'after': null}) as ConversationPage).items.length;

    // Nothing is known there yet.
    expect((await ask()).expand((suggestions) => suggestions), isEmpty);

    await phone.send('book');
    await phone.decide(phone.bookingToken, confirm: true);
    await phone.session.request({'type': 'newConversation'});
    final before = await conversations();
    final [found, written] = await ask();
    expect(found, isNotEmpty);
    expect(found.whereType<TextSuggestion>(), isEmpty);
    expect(found.whereType<NextAppointmentSuggestion>().single.patient, isNotEmpty);
    expect(written.whereType<TextSuggestion>().length, 2);
    expect(written.length, 2);

    // Nothing changed since: the assistant's come at once.
    final [again] = await ask();
    expect(
      [for (final it in again) (it as TextSuggestion).text],
      [for (final it in written) (it as TextSuggestion).text],
    );
    expect(await conversations(), before, reason: 'no conversation was started for it');
  });

  test('a locked phone comes back hours later with the result', () async {
    final desk = await HostComputer.start();
    final network = await Network.to(desk);
    final clock = elapsedClock();
    var skipped = Duration.zero;
    final phone = await HostSession.login(network.at, clock: () => clock() + skipped);
    await phone.send('book');
    await phone.decide(phone.bookingToken, confirm: false);

    // The phone is locked while the next turn runs, and its link goes after 2 minutes.
    await desk.tell('slow', 1500);
    final sent = failure(phone.send('again'));
    await pause(500);
    phone.session.setVisible(visible: false);
    skipped = const Duration(hours: 6);
    await phone.link(down: true);
    final locked = phone.events.length;
    await pause(3000);
    expect(phone.events.length, locked, reason: 'a locked phone does not try');
    await desk.tell('slow', 0);

    // As the app does on the way back: what it showed is gone.
    phone.session.forgetConversation();
    phone.session.setVisible(visible: true);
    final shown = (await phone.until<ConversationOpened>(from: locked)).conversation!;
    expect(shown.live.whereType<SentEvent>().map((event) => event.text), contains('again'));
    expect(await sent, isNull, reason: 'the request of before the lock ended too');
    await phone.decide(phone.bookingToken, confirm: true);
    expect(await desk.tell('appointments'), '1');
  });

  test('a computer that locked meanwhile ends it', () async {
    final desk = await HostComputer.start();
    final network = await Network.to(desk);
    final clock = elapsedClock();
    var skipped = Duration.zero;
    final phone = await HostSession.login(network.at, clock: () => clock() + skipped);
    await phone.send('book');
    phone.session.setVisible(visible: false);
    skipped = const Duration(minutes: 5);
    await phone.link(down: true);
    await desk.tell('lock');
    await desk.tell('unlock');
    phone.session.setVisible(visible: true);
    expect((await phone.until<SessionEnded>()).reason, EndReason.computerSessionEnded);
  });

  test('a tap whose link breaks books once', () async {
    final desk = await HostComputer.start();
    final network = await Network.to(desk);
    final phone = await HostSession.login(network.at);
    for (var round = 1; round <= 3; round++) {
      await phone.send('book');
      final token = phone.bookingToken;
      await desk.tell('slow', 1000);
      final from = phone.events.length;
      final tapped = failure(phone.decide(token, confirm: true));
      await pause(300);
      network.cut();
      await phone.link(down: true, from: from);
      await pause(1000);
      network.mend();
      // The phone hears the true end of what it asked, without asking again.
      expect(await tapped, isNull);
      expect(phone.cards.whereType<DoneCard>().length, round);
      expect(await desk.tell('appointments'), '$round');
      await desk.tell('slow', 0);
      // A second tap on the same card books nothing.
      await failure(phone.decide(token, confirm: true));
      expect(await desk.tell('appointments'), '$round');
    }
  });

  /// FR-37, AC-103, AC-104: photos and a recording of 3 minutes reach the computer, which refuses what it must not take. A
  /// link that breaks on the way fails them, and the next try works.
  test('photos and a recording reach the computer', () async {
    final desk = await HostComputer.start();
    final network = await Network.to(desk);
    final phone = await HostSession.login(network.at);
    const photo = [0xff, 0xd8, 0xff];
    final sound = 'RIFF\x00\x00\x00\x00WAVEfmt '.codeUnits;
    Uint8List of(List<int> head, int size) => Uint8List(size)
      ..fillRange(0, size, 7)
      ..setAll(0, head.take(size));
    Future<String?> attach(AttachmentKind kind, Uint8List data, [void Function(int bytes)? onProgress]) =>
        failure(phone.session.attach(kind, data, onProgress: onProgress));
    const threeMinutes = 5760044, refused = 'mobile.errors.unexpected';
    for (final (index, (kind, data, expected)) in [
      (AttachmentKind.recording, of(sound, threeMinutes), null),
      (AttachmentKind.audioFile, of(sound, 100), refused),
      (AttachmentKind.photo, of(photo, 2 * 1024 * 1024), null),
      (AttachmentKind.photo, of([0x89, ...'PNG'.codeUnits], 5000), refused),
      (AttachmentKind.photo, of(photo, 1), refused),
      (AttachmentKind.photo, of(photo, 900000), null),
      (AttachmentKind.photo, of(photo, 900000), null),
      (AttachmentKind.photo, of(photo, 900000), 'mobile.photos.max'),
    ].indexed) {
      expect(await attach(kind, data), expected, reason: 'attachment ${index + 1}');
    }
    // Stopped: there is room again.
    final stopped = attach(AttachmentKind.recording, of(sound, 5000000));
    phone.session.dropAttachments();
    expect(await stopped, BridgeFailure.stopped.key);
    expect(await attach(AttachmentKind.recording, of(sound, threeMinutes)), isNull);

    phone.session.dropAttachments();
    final from = phone.events.length;
    expect(await attach(AttachmentKind.recording, of(sound, threeMinutes), (_) => network.cut()), notArrived.key);
    expect(await attach(AttachmentKind.recording, of(sound, 100)), notArrived.key);
    network.mend();
    await phone.link(down: false, from: from);
    expect(await attach(AttachmentKind.recording, of(sound, threeMinutes)), isNull, reason: 'what was there went');
  });

  /// FR-24, FR-27, FR-37: the app's own client, from the box to the conversation.
  test('photos go with a message, and a recording becomes text', () async {
    final desk = await HostComputer.start();
    final network = await Network.to(desk);
    final client = LanBridgeClient(finder: _At(network.at), computers: await hostComputers());
    final session = (await client.login('user10', password) as Connected).session;
    addTearDown(() async {
      await client.disconnect(session);
      await client.setVisible(visible: false);
    });
    final events = <SessionEvent>[];
    session.events.listen(events.add);
    Iterable<SentEvent> sent() =>
        events.whereType<AssistantUpdate>().map((event) => event.event).whereType<SentEvent>();
    expect((session.media.photos, session.media.voice), (3, true));

    // The sound comes first: it starts the conversation.
    final sound = _wav(5760000);
    expect(await client.transcribe(AttachmentKind.recording, sound), 'heard ${sound.length} bytes');
    await client.discardTranscript();
    expect(await client.transcribe(AttachmentKind.audioFile, _wav(2)), 'heard 46 bytes');

    final progress = <double>[];
    await client.sendTurn('book', photos: [for (var i = 0; i < 3; i++) _jpeg(700000)], onProgress: progress.add);
    expect((sent().single.text, sent().single.photos), ('book', 3));
    expect((progress.first, progress.last), (0, 1));

    final cards = events.whereType<AssistantUpdate>().map((event) => event.event).whereType<CardEvent>();
    final token = cards.map((event) => event.card).whereType<ConfirmCard>().last.token;
    await client.decide(token, confirm: false);

    // Refused or stopped, nothing is asked, and there is room for the next try.
    expect(await failure(client.sendTurn('x', photos: [for (var i = 0; i < 4; i++) _jpeg(9)])), 'mobile.photos.max');
    final stopped = failure(client.sendTurn('x', photos: [_jpeg(1900000), _jpeg(1900000)]));
    await client.stopTurn();
    expect(await stopped, BridgeFailure.stopped.key);
    expect(
      await failure(
        client.sendTurn('x', photos: [_jpeg(1900000)], onProgress: (part) => part > 0 ? network.cut() : null),
      ),
      notArrived.key,
    );
    expect(sent().length, 1);
    network.mend();
    final started = Stopwatch()..start();
    while ((events.lastWhere((event) => event is LinkChanged) as LinkChanged).reconnecting) {
      if (started.elapsed.inSeconds > 15) fail('the link did not come back');
      await pause(50);
    }
    await client.sendTurn('again', photos: [_jpeg(1900000)]);
    expect((sent().last.text, sent().last.photos), ('again', 1));
  });

  test('the own conversations are listed, read and deleted', () async {
    final desk = await HostComputer.start();
    final phone = await HostSession.login(desk.at);
    Future<ConversationPage> list() async =>
        await phone.session.request(const {'type': 'conversations', 'after': null}) as ConversationPage;
    ConversationView opened() => phone.events.whereType<ConversationOpened>().last.conversation!;
    expect((await list()).items, isEmpty);
    await phone.send('first');
    await phone.session.request(const {'type': 'newConversation'});
    await phone.send('second');
    final page = await list();
    expect(([for (final item in page.items) item.title].join(' '), page.more), ('second first', false));
    final first = page.items.last.id;
    final after = page.items.first;
    final rest = await phone.session.request({
      'type': 'conversations',
      'after': {'updatedAt': after.updatedAt.millisecondsSinceEpoch, 'id': after.id},
    }) as ConversationPage;
    expect(rest.items.single.id, first);

    await phone.session.request({'type': 'open', 'conversation': first});
    expect((opened().id, opened().part.from, opened().part.more), (first, 1, false));
    final texts = opened().part.messages.whereType<HistoryText>();
    expect(texts.where((message) => message.fromColleague && message.text == 'first'), isNotEmpty);
    final earlier =
        await phone.session.request({'type': 'messages', 'conversation': first, 'before': 2}) as HistoryPart;
    expect((earlier.messages.length, earlier.from, earlier.more), (1, 1, false));

    // Deleting the open one leaves an empty new one on the phone; deleting it again finds nothing.
    await phone.session.request({'type': 'delete', 'conversation': first});
    expect(opened().id == first, isFalse);
    expect(opened().part.messages, isEmpty);
    expect((await list()).items.length, 1);
    expect(
      await failure(phone.session.request({'type': 'delete', 'conversation': first})),
      'assistant.errors.conversationNotFound',
    );
  });
}
