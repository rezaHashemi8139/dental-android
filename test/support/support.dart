import 'dart:async';
import 'dart:io';

import 'package:dental_mobile/app.dart';
import 'package:dental_mobile/app_controller.dart';
import 'package:dental_mobile/bridge/assistant_models.dart';
import 'package:dental_mobile/bridge/bridge_client.dart';
import 'package:dental_mobile/bridge/fake_bridge_client.dart';
import 'package:dental_mobile/demo/demo_people.dart';
import 'package:dental_mobile/l10n/generated/app_localizations.dart';
import 'package:dental_mobile/platform/camera_access.dart';
import 'package:dental_mobile/platform/phone_files.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'files.dart';

final fa = lookupAppLocalizations(const Locale('fa'));

class FakeCamera extends CameraAccess {
  FakeCamera({this.granted = true});

  bool granted;
  int asked = 0;

  @override
  Future<bool> ensure() async {
    asked++;
    return granted;
  }

  @override
  Future<void> openPhoneSettings() async {}
}

/// Android's screens for files, answered by the test.
class FakeFiles implements PhoneFiles {
  /// What the colleague picks next; null: nothing.
  FakePicked? picked;

  /// Where he saves; null: he went back.
  MemoryTarget? target;

  /// Set to answer later.
  Completer<void>? choosing;
  final names = <String>[];
  bool awake = false;
  int resets = 0;

  @override
  Future<PickedFile?> pick() async => picked;

  @override
  Future<FileWriter?> create(String name) async {
    names.add(name);
    await choosing?.future;
    return target;
  }

  @override
  Future<void> keepAwake({required bool on}) async => awake = on;

  @override
  Future<void> reset() async => resets++;
}

class FakePicked extends MemoryFile implements PickedFile {
  FakePicked(this.name, this.size) : super(Uint8List(size));

  @override
  final String name;
  @override
  final int size;
  bool closed = false;

  @override
  Future<void> close() async => closed = true;
}

/// A bridge whose answers the test gives by hand.
class ManualBridge implements BridgeClient {
  final discoveries = StreamController<Discovery>.broadcast(sync: true);
  final qrCloses = StreamController<QrCloseReason>.broadcast(sync: true);

  /// The events of the latest [newSession].
  late StreamController<SessionEvent> sessionEvents;
  final calls = <String>[];
  Completer<ConnectOutcome> loginAnswer = Completer();
  Completer<QrRequestOutcome> qrAnswer = Completer();
  Completer<QrSubmitOutcome> scanAnswer = Completer();
  Completer<void> turnAnswer = Completer();
  Completer<ConversationPage> pageAnswer = Completer();
  Completer<HistoryPart> partAnswer = Completer();

  /// Null: nothing to suggest, and [calls] does not name the question.
  Completer<void>? suggestAnswer;
  late void Function(List<Suggestion> suggestions) suggest;
  Completer<void> deleteAnswer = Completer();

  @override
  Stream<Discovery> get discovery => discoveries.stream;
  @override
  Stream<QrCloseReason> get qrClosed => qrCloses.stream;

  Session newSession({ConversationView? conversation, bool isDemo = false}) {
    sessionEvents = StreamController(sync: true);
    return Session(
      events: sessionEvents.stream,
      fullName: 'Colleague',
      hostname: 'PC-1',
      conversation: conversation,
      // A computer in demo mode always says so.
      computerOffline: isDemo,
      isDemo: isDemo,
    );
  }

  @override
  Future<void> setVisible({required bool visible}) async => calls.add('visible $visible');
  @override
  Future<void> searchAgain() async => calls.add('search');
  @override
  Future<ConnectOutcome> login(String username, String password) {
    calls.add('login $username');
    return loginAnswer.future;
  }

  @override
  Future<QrRequestOutcome> requestQr(String computerId) {
    calls.add('requestQr $computerId');
    return qrAnswer.future;
  }

  @override
  Future<QrSubmitOutcome> submitQr(String scannedText) {
    calls.add('submitQr');
    return scanAnswer.future;
  }

  @override
  Future<void> closeQr() async => calls.add('closeQr');
  Future<void> _turn(String call) {
    calls.add(call);
    return turnAnswer.future;
  }

  @override
  Future<void> sendTurn(String text, {List<Uint8List> photos = const [], void Function(double sent)? onProgress}) =>
      _turn('send $text${photos.isEmpty ? '' : ' +${photos.length}'}');
  @override
  Future<void> pay(String token, {required String method, required bool advance}) =>
      _turn('pay $token $method $advance');
  @override
  Future<String> transcribe(AttachmentKind kind, Uint8List sound, {void Function(double sent)? onProgress}) async {
    await _turn('transcribe ${kind.name} ${sound.length}');
    return 'spoken';
  }

  Completer<void> speechAnswer = Completer();
  @override
  Future<void> installSpeechModel() {
    calls.add('installSpeech');
    return speechAnswer.future;
  }

  @override
  Future<void> discardTranscript() async => calls.add('discard');
  @override
  Future<void> stopTurn() async => calls.add('stop');
  @override
  Future<void> decide(String token, {required bool confirm}) => _turn('decide $token $confirm');
  @override
  Future<void> undo(String token) => _turn('undo $token');
  @override
  Future<void> recheck(String token) => _turn('recheck $token');
  @override
  Future<void> retryTurn() => _turn('retry');
  @override
  Future<void> newConversation() => _turn('new');
  @override
  Future<void> openConversation(String id) => _turn('open $id');
  @override
  Future<ConversationPage> conversations({ListedConversation? after}) {
    calls.add('list ${after?.id}');
    return pageAnswer.future;
  }

  @override
  Future<void> suggestions(void Function(List<Suggestion> suggestions) onRead) async {
    final answer = suggestAnswer;
    if (answer == null) return;
    calls.add('suggest');
    suggest = onRead;
    await answer.future;
  }

  @override
  Future<HistoryPart> messagesBefore(String id, int before) {
    calls.add('messages $id $before');
    return partAnswer.future;
  }

  @override
  Future<void> deleteConversation(String id) {
    calls.add('delete $id');
    return deleteAnswer.future;
  }

  /// What the bridge was given for the file on its way, one per direction.
  void Function()? fileAccepted;
  void Function(int bytes)? fileProgress;
  Completer<void> sendAnswer = Completer();
  Completer<void> takeAnswer = Completer();

  @override
  Future<void> sendFile(
    String name,
    int size,
    FileReader content, {
    void Function()? onAccepted,
    void Function(int bytes)? onProgress,
  }) {
    calls.add('sendFile $name $size');
    fileAccepted = onAccepted;
    fileProgress = onProgress;
    return sendAnswer.future;
  }

  @override
  Future<void> stopSending() async => calls.add('stopSending');
  @override
  Future<void> takeFile(int file, FileWriter target, {void Function(int bytes)? onProgress}) {
    calls.add('takeFile $file');
    fileProgress = onProgress;
    return takeAnswer.future;
  }

  @override
  Future<void> declineFile(int file) async => calls.add('declineFile $file');
  @override
  Future<void> stopTaking() async => calls.add('stopTaking');
  @override
  Future<void> forgetConversation() async => calls.add('forget');
  @override
  Future<void> disconnect(Session session) async => calls.add('disconnect');
}

/// The app with the fake client and no waiting.
class TestApp {
  TestApp({bool cameraGranted = true}) {
    fake = FakeBridgeClient(people: demoPeople(fa), step: Duration.zero, searchTime: Duration.zero);
    camera = FakeCamera(granted: cameraGranted);
    controller = AppController(fake, camera: camera, phoneFiles: files, clock: () => now);
  }

  late final FakeBridgeClient fake;
  late final FakeCamera camera;
  final files = FakeFiles();
  late final AppController controller;
  Duration now = Duration.zero;

  Future<void> pump(
    WidgetTester tester, {
    Size size = const Size(360, 640),
    Brightness brightness = .light,
    bool testBuild = false,
  }) async {
    tester.view.physicalSize = size;
    tester.view.devicePixelRatio = 1;
    tester.platformDispatcher.platformBrightnessTestValue = brightness;
    addTearDown(tester.view.reset);
    addTearDown(tester.platformDispatcher.clearPlatformBrightnessTestValue);
    await tester.pumpWidget(
      DentalApp(
        controller: controller,
        testBuild: testBuild,
        cameraView: (_) => const ColoredBox(color: Colors.black),
      ),
    );
    await settle(tester);
  }

  /// Spinners never settle, so a few frames instead of pumpAndSettle.
  Future<void> settle(WidgetTester tester) async {
    for (var i = 0; i < 8; i++) {
      await tester.pump(const Duration(milliseconds: 60));
    }
  }

  Future<void> connect(WidgetTester tester) async {
    unawaited(controller.login(FakeBridgeClient.username, 'any'));
    await settle(tester);
    expect(controller.screen, AppScreen.assistant);
  }

  Future<void> play(WidgetTester tester, DemoTurn turn) async {
    fake.nextTurn = turn;
    unawaited(controller.send('request'));
    await settle(tester);
  }

  /// Ends the timers the fake and the cards leave running.
  Future<void> close(WidgetTester tester) async {
    if (controller.session case final session?) await fake.disconnect(session);
    await fake.closeQr();
    await tester.pumpWidget(const SizedBox.shrink());
  }
}

/// The app's real fonts, so text takes the space it takes on a phone.
Future<void> loadAppFonts() async {
  final vazirmatn = FontLoader('Vazirmatn');
  for (final weight in ['Regular', 'Medium', 'SemiBold', 'Bold']) {
    vazirmatn.addFont(_font('assets/fonts/Vazirmatn-FD-$weight.ttf'));
  }
  await vazirmatn.load();
}

Future<ByteData> _font(String path) async => ByteData.sublistView(await File(path).readAsBytes());
