import 'dart:async';

import 'package:dental_mobile/bridge/assistant_models.dart';
import 'package:dental_mobile/bridge/bridge_client.dart';
import 'package:dental_mobile/bridge/fake_bridge_client.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('it refuses to exist in a release build', () {
    expect(() => FakeBridgeClient(releaseMode: true), throwsStateError);
  });

  Future<Session> open(FakeBridgeClient fake) async =>
      ((await fake.login(FakeBridgeClient.username, 'any')) as Connected).session;

  testWidgets('the ninth request at once is refused and the eight run', (tester) async {
    await tester.runAsync(() async {
      final fake = FakeBridgeClient(step: Duration.zero, searchTime: Duration.zero);
      final session = await open(fake);
      session.events.listen((_) {});
      final running = [for (var i = 0; i < FakeBridgeClient.maxRequests; i++) fake.sendTurn('$i')];
      await expectLater(
        fake.sendTurn('one more'),
        throwsA(isA<BridgeFailure>().having((failure) => failure.key, 'key', 'assistant.errors.busy')),
      );
      await Future.wait(running);
      await fake.sendTurn('later');
      await fake.disconnect(session);
    });
  });

  testWidgets('2 minutes in the background end the session, less does not', (tester) async {
    final fake = FakeBridgeClient(step: Duration.zero, searchTime: Duration.zero);
    late Session session;
    unawaited(open(fake).then((value) => session = value));
    await tester.pump(const Duration(milliseconds: 1));
    final events = <SessionEvent>[];
    var closed = false;
    session.events.listen(events.add, onDone: () => closed = true);

    await fake.setVisible(visible: false);
    await tester.pump(const Duration(seconds: 119));
    await fake.setVisible(visible: true);
    await tester.pump(FakeBridgeClient.backgroundTime);
    expect(events, isEmpty);

    await fake.setVisible(visible: false);
    await tester.pump(FakeBridgeClient.backgroundTime);
    expect((events.single as SessionEnded).reason, EndReason.linkLost);
    expect(closed, isTrue);
  });

  testWidgets('a turn of an ended session sends nothing to the next one', (tester) async {
    final fake = FakeBridgeClient(step: const Duration(seconds: 1), searchTime: Duration.zero);
    late Session first;
    late Session second;
    unawaited(open(fake).then((value) => first = value));
    await tester.pump(const Duration(seconds: 1));
    first.events.listen((_) {});
    unawaited(fake.sendTurn('a name'));
    unawaited(open(fake).then((value) => second = value));
    await tester.pump(const Duration(seconds: 1));
    final events = <SessionEvent>[];
    second.events.listen(events.add);
    await tester.pump(const Duration(seconds: 5));
    expect(events.whereType<AssistantUpdate>().map((update) => update.event).whereType<CardEvent>(), isEmpty);
    expect(events, isEmpty);

    // Ending the first again leaves the second open.
    await fake.disconnect(first);
    fake.playLink(DemoLink.locked);
    await tester.pump();
    expect(events.single, isA<SessionEnded>());
  });
}
