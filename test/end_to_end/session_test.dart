import 'dart:typed_data';

import 'package:dental_mobile/bridge/assistant_models.dart';
import 'package:dental_mobile/bridge/bridge_client.dart';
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
    expect(await attach(AttachmentKind.recording, of(sound, threeMinutes), (_) => network.cut()), refused);
    expect(await attach(AttachmentKind.recording, of(sound, 100)), notArrived.key);
    network.mend();
    await phone.link(down: false, from: from);
    expect(await attach(AttachmentKind.recording, of(sound, threeMinutes)), isNull, reason: 'what was there went');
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
