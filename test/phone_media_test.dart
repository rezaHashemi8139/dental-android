import 'package:dental_mobile/platform/phone_media.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

const _channel = MethodChannel('ir.dental.mobile/media');
const _permissions = MethodChannel('flutter.baseflow.com/permissions/methods');

/// The other side is PhoneMedia.kt, which only runs on a phone: here the names and values both sides agreed on.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final messenger = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  final calls = <MethodCall>[];

  void answer(Object? Function(MethodCall call) reply) => messenger.setMockMethodCallHandler(_channel, (call) async {
    calls.add(call);
    return reply(call);
  });

  Future<void> tell(String event, Object? values) => messenger.handlePlatformMessage(
    _channel.name,
    _channel.codec.encodeMethodCall(MethodCall(event, values)),
    null,
  );

  setUp(calls.clear);
  tearDown(() {
    messenger.setMockMethodCallHandler(_channel, null);
    messenger.setMockMethodCallHandler(_permissions, null);
  });

  test('picks photos and says what was left out', () async {
    final photo = Uint8List.fromList([0xff, 0xd8, 0xff]);
    answer((_) => {'photos': [photo], 'tooMany': 2, 'unreadable': 1});
    final picked = await PhoneMedia().pickPhotos(3);
    expect(calls.single.arguments, 3);
    expect(picked!.photos, [photo]);
    expect((picked.tooMany, picked.unreadable), (2, 1));
  });

  test('nothing picked, and a reading that was stopped, are no failures', () async {
    answer((_) => null);
    expect(await PhoneMedia().pickPhotos(3), isNull);
    answer((_) => throw PlatformException(code: 'STOPPED'));
    expect(await PhoneMedia().pickAudio(), isNull);
  });

  test('a refused file says why', () async {
    for (final (code, reason) in [
      ('TOO_LARGE', MediaRefusal.tooLarge),
      ('TOO_LONG', MediaRefusal.tooLong),
      ('UNREADABLE', MediaRefusal.unreadable),
      ('UNAVAILABLE', MediaRefusal.unavailable),
    ]) {
      answer((_) => throw PlatformException(code: code));
      await expectLater(PhoneMedia().pickAudio(), throwsA(isA<MediaFailure>().having((it) => it.reason, 'reason', reason)));
    }
  });

  test('does not record without the permission', () async {
    var status = 0;
    messenger.setMockMethodCallHandler(_permissions, (call) async => {for (final asked in call.arguments as List) asked: status});
    answer((_) => null);
    expect(await PhoneMedia().startRecording(), MicrophoneAccess.refused);
    expect(calls, isEmpty);
    status = 1;
    expect(await PhoneMedia().startRecording(), MicrophoneAccess.granted);
    expect(calls.single.method, 'startRecording');
  });

  test('tells how the recording and the playing go on', () async {
    final events = <MediaEvent>[];
    PhoneMedia().events.listen(events.add);
    await tell('heard', {'millis': 1200, 'level': 0.5, 'isFull': false});
    await tell('recordingDiscarded', null);
    await tell('played', {'millis': 900, 'isOver': true});
    final [heard as Heard, _ as RecordingDiscarded, played as Played] = events;
    expect((heard.length, heard.level, heard.isFull), (const Duration(milliseconds: 1200), 0.5, false));
    expect((played.position, played.isOver), (const Duration(milliseconds: 900), true));
  });
}
