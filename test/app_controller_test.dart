import 'dart:async';

import 'package:dental_mobile/app_controller.dart';
import 'package:dental_mobile/assistant/chat_state.dart';
import 'package:dental_mobile/bridge/assistant_models.dart';
import 'package:dental_mobile/bridge/bridge_client.dart';
import 'package:dental_mobile/platform/phone_media.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'support/support.dart';

const _computer = Computer(id: 'pc-1', fullName: 'Colleague', hostname: 'PC-1', known: true);
const _other = Computer(id: 'pc-2', fullName: 'Other', hostname: 'PC-2', known: false);

class _Microphone extends PhoneMedia {
  int recordings = 0;

  @override
  Future<MicrophoneAccess> startRecording() async {
    recordings++;
    return MicrophoneAccess.granted;
  }
}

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

  test('the end of a session empties the cache folder and forgets photos and sound', () async {
    final calls = <String>[];
    const channel = MethodChannel('ir.dental.mobile/media');
    final messenger = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(channel, (call) async => calls.add(call.method));
    addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
    await connect();
    expect(calls, isEmpty);
    bridge.sessionEvents.add(const SessionEnded(EndReason.linkLost));
    await pumpEventQueue();
    expect(calls, ['reset']);
  });

  test('photos that were stopped stay in the box, without a message', () async {
    await connect();
    controller.attachments
      ..allow(const MediaAccess(photos: 2))
      ..addPhoto(Uint8List(3));
    final sending = controller.send('look', withPhotos: true);
    expect(controller.running, isTrue);
    bridge.turnAnswer.completeError(BridgeFailure.stopped);
    await sending;
    expect((controller.running, controller.turnError, controller.attachments.photos.length), (false, null, 1));
  });

  group('the speech model of the computer', () {
    const first = SpeechOffer(version: '1.0.0', size: 5), newer = SpeechOffer(version: '1.1.0', size: 5);
    late _Microphone microphone;

    void media({bool voice = false, bool installed = false, SpeechOffer? offer, int? downloading}) =>
        bridge.sessionEvents.add(
          MediaAccessChanged(
            MediaAccess(
              voice: voice,
              speech: SpeechModel(installed: installed, offer: offer, downloading: downloading),
            ),
          ),
        );

    setUp(() {
      microphone = _Microphone();
      controller.dispose();
      controller = AppController(bridge, phoneMedia: microphone);
    });

    test('the microphone offers it, and the download locks nothing', () async {
      await connect();
      expect((controller.hasMicrophone, controller.canUseMicrophone), (false, false));
      // Also when the server takes recordings.
      for (final voice in [true, false]) {
        media(voice: voice, offer: first);
        await controller.useMicrophone();
        expect((controller.offeringSpeech, microphone.recordings), (true, 0));
        controller.closeSpeechOffer();
      }
      // «بعداً» puts nothing off without a model.
      await controller.useMicrophone();
      final installing = controller.installSpeech();
      await controller.installSpeech();
      expect(bridge.calls.where((call) => call == 'installSpeech').length, 1);
      expect((controller.speechDownload, controller.canSend, controller.canLeave), (0, true, true));
      media(offer: first, downloading: 40);
      expect(controller.speechDownload, 40);
      media(voice: true, installed: true);
      bridge.speechAnswer.complete();
      await installing;
      expect((controller.offeringSpeech, controller.speechDownload, microphone.recordings), (false, null, 0));
      await controller.useMicrophone();
      expect((controller.offeringSpeech, microphone.recordings), (false, 1));
    });

    test('a failed download says why, until the next one', () async {
      await connect();
      media(offer: first);
      await controller.useMicrophone();
      final installing = controller.installSpeech();
      bridge.speechAnswer.completeError(const BridgeFailure('speechModel.errors.failed', {'details': 'x'}));
      await installing;
      expect((controller.offeringSpeech, controller.speechDownload), (true, null));
      expect(controller.speechFailure?.key, 'speechModel.errors.failed');

      // Meanwhile it was started at the computer: that one shows, not that this one was refused.
      bridge.speechAnswer = Completer();
      final again = controller.installSpeech();
      media(offer: first, downloading: 5);
      bridge.speechAnswer.completeError(const BridgeFailure('assistant.errors.busy'));
      await again;
      expect((controller.speechFailure, controller.speechDownload, controller.canInstallSpeech), (null, 5, false));
    });

    test('a newer one is offered once, and the one that is there goes on', () async {
      await connect();
      media(voice: true, installed: true, offer: first);
      await controller.useMicrophone();
      expect(controller.offeringSpeech, isTrue);
      controller.closeSpeechOffer();
      await controller.useMicrophone();
      expect((controller.offeringSpeech, microphone.recordings), (false, 1));
      media(voice: true, installed: true, offer: newer);
      await controller.useMicrophone();
      expect((controller.offeringSpeech, microphone.recordings), (true, 1));
      bridge.sessionEvents.add(const SessionEnded(EndReason.linkLost));
      expect(controller.offeringSpeech, isFalse);
    });

    test('its progress does not close a message about photos', () async {
      await connect();
      media(offer: first);
      controller.attachments.tell(const BridgeFailure('mobile.photos.cameraFailed'));
      media(offer: first, downloading: 5);
      expect(controller.attachments.failure, isNotNull);
    });
  });

  test('sent photos leave the box for their message, and go when the conversation is read again', () async {
    await connect();
    final photos = [Uint8List(3), Uint8List(4)];
    controller.attachments.allow(const MediaAccess(photos: 2));
    photos.forEach(controller.attachments.addPhoto);
    final sending = controller.send('look', withPhotos: true);
    bridge.sessionEvents.add(const AssistantUpdate(SentEvent('look', photos: 2)));
    bridge.turnAnswer.complete();
    await sending;
    expect(controller.attachments.photos, isEmpty);
    expect((controller.chat.items.single as UserLine).pictures, photos);
    bridge.sessionEvents.add(const AssistantUpdate(TextEvent('seen')));
    expect((controller.chat.items.first as UserLine).pictures, photos);
    // A message of the computer's own list has none.
    bridge.sessionEvents.add(const AssistantUpdate(SentEvent('other', photos: 1)));
    expect((controller.chat.items.last as UserLine).pictures, isEmpty);
    bridge.sessionEvents.add(const SessionEnded(EndReason.linkLost));
    expect(controller.chat.items, isEmpty);
  });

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

  group('suggestions', () {
    const some = [NextAppointmentSuggestion('A patient')], better = [TextSuggestion('Ask this')];
    int asked() => bridge.calls.where((call) => call == 'suggest').length;

    setUp(() async {
      bridge.suggestAnswer = Completer();
      bridge.loginAnswer.complete(Connected(bridge.newSession()));
      await controller.login('user', 'password');
    });

    test('are asked for each empty conversation, and for no other', () async {
      expect((asked(), controller.suggestions), (1, null));
      bridge.suggest(some);
      expect(controller.suggestions, some);
      bridge.sessionEvents.add(
        const ConversationOpened(
          ConversationView(
            id: 'a',
            state: ConversationState.open,
            part: HistoryPart(messages: [HistoryText(fromColleague: true, text: 'x')]),
          ),
        ),
      );
      expect((asked(), controller.suggestions), (1, null));
      bridge.sessionEvents.add(const ConversationOpened(null));
      expect((asked(), controller.suggestions), (2, null));
      // Nothing came: the general ones.
      bridge.suggestAnswer!.completeError(BridgeFailure.unexpected);
      await pumpEventQueue();
      expect(controller.suggestions, isEmpty);
    });

    test('of the assistant come later, but not while the colleague uses the others', () async {
      bridge.suggest(some);
      // Nothing this app knows, or the computer failed after all: the first ones stay.
      bridge.suggest(const []);
      expect(controller.suggestions, some);
      controller.pressSuggestions(pressed: true);
      bridge.suggest(better);
      expect(controller.suggestions, some);
      controller.pressSuggestions(pressed: false);
      expect(controller.suggestions, some, reason: 'the tap comes first');
      await pumpEventQueue();
      expect(controller.suggestions, better);

      controller.pressSuggestions(pressed: true);
      bridge.suggest(some);
      controller
        ..pressSuggestions(pressed: false)
        ..draft.text = 'the tapped one';
      await pumpEventQueue();
      expect(controller.suggestions, better);
      bridge.suggest(some);
      expect(controller.suggestions, better);
      bridge.suggestAnswer!.completeError(BridgeFailure.unexpected);
      await pumpEventQueue();
      expect(controller.suggestions, better);
    });

    test('leave the memory with the session, and a late answer changes nothing', () async {
      bridge.suggest(some);
      final late = bridge.suggest;
      bridge.sessionEvents.add(const LinkChanged(reconnecting: true));
      bridge.sessionEvents.add(const LinkChanged(reconnecting: false));
      expect((asked(), controller.suggestions), (2, null));
      late(better);
      expect(controller.suggestions, isNull);
      bridge.sessionEvents.add(const SessionEnded(EndReason.computerSessionEnded));
      bridge.suggest(some);
      bridge.suggestAnswer!.complete();
      await pumpEventQueue();
      expect(controller.suggestions, isNull);
    });
  });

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

    test('a computer that does not know the phone gets the password first', () async {
      found([_other]);
      expect(controller.mayUseQr, isFalse);
      await controller.startQr();
      expect((controller.screen, controller.loginFirst), (AppScreen.connect, true));
      // From the list too, and nobody was asked for anything.
      found([_computer, _other]);
      await controller.startQr();
      expect((controller.screen, controller.loginFirst), (AppScreen.qrList, false));
      await controller.pickComputer(_other);
      expect((controller.screen, controller.loginFirst), (AppScreen.connect, true));
      expect(camera.asked, 0);
      expect(bridge.calls, isEmpty);

      // It knew the phone, and does not any more.
      controller.openQrList();
      bridge.qrAnswer.complete(QrRequestOutcome.loginFirst);
      await controller.pickComputer(_computer);
      expect((controller.screen, controller.loginFirst), (AppScreen.connect, true));

      bridge.loginAnswer.complete(Connected(bridge.newSession()));
      await controller.login('user', 'password');
      expect(controller.loginFirst, isFalse);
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
        const ConversationOpened(
          ConversationView(
            id: 'a',
            part: HistoryPart(
              messages: [
                HistoryText(fromColleague: true, text: 'b'),
                HistoryCard(tool: 'create_appointment', outcome: 'expired'),
              ],
            ),
          ),
        ),
      );
      expect(controller.chat.items.map((item) => item.runtimeType), [UserLine, PastCardLine]);
    });

    test('a new conversation empties the screen', () async {
      await connect();
      say(const SentEvent('a'));
      final opening = controller.newConversation();
      expect(controller.moving, isTrue);
      expect(controller.canSend, isFalse);
      bridge.sessionEvents.add(const ConversationOpened(null));
      bridge.turnAnswer.complete();
      await opening;
      expect(controller.chat.isEmpty, isTrue);
      expect(controller.canSend, isTrue);
    });

    test('what is typed stays until the computer took it, and what is typed meanwhile stays too', () async {
      await connect();
      controller.draft.text = 'first';
      unawaited(controller.send('first'));
      expect(controller.draft.text, 'first');
      say(const SentEvent('first'));
      expect(controller.draft.text, isEmpty);
      controller.draft.text = 'second';
      say(const SentEvent('first'));
      expect(controller.draft.text, 'second');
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

  group('the own conversations', () {
    final a = ListedConversation(id: 'a', title: 'A', updatedAt: DateTime(2026, 12, 24));
    final b = ListedConversation(id: 'b', title: 'B', updatedAt: DateTime(2026, 12, 23));
    const confirm = ConfirmCard(
      token: 't',
      action: CardAction.create,
      patient: PatientView(id: 'p', firstName: 'a', lastName: 'b'),
    );

    /// Shows conversation [id].
    void show(String id, {ConversationState state = ConversationState.open, List<AssistantEvent> live = const []}) =>
        bridge.sessionEvents.add(ConversationOpened(ConversationView(id: id, state: state, live: live)));

    Future<void> openList({bool more = false}) async {
      bridge.pageAnswer = Completer()..complete(ConversationPage([a, b], more: more));
      controller.openChats();
      await pumpEventQueue();
      expect(controller.screen, AppScreen.chats);
      expect(controller.chats.items, [a, b]);
    }

    test('the list is read page by page and forgotten when it closes', () async {
      await connect();
      await openList(more: true);
      final c = ListedConversation(id: 'c', title: 'C', updatedAt: DateTime(2026));
      bridge.pageAnswer = Completer()..complete(ConversationPage([b, c]));
      await controller.loadMoreChats();
      expect(controller.chats.items.map((chat) => chat.id), ['a', 'b', 'c']);
      expect(controller.chats.more, isFalse);
      expect(bridge.calls.skip(1), ['list null', 'list b']);
      controller.closeChats();
      expect(controller.chats.items, isEmpty);
    });

    test('a list that could not be read can be read again, and a late answer to it changes nothing', () async {
      await connect();
      final late = bridge.pageAnswer;
      controller.openChats();
      controller.closeChats();
      late.complete(ConversationPage([a]));
      await pumpEventQueue();
      expect(controller.chats.items, isEmpty);

      bridge.pageAnswer = Completer()..completeError(StateError('a name'));
      controller.openChats();
      await pumpEventQueue();
      expect(controller.chats.failed, isTrue);
      bridge.pageAnswer = Completer()..complete(ConversationPage([a]));
      await controller.loadChats();
      expect(controller.chats.items, [a]);
      expect(controller.chats.failed, isFalse);
    });

    test('opening one brings it to the chat screen; the one that is open is only shown', () async {
      await connect();
      await openList();
      final opening = controller.openChat(b);
      await controller.openChat(a);
      show('b');
      bridge.turnAnswer.complete();
      await opening;
      expect(controller.screen, AppScreen.assistant);
      expect(controller.chat.conversation, 'b');
      expect(bridge.calls.where((call) => call.startsWith('open')), ['open b']);
      await openList();
      await controller.openChat(b);
      expect(controller.screen, AppScreen.assistant);
      expect(bridge.calls.where((call) => call.startsWith('open')), ['open b']);
    });

    test('one that is gone leaves the list and says so', () async {
      await connect();
      await openList();
      bridge.turnAnswer.completeError(const BridgeFailure('assistant.errors.conversationNotFound'));
      await controller.openChat(b);
      expect(controller.screen, AppScreen.chats);
      expect(controller.chats.items, [a]);
      expect(controller.chatsNotice?.key, 'mobile.chats.gone');
    });

    test('nothing opens while a turn runs or the link is down', () async {
      await connect();
      unawaited(controller.send('a'));
      await openList();
      await controller.openChat(b);
      await controller.newConversation();
      bridge.turnAnswer.complete();
      await pumpEventQueue();
      bridge.sessionEvents.add(const LinkChanged(reconnecting: true));
      await controller.openChat(b);
      expect(bridge.calls.where((call) => call.startsWith('open') || call == 'new'), isEmpty);
    });

    test('a waiting card is asked about first', () async {
      await connect();
      show('a', live: const [CardEvent('c', confirm)]);
      await openList();
      await controller.openChat(b);
      expect(controller.leaving?.to, b);
      controller.stay();
      expect(bridge.calls, isNot(contains('open b')));
      await controller.openChat(b);
      bridge.turnAnswer.complete();
      await controller.leaveCard();
      expect(controller.leaving, isNull);
      expect(bridge.calls.last, 'open b');
    });

    test('one that runs on the computer is only to read, until the computer hands it over', () async {
      await connect();
      show('a', state: ConversationState.busy, live: const [CardEvent('c', confirm)]);
      expect((controller.canSend, controller.canDecide, controller.canLeave), (false, false, true));
      await controller.decide('t', confirm: true);
      await controller.send('x');
      expect(bridge.calls, ['login user']);
      show('a');
      expect((controller.canSend, controller.canDecide), (true, true));
    });

    test('deleting takes a question and one tap, and removes the row', () async {
      await connect();
      await openList();
      controller.askDelete(b);
      controller.keepChat();
      await controller.deleteChat();
      controller.askDelete(b);
      final deleting = controller.deleteChat();
      await controller.deleteChat();
      controller.keepChat();
      expect(controller.deleting, b);
      bridge.deleteAnswer.complete();
      await deleting;
      expect(controller.deleting, isNull);
      expect(controller.chats.items, [a]);
      expect(bridge.calls.where((call) => call.startsWith('delete')), ['delete b']);
    });

    test('one that is gone already counts as deleted, another failure keeps the row', () async {
      await connect();
      await openList();
      bridge.deleteAnswer.completeError(const BridgeFailure('assistant.errors.conversationNotFound'));
      controller.askDelete(b);
      await controller.deleteChat();
      expect(controller.chats.items, [a]);
      expect(controller.chatsNotice, isNull);
      bridge.deleteAnswer = Completer()..completeError(BridgeFailure.unexpected);
      controller.askDelete(a);
      await controller.deleteChat();
      expect(controller.chats.items, [a]);
      expect(controller.chatsNotice, BridgeFailure.unexpected);
    });

    test('the one whose turn runs is not deleted, the others are', () async {
      await connect();
      show('a');
      unawaited(controller.send('x'));
      await openList();
      controller.askDelete(a);
      expect(controller.deleting, isNull);
      expect(controller.chatsNotice?.key, 'assistant.errors.deleteWhileRunning');
      controller.askDelete(b);
      expect(controller.deleting, b);
      expect(controller.chatsNotice, isNull);
    });

    test('a link lost during a delete says it is not known, and the list is read again', () async {
      await connect();
      await openList();
      controller.askDelete(b);
      unawaited(controller.deleteChat());
      bridge.sessionEvents.add(const LinkChanged(reconnecting: true));
      expect(controller.deleting, isNull);
      expect(controller.chatsNotice?.key, 'mobile.chats.deleteUnknown');
      bridge.pageAnswer = Completer()..complete(ConversationPage([a]));
      bridge.deleteAnswer.complete();
      bridge.sessionEvents.add(const LinkChanged(reconnecting: false));
      await pumpEventQueue();
      expect(controller.chats.items, [a]);
      expect(controller.chatsNotice, isNull);
      expect(controller.deletingNow, isFalse);
      expect(bridge.calls.where((call) => call.startsWith('delete')), ['delete b']);
    });

    test('one deleted on the computer while it is open leaves the screen', () async {
      await connect();
      show('a', live: const [TextEvent('a name')]);
      show('a', state: ConversationState.gone);
      expect(controller.screen, AppScreen.chats);
      expect(controller.chat.items, isEmpty);
      expect(controller.chatsNotice?.key, 'mobile.chats.gone');
    });

    test('earlier messages come before the first one, once, and not into another conversation', () async {
      const text = HistoryText(fromColleague: true, text: 'x');
      await connect();
      const view = ConversationView(
        id: 'a',
        part: HistoryPart(messages: [text], from: 5, more: true),
      );
      bridge.sessionEvents.add(const ConversationOpened(view));
      unawaited(controller.loadOlder());
      await controller.loadOlder();
      bridge.partAnswer.complete(const HistoryPart(messages: [text, text], from: 3, more: true));
      await pumpEventQueue();
      expect(controller.chat.items, hasLength(3));
      expect(controller.chat.from, 3);

      bridge.partAnswer = Completer();
      final reading = controller.loadOlder();
      show('b');
      bridge.partAnswer.complete(const HistoryPart(messages: [text, text]));
      await reading;
      expect(controller.chat.items, isEmpty);
      expect(controller.loadingOlder, isFalse);
      expect(bridge.calls.skip(1), ['messages a 5', 'messages a 3']);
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

    void expectDropped() {
      expect(controller.screen, AppScreen.connecting);
      expect(controller.session, isNotNull);
      expect(controller.chat.items, isEmpty);
      expect(controller.chats.items, isEmpty);
      expect(PaintingBinding.instance.imageCache.currentSize, 0);
    }

    test('a long absence drops the conversation before any frame, and the session goes on', () async {
      await connect();
      say(const SentEvent('a name'));
      controller.draft.text = 'typed';
      away(const Duration(hours: 9));
      controller.didChangeAppLifecycleState(AppLifecycleState.hidden);
      expectDropped();
      expect(bridge.calls.skip(1), ['visible false', 'forget', 'visible true']);

      bridge.sessionEvents.add(
        const ConversationOpened(
          ConversationView(id: 'a', live: [SentEvent('a name'), TextEvent('answered meanwhile')]),
        ),
      );
      expect(controller.screen, AppScreen.assistant);
      expect(controller.chat.items, hasLength(2));
      expect(controller.draft.text, 'typed');
    });

    test('it comes back to the chat also from the list, with nothing left of it', () async {
      await connect();
      bridge.pageAnswer.complete(
        ConversationPage([ListedConversation(id: 'a', title: 'a name', updatedAt: DateTime(2026))]),
      );
      controller.openChats();
      await pumpEventQueue();
      controller.askDelete(controller.chats.items.single);
      away(const Duration(minutes: 3));
      controller.didChangeAppLifecycleState(AppLifecycleState.hidden);
      expectDropped();
      expect(controller.deleting, isNull);
      bridge.sessionEvents.add(const ConversationOpened(null));
      expect(controller.screen, AppScreen.assistant);
    });

    test('a computer that locked meanwhile wipes everything', () async {
      await connect();
      controller.draft.text = 'typed';
      away(const Duration(minutes: 3));
      controller.didChangeAppLifecycleState(AppLifecycleState.hidden);
      bridge.sessionEvents.add(const SessionEnded(EndReason.computerSessionEnded));
      expectWiped(EndReason.computerSessionEnded);
      expect(controller.draft.text, isEmpty);
    });

    testWidgets('two minutes without a link in the foreground drop the conversation too', (tester) async {
      bridge.loginAnswer = Completer();
      await connect();
      say(const SentEvent('a name'));
      bridge.sessionEvents.add(const LinkChanged(reconnecting: true));
      await tester.pump(const Duration(seconds: 119));
      expect(controller.chat.items, hasLength(1));
      await tester.pump(const Duration(seconds: 1));
      expectDropped();
      bridge.sessionEvents.add(const ConversationOpened(null));
      bridge.sessionEvents.add(const LinkChanged(reconnecting: false));
      expect(controller.screen, AppScreen.assistant);

      // A link that comes back in time drops nothing.
      say(const SentEvent('a name'));
      bridge.sessionEvents.add(const LinkChanged(reconnecting: true));
      await tester.pump(const Duration(seconds: 60));
      bridge.sessionEvents.add(const LinkChanged(reconnecting: false));
      await tester.pump(const Duration(minutes: 5));
      expect(controller.chat.items, hasLength(1));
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
        expect(broken.screen, AppScreen.connecting, reason: 'failing at reading $failsAt');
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
