import 'dart:async';

import 'package:dental_mobile/app_controller.dart';
import 'package:dental_mobile/bridge/bridge_client.dart';
import 'package:dental_mobile/files/file_names.dart';
import 'package:dental_mobile/files/file_transfers.dart';
import 'package:dental_mobile/platform/phone_files.dart';
import 'package:dental_mobile/widgets/file_panel.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart' show Key;

import 'support/files.dart';
import 'support/support.dart';

const _channel = MethodChannel('ir.dental.mobile/files');

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(loadAppFonts);

  test('a name from another device is the name of one file', () {
    for (final (from, to) in [
      ('عکس می‌آید.jpg', 'عکس می‌آید.jpg'),
      (r'C:\temp\..\a.pdf', 'C__temp_.._a.pdf'),
      ('../../etc/passwd', '.._.._etc_passwd'),
      ('photo\u202Egpj.exe', 'photogpj.exe'),
      ('a\nb.txt. ', 'ab.txt'),
      (' .. ', 'file'),
      ('', 'file'),
    ]) {
      expect(fileName(from), to);
    }
    final long = fileName('${'ن' * 300}.pdf');
    expect((long.length, long.endsWith('.pdf')), (120, true));
    for (final name in ['setup.exe', 'App.APK', 'a.jpg.exe', 'a.exe. .', 'x.e\u202Exe', '.bat']) {
      expect(isProgram(name), isTrue, reason: name);
    }
    for (final name in ['photo.jpg', 'exe', 'setup.exe.zip', 'scan.dcm', '']) {
      expect(isProgram(name), isFalse, reason: name);
    }
  });

  test('sizes', () {
    for (final (bytes, text) in [
      (0, '0 بایت'),
      (1023, '1023 بایت'),
      (1536, '1٫5 کیلوبایت'),
      (20 << 20, '20 مگابایت'),
      (5 << 30, '5 گیگابایت'),
    ]) {
      expect(fileSize(fa, bytes), text);
    }
  });

  group('the controller', () {
    late ManualBridge bridge;
    late FakeFiles phone;
    late AppController app;

    setUp(() async {
      bridge = ManualBridge();
      phone = FakeFiles();
      app = AppController(bridge, phoneFiles: phone);
      addTearDown(app.dispose);
      bridge.loginAnswer.complete(Connected(bridge.newSession()));
      await app.login('a', 'b');
      bridge.calls.clear();
    });

    void offer([String name = 'a.pdf']) => bridge.sessionEvents.add(FileOffered(1, name: name, size: 10));

    test('sends a picked file and closes it', () async {
      await app.files.send();
      expect(app.files.outgoing, isNull, reason: 'nothing was picked');
      expect(bridge.calls, isEmpty);

      final picked = phone.picked = FakePicked('a.pdf', 10);
      final sending = app.files.send();
      await pumpEventQueue();
      expect(bridge.calls, ['sendFile a.pdf 10']);
      final transfer = app.files.outgoing!;
      expect((transfer.step, phone.awake, app.files.isSending), (TransferStep.waiting, true, true));
      unawaited(app.files.send());
      expect(bridge.calls.length, 1, reason: 'one at a time');
      bridge.fileAccepted!();
      bridge.fileProgress!(5);
      expect((transfer.step, transfer.share), (TransferStep.moving, 0.5));
      bridge.sendAnswer.complete();
      await sending;
      expect((transfer.step, picked.closed, phone.awake), (TransferStep.done, true, false));
      app.files.dismiss(transfer);
      expect(app.files.outgoing, isNull);
    });

    test('shows why a file was not sent, and nothing after «لغو»', () async {
      final program = phone.picked = FakePicked('a.apk', 1);
      await app.files.send();
      expect(app.files.outgoing!.failure!.key, 'mobile.files.program');
      expect(bridge.calls, isEmpty);
      expect(program.closed, isTrue);

      phone.picked = FakePicked('a.pdf', 1);
      var sending = app.files.send();
      await pumpEventQueue();
      bridge.sendAnswer.completeError(const BridgeFailure('mobile.files.declined'));
      await sending;
      expect(app.files.outgoing!.failure!.key, 'mobile.files.declined');

      bridge.sendAnswer = Completer();
      sending = app.files.send();
      await pumpEventQueue();
      app.files.dismiss(app.files.outgoing!);
      expect(bridge.calls.last, 'stopSending');
      bridge.sendAnswer.completeError(BridgeFailure.stopped);
      await sending;
      expect(app.files.outgoing, isNull);
    });

    test('takes a file only to a place the colleague chose', () async {
      offer('../a.pdf');
      expect(app.files.offer!.file, 1);
      await app.files.save();
      expect(phone.names, ['.._a.pdf']);
      expect(app.files.offer, isNotNull);
      expect(bridge.calls, isEmpty);

      phone.target = MemoryTarget();
      final saving = app.files.save();
      await pumpEventQueue();
      expect(bridge.calls, ['takeFile 1']);
      expect((app.files.offer, phone.awake), (null, true));
      bridge.fileProgress!(10);
      bridge.takeAnswer.complete();
      await saving;
      expect((app.files.incoming!.step, phone.awake), (TransferStep.done, false));
    });

    test('an offer that ends while the place is chosen leaves no empty file', () async {
      offer();
      phone
        ..target = MemoryTarget()
        ..choosing = Completer();
      final saving = app.files.save();
      bridge.sessionEvents.add(const FileOfferEnded(1, BridgeFailure('mobile.files.broken')));
      expect((app.files.offer, app.files.incoming!.failure!.key), (null, 'mobile.files.broken'));
      phone.choosing!.complete();
      await saving;
      expect(phone.target!.discarded, isTrue);
      expect(bridge.calls, isEmpty);
    });

    test('a file is declined, and a program is not even asked about', () async {
      offer();
      app.files.decline();
      expect(app.files.offer, isNull);
      expect(bridge.calls, ['declineFile 1']);
      offer('a.exe');
      expect((app.files.offer, app.files.incoming!.failure!.key), (null, 'mobile.files.program'));
      expect(bridge.calls.length, 2);
    });

    test('everything goes with the session', () async {
      phone.picked = FakePicked('a.pdf', 1);
      final sending = app.files.send();
      offer();
      await pumpEventQueue();
      bridge.sessionEvents.add(const SessionEnded(EndReason.byComputer));
      expect((app.files.outgoing, app.files.offer, app.files.isSending, phone.resets), (null, null, false, 1));
      bridge.sendAnswer.completeError(BridgeFailure.unexpected);
      await sending;
      expect(app.files.outgoing, isNull);
    });
  });

  testWidgets('the question, the progress and the end of a file', (tester) async {
    final app = TestApp();
    await app.pump(tester);
    await app.connect(tester);
    app.fake.playFile(name: 'radiography.jpg');
    await app.settle(tester);
    expect(find.text(fa.mobileFilesIncomingTitle), findsOneWidget);
    expect(find.textContaining('radiography.jpg'), findsOneWidget);
    expect(find.text('3 مگابایت'), findsOneWidget);

    // Neither a tap outside nor the back button is an answer.
    await tester.tapAt(const Offset(180, 5));
    await tester.binding.handlePopRoute();
    await app.settle(tester);
    expect(app.controller.files.offer, isNotNull);

    final target = app.files.target = MemoryTarget();
    await tester.tap(find.byKey(const Key('confirmQuestion')));
    await app.settle(tester);
    expect(find.text(fa.mobileFilesSaved), findsOneWidget);
    expect((target.finished, target.content.length), (true, 3 << 20));
    await tester.tap(find.byKey(const Key('dismissIncoming')));
    await app.settle(tester);
    expect(find.byKey(const Key('incomingFile')), findsNothing);
  });

  testWidgets('a file is sent from the settings', (tester) async {
    final app = TestApp();
    await app.pump(tester);
    await app.connect(tester);
    app.files.picked = FakePicked('نسخه.pdf', 1000);
    app.controller.openSettings();
    await app.settle(tester);
    await tester.tap(find.byKey(const Key('sendFile')));
    await app.settle(tester);
    expect(find.text(fa.mobileFilesSent), findsOneWidget);
    expect(app.files.picked!.closed, isTrue);
  });

  test('the names and values both sides of the channel agreed on', () async {
    final messenger = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    final calls = <String>[];
    messenger.setMockMethodCallHandler(_channel, (call) async {
      calls.add('${call.method} ${call.arguments}');
      return switch (call.method) {
        'pick' => {'id': 1, 'name': 'a.pdf', 'size': 3},
        'read' => Uint8List(3),
        'create' => 2,
        'finish' => throw PlatformException(code: 'FAILED'),
        _ => null,
      };
    });
    addTearDown(() => messenger.setMockMethodCallHandler(_channel, null));
    const files = PhoneFiles();
    final picked = (await files.pick())!;
    expect((picked.name, picked.size, (await picked.read(5)).length), ('a.pdf', 3, 3));
    await picked.close();
    final target = (await files.create('b.pdf'))!;
    await target.write(Uint8List(1));
    await expectLater(target.finish(), throwsA(isA<PhoneFileFailure>()));
    await target.discard();
    await files.keepAwake(on: true);
    await files.reset();
    expect(calls, [
      'pick null', 'read [1, 5]', 'close 1', 'create b.pdf', 'write [2, [0]]', 'finish 2', 'discard 2', //
      'keepAwake true', 'reset null',
    ]);
  });
}
