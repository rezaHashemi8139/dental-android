import 'dart:async';

import 'package:dental_mobile/app_controller.dart';
import 'package:dental_mobile/assistant/chat_state.dart';
import 'package:dental_mobile/bridge/assistant_models.dart';
import 'package:dental_mobile/bridge/bridge_client.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'support/support.dart';

const _computer = Computer(id: 'pc-1', fullName: 'Colleague', hostname: 'PC-1');
const _other = Computer(id: 'pc-2', fullName: 'Other', hostname: 'PC-2');

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late ManualBridge bridge;
  late FakeCamera camera;
  late AppController controller;
  late Duration now;

  setUp(() {
    bridge = ManualBridge();
    camera = FakeCamera();
    now = const Duration(hours: 1);
    controller = AppController(bridge, camera: camera, clock: () => now);
  });
  tearDown(() => controller.dispose());

  Future<void> connect() async {
    bridge.loginAnswer.complete(Connected(bridge.newSession()));
    await controller.login('user', 'password');
    expect(controller.screen, AppScreen.assistant);
  }

  void found(List<Computer> computers) => bridge.discoveries.add(Discovery(DiscoveryStatus.found, computers));

  void say(AssistantEvent event) => bridge.sessionEvents.add(AssistantUpdate(event));

  void expectWiped(EndReason? reason) {
    expect(controller.screen, AppScreen.connect);
    expect(controller.session, isNull);
    expect(controller.chat.items, isEmpty);
    expect(controller.username, isEmpty);
    expect(controller.running, isFalse);
    expect(controller.reconnecting, isFalse);
    expect(controller.computerOffline, isFalse);
    expect(controller.turnError, isNull);
    expect(controller.endReason, reason);
    expect(PaintingBinding.instance.imageCache.currentSize, 0);
    expect(PaintingBinding.instance.imageCache.liveImageCount, 0);
  }

  group('login', () {
    test('a refusal keeps the username and says why', () async {
      bridge.loginAnswer.complete(const Refused(RefusalReason.wrongPassword));
      await controller.login('user', 'password');
      expect(controller.screen, AppScreen.connect);
      expect(controller.refusal?.reason, RefusalReason.wrongPassword);
      expect(controller.username, 'user');
      expect(controller.signingIn, isFalse);
    });

    test('a broken link does not leave the screen waiting', () async {
      bridge.loginAnswer.completeError(const BridgeFailure('mobile.errors.unexpected'));
      await controller.login('user', 'password');
      expect(controller.signingIn, isFalse);
      expect(controller.refusal?.reason, RefusalReason.failed);
    });

    test('an unexpected error shows the general message, not a waiting screen', () async {
      bridge.loginAnswer.completeError(StateError('a name'));
      await controller.login('user', 'password');
      expect(controller.signingIn, isFalse);
      expect(controller.refusal?.reason, RefusalReason.failed);
    });

    test('a second tap while signing in sends nothing', () async {
      unawaited(controller.login('user', 'password'));
      await controller.login('user', 'password');
      expect(bridge.calls, ['login user']);
    });
  });

  group('QR', () {
    test('one computer skips the list, several show it', () async {
      found([_computer]);
      bridge.qrAnswer.complete(QrRequestOutcome.shown);
      await controller.startQr();
      expect(controller.screen, AppScreen.scanner);
      expect(controller.qrComputer, _computer);

      await controller.cancelScan();
      controller.backToConnect();
      found([_computer, _other]);
      await controller.startQr();
      expect(controller.screen, AppScreen.qrList);
    });

    test('without the camera no computer is asked for a code', () async {
      camera.granted = false;
      found([_computer]);
      await controller.startQr();
      expect(controller.screen, AppScreen.cameraDenied);
      expect(bridge.calls, isEmpty);
    });

    test('a login and a QR request do not run at once', () async {
      found([_computer]);
      final asking = controller.startQr();
      await controller.login('user', 'password');
      expect(bridge.calls.where((call) => call.startsWith('login')), isEmpty);
      bridge.qrAnswer.complete(QrRequestOutcome.shown);
      await asking;
      await controller.cancelScan();
      controller.backToConnect();

      bridge.calls.clear();
      unawaited(controller.login('user', 'password'));
      await controller.startQr();
      await controller.pickComputer(_computer);
      expect(bridge.calls, ['login user']);
      expect(controller.screen, AppScreen.connect);
    });

    test('an unexpected error closes the code and shows the general message', () async {
      controller.openQrList();
      final asking = controller.pickComputer(_computer);
      await pumpEventQueue();
      bridge.qrAnswer.completeError(StateError('a name'));
      await asking;
      expect(controller.requestingQr, isFalse);
      expect(controller.qrMessage, QrListMessage.failed);
      expect(bridge.calls.last, 'closeQr');

      bridge.qrAnswer = Completer()..complete(QrRequestOutcome.shown);
      await controller.pickComputer(_computer);
      bridge.scanAnswer.completeError(StateError('a name'));
      await controller.submitScan('code');
      expect(controller.screen, AppScreen.qrList);
      expect(controller.qrMessage, QrListMessage.failed);
      expect(bridge.calls.last, 'closeQr');
    });

    test('a refused request comes back to the list with its message', () async {
      controller.openQrList();
      bridge.qrAnswer.complete(QrRequestOutcome.busy);
      await controller.pickComputer(_computer);
      expect(controller.screen, AppScreen.qrList);
      expect(controller.qrMessage, QrListMessage.busy);
    });

    test('leaving before the computer answers closes its code', () async {
      controller.openQrList();
      final picking = controller.pickComputer(_computer);
      await Future<void>.delayed(Duration.zero);
      controller.backToConnect();
      bridge.qrAnswer.complete(QrRequestOutcome.shown);
      await picking;
      expect(controller.screen, AppScreen.connect);
      expect(bridge.calls.last, 'closeQr');
    });

    Future<void> openScanner() async {
      controller.openQrList();
      bridge.qrAnswer.complete(QrRequestOutcome.shown);
      await controller.pickComputer(_computer);
    }

    test('a code of another computer keeps the scanner open for the right one', () async {
      await openScanner();
      bridge.scanAnswer.complete(const QrWrongComputer());
      await controller.submitScan('other');
      expect(controller.screen, AppScreen.scanner);
      expect(controller.scanState, ScanState.wrongComputer);

      bridge.scanAnswer = Completer()..complete(QrConnected(bridge.newSession()));
      await controller.submitScan('right');
      expect(controller.screen, AppScreen.assistant);
    });

    test('a code is submitted once while the computer answers', () async {
      await openScanner();
      unawaited(controller.submitScan('code'));
      await controller.submitScan('code');
      expect(bridge.calls.where((call) => call == 'submitQr'), hasLength(1));
    });

    test('an accepted code after leaving the scanner does not open the session', () async {
      await openScanner();
      final submitting = controller.submitScan('code');
      await controller.cancelScan();
      bridge.scanAnswer.complete(QrConnected(bridge.newSession()));
      await submitting;
      expect(controller.screen, AppScreen.qrList);
      expect(controller.session, isNull);
      expect(bridge.calls.last, 'disconnect');
    });

    test('a late answer to an earlier code changes nothing in the scanner of the next one', () async {
      for (final answer in <Object>[
        QrConnected(bridge.newSession()),
        const QrRejected(QrCloseReason.expired),
        const QrWrongComputer(),
        StateError('a name'),
      ]) {
        bridge.scanAnswer = Completer();
        bridge.qrAnswer = Completer();
        await openScanner();
        final submitting = controller.submitScan('code of A');
        await controller.cancelScan();
        bridge.qrAnswer = Completer();
        await openScanner();
        bridge.calls.clear();
        answer is QrSubmitOutcome ? bridge.scanAnswer.complete(answer) : bridge.scanAnswer.completeError(answer);
        await submitting;
        expect(controller.screen, AppScreen.scanner, reason: '$answer');
        expect(controller.scanState, ScanState.scanning, reason: '$answer');
        expect(controller.session, isNull);
        expect(bridge.calls, answer is QrConnected ? ['disconnect'] : isEmpty, reason: '$answer');
        await controller.cancelScan();
      }
    });

    test('a code closed on the computer names the reason', () async {
      await openScanner();
      bridge.qrCloses.add(QrCloseReason.cancelledOnComputer);
      expect(controller.screen, AppScreen.qrList);
      expect(controller.qrMessage, QrListMessage.cancelledOnComputer);
    });
  });

  group('turns', () {
    test('one at a time', () async {
      await connect();
      unawaited(controller.send(' hello '));
      expect(controller.running, isTrue);
      await controller.send('again');
      await controller.decide('token', confirm: true);
      expect(bridge.calls.skip(1), ['send hello']);
      bridge.turnAnswer.complete();
      await pumpEventQueue();
      expect(controller.running, isFalse);
    });

    test('nothing is sent while offline, reconnecting or after the end of the conversation', () async {
      await connect();
      bridge.sessionEvents.add(const ComputerOfflineChanged(offline: true));
      await controller.send('a');
      expect(controller.canDecide, isTrue);
      bridge.sessionEvents.add(const ComputerOfflineChanged(offline: false));
      bridge.sessionEvents.add(const LinkChanged(reconnecting: true));
      await controller.send('b');
      await controller.decide('token', confirm: true);
      bridge.sessionEvents.add(const LinkChanged(reconnecting: false));
      say(const ConversationEndedEvent());
      await controller.send('c');
      expect(bridge.calls, ['login user']);
    });

    test('a refused request shows its message and frees the box', () async {
      await connect();
      bridge.turnAnswer.completeError(const BridgeFailure('assistant.errors.busy'));
      await controller.send('a');
      expect(controller.turnError?.key, 'assistant.errors.busy');
      expect(controller.running, isFalse);
    });

    test('an unexpected error frees the box and never shows its own text', () async {
      await connect();
      bridge.turnAnswer.completeError(StateError('a name'));
      await controller.send('a');
      expect(controller.running, isFalse);
      expect(controller.turnError, BridgeFailure.unexpected);
    });

    test('an undo that fails keeps its button, one that works spends it', () async {
      await connect();
      final done = DoneCard(
        action: CardAction.create,
        patient: const PatientView(id: 'p', firstName: 'a', lastName: 'b'),
        slot: SlotView(at: DateTime(2026)),
        undoToken: 'u',
        undoUntil: DateTime(2026),
      );
      say(CardEvent('c', done));
      String? token() => ((controller.chat.items.single as CardLine).card as DoneCard).undoToken;
      bridge.turnAnswer.completeError(const BridgeFailure('assistant.errors.changed'));
      await controller.undo('u');
      expect(token(), 'u');
      bridge.turnAnswer = Completer()..complete();
      await controller.undo('u');
      expect(token(), isNull);
    });

    test('a reloaded conversation takes the place of what is on screen', () async {
      await connect();
      say(const SentEvent('a'));
      bridge.sessionEvents.add(
        const ConversationReplaced([
          HistoryText(fromColleague: true, text: 'b'),
          HistoryCard(tool: 'create_appointment', outcome: 'expired'),
        ]),
      );
      expect(controller.chat.items.map((item) => item.runtimeType), [UserLine, PastCardLine]);
      expect(controller.sentCount, 1);
    });

    test('a new conversation empties the screen', () async {
      await connect();
      say(const SentEvent('a'));
      bridge.turnAnswer.complete();
      await controller.newConversation();
      expect(controller.chat.isEmpty, isTrue);
    });
  });

  group('the end of a connection wipes everything', () {
    for (final reason in EndReason.values) {
      test('$reason', () async {
        await connect();
        say(const SentEvent('a name'));
        unawaited(controller.send('more'));
        bridge.sessionEvents
          ..add(const ComputerOfflineChanged(offline: true))
          ..add(const LinkChanged(reconnecting: true))
          ..add(SessionEnded(reason));
        expectWiped(reason);
      });
    }

    test('disconnecting shows no reason and wipes before the computer answers', () async {
      await connect();
      say(const SentEvent('a name'));
      unawaited(controller.disconnect());
      expectWiped(null);
      expect(bridge.calls.last, 'disconnect');
    });

    test('a stream that fails or closes without an end counts as a lost link', () async {
      await connect();
      bridge.sessionEvents.addError(StateError('a name'));
      expectWiped(EndReason.linkLost);
      expect(bridge.calls.last, 'disconnect');

      bridge.loginAnswer = Completer()..complete(Connected(bridge.newSession()));
      await controller.login('user', 'password');
      await bridge.sessionEvents.close();
      expectWiped(EndReason.linkLost);
    });

    test('closing the app disconnects', () async {
      await connect();
      controller.didChangeAppLifecycleState(AppLifecycleState.detached);
      expectWiped(null);
      expect(bridge.calls, contains('disconnect'));
    });

    test('a login that succeeds after the app closed is disconnected', () async {
      final signingIn = controller.login('user', 'password');
      controller.didChangeAppLifecycleState(AppLifecycleState.detached);
      bridge.loginAnswer.complete(Connected(bridge.newSession()));
      await signingIn;
      expect(controller.session, isNull);
      expect(bridge.calls.last, 'disconnect');
    });

    test('a late event of one session never shows in the next', () async {
      await connect();
      final first = bridge.sessionEvents;
      first.add(const SessionEnded(EndReason.replaced));
      bridge.loginAnswer = Completer()..complete(Connected(bridge.newSession()));
      await controller.login('other', 'password');
      first
        ..add(const AssistantUpdate(TextEvent('a name')))
        ..add(const SessionEnded(EndReason.linkLost));
      expect(controller.screen, AppScreen.assistant);
      expect(controller.chat.items, isEmpty);
    });

    test('events sent before the screen listens are not lost', () async {
      final session = bridge.newSession();
      bridge.sessionEvents.add(const AssistantUpdate(TextEvent('early')));
      bridge.loginAnswer.complete(Connected(session));
      await controller.login('user', 'password');
      await pumpEventQueue();
      expect(controller.chat.items, hasLength(1));
    });

    test('late events and answers of the old connection change nothing', () async {
      await connect();
      unawaited(controller.send('a'));
      bridge.sessionEvents.add(const SessionEnded(EndReason.replaced));
      say(const TextEvent('late'));
      bridge.sessionEvents.add(const SessionEnded(EndReason.linkLost));
      expectWiped(EndReason.replaced);

      bridge.loginAnswer = Completer()..complete(Connected(bridge.newSession()));
      await controller.login('user', 'password');
      say(const SentEvent('new'));
      bridge.turnAnswer.completeError(const BridgeFailure('assistant.errors.busy'));
      await pumpEventQueue();
      expect(controller.turnError, isNull);
      expect(controller.chat.items, hasLength(1));
    });
  });

  group('the background', () {
    void away(Duration time) {
      controller
        ..didChangeAppLifecycleState(AppLifecycleState.inactive)
        ..didChangeAppLifecycleState(AppLifecycleState.hidden)
        ..didChangeAppLifecycleState(AppLifecycleState.paused);
      now += time;
    }

    test('longer than the resume window wipes in the first state on the way back, before frames', () async {
      await connect();
      say(const SentEvent('a name'));
      away(const Duration(minutes: 3));
      controller.didChangeAppLifecycleState(AppLifecycleState.hidden);
      expectWiped(EndReason.linkLost);
      expect(bridge.calls, containsAllInOrder(['visible false', 'disconnect', 'visible true']));
    });

    test('without a readable clock the absence counts as too long', () async {
      for (final failsAt in [1, 2]) {
        var reads = 0;
        final broken = AppController(
          bridge,
          camera: camera,
          clock: () => ++reads == failsAt ? throw StateError('no clock') : Duration.zero,
        );
        bridge.loginAnswer = Completer()..complete(Connected(bridge.newSession()));
        await broken.login('user', 'password');
        broken
          ..didChangeAppLifecycleState(AppLifecycleState.paused)
          ..didChangeAppLifecycleState(AppLifecycleState.hidden);
        expect(broken.session, isNull, reason: 'failing at reading $failsAt');
        broken.dispose();
      }
    });

    test('the bridge ends the session while the app is still hidden', () async {
      await connect();
      say(const SentEvent('a name'));
      away(const Duration(minutes: 2));
      bridge.sessionEvents.add(const SessionEnded(EndReason.linkLost));
      expectWiped(EndReason.linkLost);
    });

    test('shorter keeps the conversation', () async {
      await connect();
      say(const SentEvent('a'));
      away(const Duration(minutes: 1));
      controller
        ..didChangeAppLifecycleState(AppLifecycleState.hidden)
        ..didChangeAppLifecycleState(AppLifecycleState.inactive)
        ..didChangeAppLifecycleState(AppLifecycleState.resumed);
      expect(controller.screen, AppScreen.assistant);
      expect(controller.chat.items, hasLength(1));

      // The next absence counts from its own start.
      away(const Duration(seconds: 90));
      controller.didChangeAppLifecycleState(AppLifecycleState.hidden);
      expect(controller.screen, AppScreen.assistant);
    });
  });
}
