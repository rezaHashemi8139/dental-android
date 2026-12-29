import 'dart:async';
import 'dart:io';

import 'package:dental_mobile/app_controller.dart';
import 'package:dental_mobile/assistant/chat_state.dart';
import 'package:dental_mobile/bridge/fake_bridge_client.dart';
import 'package:dental_mobile/demo/demo_bar.dart';
import 'package:dental_mobile/widgets/common.dart';
import 'package:dental_mobile/widgets/message_box.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'support/support.dart';

bool _enabled(WidgetTester tester, String key) => tester.widget<ButtonStyleButton>(find.byKey(Key(key))).enabled;

bool _sendEnabled(WidgetTester tester) => tester.widget<SendButton>(find.byKey(const Key('send'))).onPressed != null;

Future<void> _tap(TestApp app, WidgetTester tester, Finder finder) async {
  await tester.ensureVisible(finder);
  await tester.pump();
  await tester.tap(finder);
  await app.settle(tester);
}

/// Taps a line of the «تنظیمات» sheet.
Future<void> _choose(TestApp app, WidgetTester tester, String key) async {
  await _tap(app, tester, find.byKey(const Key('settings')));
  await _tap(app, tester, find.byKey(Key(key)));
}

void main() {
  setUpAll(loadAppFonts);

  testWidgets('the demo bar is on every screen while the fake client is in use', (tester) async {
    final app = TestApp();
    await app.pump(tester);
    expect(find.text(fa.mobileDemoBanner), findsOneWidget);
    expect(find.bySemanticsLabel(fa.mobileDemoBanner), findsOneWidget);
    expect(tester.getTopLeft(find.byType(DemoBar)), Offset.zero);
    app.controller.openQrList();
    await app.settle(tester);
    expect(find.byType(DemoBar), findsOneWidget);
    await app.connect(tester);
    expect(find.byType(DemoBar), findsOneWidget);
    await app.close(tester);
  });

  testWidgets('a password login opens the assistant with the name and the computer', (tester) async {
    final app = TestApp();
    await app.pump(tester);
    await tester.enterText(find.byKey(const Key('username')), 'N.Tavakoli');
    await tester.enterText(find.byKey(const Key('password')), 'any');
    await _tap(app, tester, find.byKey(const Key('login')));
    expect(find.text(fa.mobileDemoPeopleColleague1), findsOneWidget);
    await _tap(app, tester, find.byKey(const Key('settings')));
    expect(find.textContaining('DESKTOP-7F3K2QJ', findRichText: true), findsWidgets);
    await app.close(tester);
  });

  testWidgets('the settings sheet explains, closes by back, a tap outside and its button, and goes with the link', (
    tester,
  ) async {
    final app = TestApp();
    await app.pump(tester);
    await app.connect(tester);
    for (final close in [
      () => tester.binding.handlePopRoute(),
      () => tester.tapAt(const Offset(180, 120)),
      () => _tap(app, tester, find.byKey(const Key('closeSettings'))),
    ]) {
      expect(find.text(fa.mobileAssistantWelcomeText), findsNothing);
      await _tap(app, tester, find.byKey(const Key('settings')));
      expect(find.text(fa.mobileAssistantWelcomeText), findsOneWidget);
      // Nothing to leave in an empty conversation.
      expect(tester.widget<ListTile>(find.byKey(const Key('newConversation'))).enabled, isFalse);
      await close();
      await app.settle(tester);
      expect(app.controller.settingsOpen, isFalse);
      expect(app.controller.screen, AppScreen.assistant);
    }
    app.controller.openSettings();
    app.fake.playLink(DemoLink.longDrop);
    await app.settle(tester);
    expect(tester.widget<ListTile>(find.byKey(const Key('chats'))).enabled, isFalse);
    await tester.pump(awayLimit);
    await app.settle(tester);
    expect(app.controller.settingsOpen, isFalse);
    await app.close(tester);
  });

  testWidgets('a wrong password keeps the username and clears the password', (tester) async {
    final app = TestApp();
    await app.pump(tester);
    await tester.enterText(find.byKey(const Key('username')), FakeBridgeClient.username);
    await tester.enterText(find.byKey(const Key('password')), FakeBridgeClient.wrongPassword);
    await _tap(app, tester, find.byKey(const Key('login')));
    expect(find.text(fa.mobileErrorsWrongPassword), findsOneWidget);
    expect(tester.widget<TextField>(find.byKey(const Key('username'))).controller!.text, FakeBridgeClient.username);
    expect(tester.widget<TextField>(find.byKey(const Key('password'))).controller!.text, isEmpty);
    await app.close(tester);
  });

  testWidgets('each refusal has its own message', (tester) async {
    final app = TestApp();
    await app.pump(tester);
    for (final (login, message) in [
      (DemoLogin.notOpen, fa.mobileErrorsNotOpenTitle),
      (DemoLogin.locked, fa.mobileErrorsTooManyAttempts(minutes: '5')),
      (DemoLogin.role, fa.mobileErrorsRoleNotAllowed(permission: fa.rolesPermissionsMobileUse)),
      (DemoLogin.noSignedUsername, fa.mobileErrorsUpdateComputer),
      (DemoLogin.phoneOlder, fa.mobileErrorsUpdatePhone),
    ]) {
      app.fake.nextLogin = login;
      unawaited(app.controller.login('a', 'b'));
      await app.settle(tester);
      expect(find.text(message), findsOneWidget, reason: login.name);
    }
    await app.close(tester);
  });

  testWidgets('only a certificate without a username offers QR; another version names the side to update', (
    tester,
  ) async {
    final app = TestApp();
    await app.pump(tester);
    for (final (login, message, offersQr) in [
      (DemoLogin.noSignedUsername, fa.mobileErrorsUpdateComputer, true),
      (DemoLogin.computerOlder, fa.mobileErrorsUpdateComputer, false),
      (DemoLogin.phoneOlder, fa.mobileErrorsUpdatePhone, false),
      (DemoLogin.versionUnclear, fa.mobileErrorsUpdateBoth, false),
    ]) {
      app.fake.nextLogin = login;
      unawaited(app.controller.login('a', 'b'));
      await app.settle(tester);
      expect(find.text(message), findsOneWidget, reason: login.name);
      expect(find.text(fa.mobileErrorsUpdateHint), offersQr ? findsOneWidget : findsNothing, reason: login.name);
    }
    await app.close(tester);
  });

  testWidgets('a computer left out for its version adds a line between "not open" and its hint', (tester) async {
    final app = TestApp();
    await app.pump(tester);
    Future<List<String>> box(DemoLogin login) async {
      app.fake.nextLogin = login;
      unawaited(app.controller.login('a', 'b'));
      await app.settle(tester);
      final alert = tester.widget<AlertBox>(find.byType(AlertBox));
      return [alert.title, ...alert.lines];
    }

    expect(await box(DemoLogin.notOpen), [fa.mobileErrorsNotOpenTitle, fa.mobileErrorsNotOpenHint]);
    expect(await box(DemoLogin.notOpenComputerOlder), [
      fa.mobileErrorsNotOpenTitle,
      fa.mobileErrorsUpdateComputer,
      fa.mobileErrorsNotOpenHint,
    ]);
    await app.close(tester);
  });

  testWidgets('no computer closes both ways in, and a search opens them again', (tester) async {
    final app = TestApp();
    app.fake.search = DemoSearch.noComputer;
    await app.pump(tester);
    expect(find.text(fa.mobileErrorsNoComputer), findsOneWidget);
    expect(_enabled(tester, 'login'), isFalse);
    expect(_enabled(tester, 'qrLogin'), isFalse);
    app.fake.search = DemoSearch.found;
    await _tap(app, tester, find.text(fa.mobileConnectSearchAgain));
    expect(find.text(fa.mobileErrorsNoComputer), findsNothing);
    expect(_enabled(tester, 'login'), isTrue);
    await app.close(tester);
  });

  testWidgets('a computer that locked meanwhile leaves the QR list, and a busy one says so', (tester) async {
    final app = TestApp();
    await app.pump(tester);
    await _tap(app, tester, find.byKey(const Key('qrLogin')));
    await _tap(app, tester, find.text('DESKTOP-M2R8XKD'));
    expect(find.text(fa.mobileQrStale), findsOneWidget);
    expect(find.text('DESKTOP-M2R8XKD'), findsNothing);
    await _tap(app, tester, find.text('DESKTOP-4HN0QWE'));
    expect(find.text(fa.mobileErrorsQrBusy), findsOneWidget);
    await app.close(tester);
  });

  testWidgets('a computer that does not know the phone asks for the password first', (tester) async {
    final app = TestApp();
    await app.pump(tester);
    expect(find.text(fa.mobileConnectKept), findsOneWidget);
    await _tap(app, tester, find.byKey(const Key('qrLogin')));
    await _tap(app, tester, find.text('RECEPTION-WORKSTATION-02'));
    expect(app.controller.screen, AppScreen.connect);
    expect(find.text(fa.mobileConnectLoginFirst), findsOneWidget);
    expect(find.byKey(const Key('password')), findsOneWidget);
    await app.close(tester);
  });

  testWidgets('the scanner names the computer, refuses another code, then connects', (tester) async {
    final app = TestApp();
    await app.pump(tester);
    await _tap(app, tester, find.byKey(const Key('qrLogin')));
    await _tap(app, tester, find.text('DESKTOP-7F3K2QJ'));
    expect(app.controller.screen, AppScreen.scanner);
    expect(find.textContaining('DESKTOP-7F3K2QJ', findRichText: true), findsOneWidget);
    unawaited(app.controller.submitScan(DemoScan.wrongComputer.name));
    await app.settle(tester);
    expect(app.controller.scanState, ScanState.wrongComputer);
    expect(find.text(fa.mobileQrScanHint), findsNothing);
    unawaited(app.controller.submitScan('anything else'));
    await app.settle(tester);
    expect(app.controller.screen, AppScreen.assistant);
    await app.close(tester);
  });

  testWidgets('a refused camera explains itself and offers the password', (tester) async {
    final app = TestApp(cameraGranted: false);
    await app.pump(tester);
    await _tap(app, tester, find.byKey(const Key('qrLogin')));
    await _tap(app, tester, find.text('DESKTOP-7F3K2QJ'));
    expect(find.text(fa.mobileQrCameraText), findsOneWidget);
    await _tap(app, tester, find.text(fa.mobileConnectPasswordLogin));
    expect(app.controller.screen, AppScreen.connect);
    await app.close(tester);
  });

  testWidgets('back goes one screen back and closes the code', (tester) async {
    final app = TestApp();
    await app.pump(tester);
    await _tap(app, tester, find.byKey(const Key('qrLogin')));
    await _tap(app, tester, find.text('DESKTOP-7F3K2QJ'));
    await tester.binding.handlePopRoute();
    await app.settle(tester);
    expect(app.controller.screen, AppScreen.qrList);
    await tester.binding.handlePopRoute();
    await app.settle(tester);
    expect(app.controller.screen, AppScreen.connect);
    await app.close(tester);
  });

  testWidgets('camera, gallery and microphone are there only when the computer takes them, the notice always', (
    tester,
  ) async {
    final app = TestApp();
    await app.pump(tester);
    await app.connect(tester);
    for (final on in [true, false]) {
      app.fake.playMedia(on: on);
      await app.settle(tester);
      for (final tool in ['pick', 'camera', 'microphone']) {
        expect(find.byKey(Key(tool)), on ? findsOneWidget : findsNothing);
      }
      expect(find.text(fa.assistantNotice), findsOneWidget);
    }
    await app.close(tester);
  });

  testWidgets('the microphone asks to download what turns speech into text on the computer', (tester) async {
    final app = TestApp();
    await app.pump(tester);
    await app.connect(tester);
    app.fake.playNoSpeech();
    await app.settle(tester);
    expect(find.byKey(const Key('pick')), findsNothing);
    await _tap(app, tester, find.byKey(const Key('microphone')));
    expect(find.text(fa.speechModelTitle), findsOneWidget);
    expect(find.textContaining('DESKTOP-7F3K2QJ', findRichText: true), findsWidgets);
    await tester.binding.handlePopRoute();
    await app.settle(tester);
    expect((app.controller.offeringSpeech, app.controller.screen), (false, AppScreen.assistant));

    await _tap(app, tester, find.byKey(const Key('microphone')));
    await _tap(app, tester, find.byKey(const Key('confirmQuestion')));
    expect(find.text(fa.speechModelTitle), findsNothing);
    expect(app.controller.media.voice, isTrue);
    expect(find.byKey(const Key('pick')), findsOneWidget);
    await app.close(tester);
  });

  testWidgets('a sent photo shows small in its message, a photo of an earlier conversation as a number', (
    tester,
  ) async {
    final app = TestApp();
    await app.pump(tester);
    await app.connect(tester);
    final photo = File('assets/images/logo.png').readAsBytesSync();
    app.controller.attachments
      ..addPhoto(photo)
      ..addPhoto(photo);
    await app.settle(tester);
    expect(find.byType(PhotoThumb), findsNWidgets(2));
    app.fake.nextTurn = DemoTurn.patient;
    unawaited(app.controller.send('request', withPhotos: true));
    await app.settle(tester);
    final message = find.ancestor(of: find.text('request'), matching: find.byType(FractionallySizedBox));
    expect(find.descendant(of: message, matching: find.byType(PhotoThumb)), findsNWidgets(2));
    expect(find.byType(PhotoThumb), findsNWidgets(2));
    expect(find.text(fa.mobileChatsPhotos(number: '2')), findsNothing);
    final own = app.controller.chat.conversation!;
    Future<void> open(String id) async {
      app.controller.openChats();
      await app.settle(tester);
      unawaited(app.controller.openChat(app.controller.chats.items.firstWhere((item) => item.id == id)));
      await app.settle(tester);
      expect((app.controller.screen, app.controller.chat.conversation), (AppScreen.assistant, id));
    }

    await open(own);
    expect(find.byType(PhotoThumb), findsNWidgets(2));
    await open('chat-2');
    await open(own);
    expect(find.byType(PhotoThumb), findsNothing);
    expect(find.text(fa.mobileChatsPhotos(number: '2')), findsOneWidget);
    await app.close(tester);
  });

  testWidgets('an example fills the box and sends nothing', (tester) async {
    final app = TestApp();
    await app.pump(tester);
    await app.connect(tester);
    expect(_sendEnabled(tester), isFalse);
    // The computer's own, by name; a title a doctor is registered with is not said twice.
    const doctor = 'دکتر سارا محمدی';
    expect(find.text(fa.mobileSuggestDoctorToday(doctor: doctor)), findsOneWidget);
    expect(find.text(fa.mobileSuggestTomorrow), findsOneWidget);
    await _tap(app, tester, find.text(fa.mobileSuggestBookWith(patient: fa.mobileDemoPeopleOther, doctor: doctor)));
    expect(app.controller.chat.isEmpty, isTrue);
    expect(_sendEnabled(tester), isTrue);
    await _tap(app, tester, find.byKey(const Key('send')));
    expect(find.byKey(const Key('confirm')), findsOneWidget);
    expect(tester.widget<TextField>(find.byKey(const Key('message'))).controller!.text, isEmpty);
    await app.close(tester);
  });

  testWidgets('a running turn offers stop instead of send', (tester) async {
    final app = TestApp();
    await app.pump(tester);
    await app.connect(tester);
    unawaited(app.controller.send('request'));
    await tester.pump();
    expect(find.byKey(const Key('send')), findsNothing);
    await tester.tap(find.byKey(const Key('stop')));
    await app.settle(tester);
    expect(find.text(fa.assistantStatusStopped), findsOneWidget);
    expect(find.byKey(const Key('confirm')), findsNothing);
    await app.close(tester);
  });

  testWidgets('confirm books, one tap undoes, and the button is gone', (tester) async {
    final app = TestApp();
    await app.pump(tester);
    await app.connect(tester);
    await app.play(tester, DemoTurn.book);
    await _tap(app, tester, find.byKey(const Key('confirm')));
    expect(find.text(fa.assistantCardsDoneCreate), findsOneWidget);
    expect(find.byKey(const Key('confirm')), findsNothing);
    await _tap(app, tester, find.byKey(const Key('undo')));
    expect(find.text(fa.assistantCardsCancelledUndo), findsOneWidget);
    expect(find.byKey(const Key('undo')), findsNothing);
    await app.close(tester);
  });

  testWidgets('dismiss writes nothing', (tester) async {
    final app = TestApp();
    await app.pump(tester);
    await app.connect(tester);
    await app.play(tester, DemoTurn.cancel);
    expect(find.text(fa.assistantCardsConfirmTitleCancel), findsOneWidget);
    await _tap(app, tester, find.byKey(const Key('dismiss')));
    expect(find.text(fa.assistantCardsCancelledCancel), findsOneWidget);
    await app.close(tester);
  });

  testWidgets('a chooser row books in one tap, its warning shows, and none books nothing', (tester) async {
    final app = TestApp();
    await app.pump(tester);
    await app.connect(tester);
    await app.play(tester, DemoTurn.chooser);
    expect(find.text(fa.assistantCardsChooserBook), findsNWidgets(2));
    expect(find.text(fa.assistantReasonsSameDay), findsOneWidget);
    await _tap(app, tester, find.byKey(const Key('chooseNone')));
    expect(find.text(fa.assistantCardsCancelledCreate), findsOneWidget);
    await app.play(tester, DemoTurn.chooser);
    await _tap(app, tester, find.text(fa.assistantCardsChooserBook).first);
    expect(find.text(fa.assistantCardsDoneCreate), findsOneWidget);
    await app.close(tester);
  });

  testWidgets('a similar name is asked about, for a patient and for a doctor', (tester) async {
    final app = TestApp();
    await app.pump(tester);
    await app.connect(tester);
    await app.play(tester, DemoTurn.meantPatient);
    expect(find.text(fa.assistantCardsChooserMeantPatient), findsOneWidget);
    expect(find.text(fa.assistantCardsChooserChoose), findsOneWidget);
    await _tap(app, tester, find.byKey(const Key('chooseNone')));
    await app.play(tester, DemoTurn.meantDoctor);
    expect(find.text(fa.assistantCardsChooserMeantDoctor), findsOneWidget);
    expect(find.text(fa.assistantCardsChooserChoose), findsNothing);
    await _tap(app, tester, find.text(fa.assistantCardsChooserChooseDoctor));
    // No card takes its place: it stays, without buttons.
    expect(find.text(fa.assistantCardsChooserMeantDoctor), findsOneWidget);
    expect(find.text(fa.assistantCardsChooserChooseDoctor), findsNothing);
    expect(find.byKey(const Key('chooseNone')), findsNothing);
    expect(app.controller.chat.cardWaits, isFalse);
    await app.close(tester);
  });

  testWidgets('a clash names the appointment and books only as an outlined choice', (tester) async {
    final app = TestApp();
    await app.pump(tester);
    await app.connect(tester);
    await app.play(tester, DemoTurn.clash);
    expect(find.textContaining(fa.mobileDemoPeopleOther), findsOneWidget);
    expect(tester.widget(find.byKey(const Key('confirm'))), isA<OutlinedButton>());
    expect(find.text(fa.assistantCardsConfirmBookAnyway), findsOneWidget);
    await app.close(tester);
  });

  testWidgets('an unchecked card can be checked again', (tester) async {
    final app = TestApp();
    await app.pump(tester);
    await app.connect(tester);
    await app.play(tester, DemoTurn.notChecked);
    expect(find.text(fa.assistantCardsNotChecked), findsOneWidget);
    await _tap(app, tester, find.byKey(const Key('recheck')));
    expect(find.text(fa.assistantCardsNotChecked), findsNothing);
    expect(find.byKey(const Key('confirm')), findsOneWidget);
    await app.close(tester);
  });

  testWidgets('patient, list, not found, denied and too many cards', (tester) async {
    final app = TestApp();
    await app.pump(tester);
    await app.connect(tester);
    await app.play(tester, DemoTurn.patient);
    expect(find.textContaining(fa.mobileDemoPeopleAlert1), findsOneWidget);
    expect(find.textContaining(fa.patientsAlertsSeveritiesCritical), findsOneWidget);
    await app.play(tester, DemoTurn.dayList);
    expect(find.textContaining(fa.appointmentsNoDoctor), findsOneWidget);
    await app.play(tester, DemoTurn.notFound);
    expect(find.text(fa.mobileAssistantNotFoundOnComputer), findsOneWidget);
    await app.play(tester, DemoTurn.notFoundNoCreate);
    expect(find.text(fa.assistantCardsNotFoundTitle), findsNWidgets(2));
    expect(find.text(fa.mobileAssistantNotFoundOnComputer), findsOneWidget);
    await app.play(tester, DemoTurn.denied);
    expect(find.text(fa.assistantCardsDenied(permission: fa.rolesPermissionsAiAppointmentsCancel)), findsOneWidget);
    await app.play(tester, DemoTurn.tooMany);
    expect(find.text(fa.assistantCardsTooMany), findsOneWidget);
    // AC-105: a card of a newer computer ends nothing.
    await app.play(tester, DemoTurn.unknownCard);
    expect(find.text(fa.mobileCardsUnknown), findsOneWidget);
    await app.play(tester, DemoTurn.denied);
    expect(find.text(fa.assistantCardsDenied(permission: fa.rolesPermissionsAiAppointmentsCancel)), findsNWidgets(2));
    await app.close(tester);
  });

  testWidgets('a chosen time is sent as the next message', (tester) async {
    final app = TestApp();
    await app.pump(tester);
    await app.connect(tester);
    await app.play(tester, DemoTurn.timeChoice);
    await _tap(app, tester, find.widgetWithText(OutlinedButton, '22:00'));
    expect(app.controller.chat.items.whereType<UserLine>().last.text, '22:00');
    await app.close(tester);
  });

  testWidgets('an error that allows it offers a retry', (tester) async {
    final app = TestApp();
    await app.pump(tester);
    await app.connect(tester);
    await app.play(tester, DemoTurn.retry);
    await _tap(app, tester, find.byKey(const Key('retry')));
    expect(find.byKey(const Key('confirm')), findsOneWidget);
    expect(find.byKey(const Key('retry')), findsNothing);
    await app.close(tester);
  });

  testWidgets('an ended conversation keeps the unsent text for the new one', (tester) async {
    final app = TestApp();
    await app.pump(tester);
    await app.connect(tester);
    app.fake.nextTurn = DemoTurn.conversationEnd;
    await tester.enterText(find.byKey(const Key('message')), 'unsent');
    await tester.pump();
    await tester.tap(find.byKey(const Key('send')));
    await app.settle(tester);
    expect(find.text(fa.assistantEnded), findsOneWidget);
    await _tap(app, tester, find.byKey(const Key('startNew')));
    expect(tester.widget<TextField>(find.byKey(const Key('message'))).controller!.text, 'unsent');
    expect(_sendEnabled(tester), isTrue);
    await app.close(tester);
  });

  testWidgets('while the link is down the conversation shows and every button is off', (tester) async {
    final app = TestApp();
    await app.pump(tester);
    await app.connect(tester);
    await app.play(tester, DemoTurn.book);
    app.fake.playLink(DemoLink.drop);
    await app.settle(tester);
    expect(find.text(fa.mobileAssistantReconnecting), findsOneWidget);
    expect(_enabled(tester, 'confirm'), isFalse);
    expect(_enabled(tester, 'dismiss'), isFalse);
    expect(tester.widget<TextField>(find.byKey(const Key('message'))).enabled, isFalse);
    await tester.pump(FakeBridgeClient.dropTime);
    await app.settle(tester);
    expect(_enabled(tester, 'confirm'), isTrue);
    await app.close(tester);
  });

  testWidgets('each end of a session leaves no name or message on screen', (tester) async {
    final app = TestApp();
    await app.pump(tester);
    for (final (link, message) in [
      (DemoLink.locked, fa.mobileEndedLocked),
      (DemoLink.appClosed, fa.mobileEndedLost),
      (DemoLink.replaced, fa.mobileEndedReplaced),
      (DemoLink.byComputer, fa.mobileEndedByComputer),
      (DemoLink.roleRemoved, fa.mobileErrorsRoleNotAllowed(permission: fa.rolesPermissionsMobileUse)),
    ]) {
      await app.connect(tester);
      await app.play(tester, DemoTurn.patient);
      expect(find.textContaining(fa.mobileDemoPeoplePatientLast), findsWidgets);
      app.fake.playLink(link);
      await app.settle(tester);
      expect(find.text(message), findsOneWidget, reason: link.name);
      expect(find.textContaining(fa.mobileDemoPeoplePatientLast), findsNothing);
      expect(find.textContaining(fa.mobileDemoPeopleColleague1), findsNothing);
      expect(tester.widget<TextField>(find.byKey(const Key('username'))).controller!.text, isEmpty);
    }
    await app.close(tester);
  });

  testWidgets('the message field is kept from the autofill service, the login fields are not', (tester) async {
    final app = TestApp();
    await app.pump(tester);
    Future<Object?> autofillOf(String key) async {
      await tester.showKeyboard(find.byKey(Key(key)));
      return tester.testTextInput.setClientArgs!['autofill'];
    }

    expect(await autofillOf('username'), isNotNull);
    expect(await autofillOf('password'), isNotNull);
    await app.connect(tester);
    expect(await autofillOf('message'), isNull);
    await app.close(tester);
  });

  testWidgets('a typed password is gone after 2 minutes in the background', (tester) async {
    final app = TestApp();
    await app.pump(tester);
    TextField password() => tester.widget(find.byKey(const Key('password')));
    Future<void> away(Duration time) async {
      app.controller.didChangeAppLifecycleState(AppLifecycleState.paused);
      app.now += time;
      app.controller.didChangeAppLifecycleState(AppLifecycleState.hidden);
      await app.settle(tester);
    }

    await tester.enterText(find.byKey(const Key('password')), 'typed');
    await tester.tap(find.byTooltip(fa.mobileConnectShowPassword));
    await away(const Duration(minutes: 1));
    expect(password().controller!.text, 'typed');
    await away(const Duration(minutes: 3));
    expect(password().controller!.text, isEmpty);
    expect(password().obscureText, isTrue);
    await app.close(tester);
  });

  testWidgets('a refused request keeps the text to send again', (tester) async {
    final app = TestApp();
    await app.pump(tester);
    await app.connect(tester);
    app.fake.nextTurn = DemoTurn.busy;
    await tester.enterText(find.byKey(const Key('message')), 'unsent');
    await tester.pump();
    await tester.tap(find.byKey(const Key('send')));
    await app.settle(tester);
    expect(find.text(fa.assistantErrorsBusy), findsOneWidget);
    expect(tester.widget<TextField>(find.byKey(const Key('message'))).controller!.text, 'unsent');
    expect(_sendEnabled(tester), isTrue);
    await app.close(tester);
  });

  testWidgets('a refused resume names the reason', (tester) async {
    final app = TestApp();
    await app.pump(tester);
    for (final (link, message) in [
      (DemoLink.lost, fa.mobileEndedLost),
      (DemoLink.roleRemovedWhileAway, fa.mobileErrorsRoleNotAllowed(permission: fa.rolesPermissionsMobileUse)),
    ]) {
      await app.connect(tester);
      app.fake.playLink(link);
      await app.settle(tester);
      expect(find.text(fa.mobileAssistantReconnecting), findsOneWidget);
      await tester.pump(FakeBridgeClient.dropTime);
      await app.settle(tester);
      expect(find.text(message), findsOneWidget, reason: link.name);
    }
    await app.close(tester);
  });

  testWidgets('a long conversation opens at its end and reads the earlier messages on the way up', (tester) async {
    final app = TestApp();
    await app.pump(tester);
    app.fake.nextLogin = DemoLogin.withLongHistory;
    unawaited(app.controller.login('a', 'b'));
    await app.settle(tester);
    expect(app.controller.chat.items, hasLength(FakeBridgeClient.messagePage));
    // It is measured from the newest message.
    final scroll = tester.state<ScrollableState>(find.byType(Scrollable).first).position;
    expect(scroll.pixels, 0);
    expect(scroll.axisDirection, AxisDirection.up);
    final height = scroll.maxScrollExtent;
    scroll.jumpTo(height);
    await app.settle(tester);
    expect(app.controller.chat.items, hasLength(2 * FakeBridgeClient.messagePage));
    // What was in sight did not move.
    expect(scroll.pixels, height);
    expect(scroll.maxScrollExtent, greaterThan(height));
    scroll.jumpTo(scroll.maxScrollExtent);
    await app.settle(tester);
    expect(app.controller.chat.items, hasLength(FakeBridgeClient.longChat));
    expect(app.controller.chat.more, isFalse);
    await app.close(tester);
  });

  testWidgets('an earlier conversation shows its texts and what became of its cards', (tester) async {
    final app = TestApp();
    await app.pump(tester);
    app.fake.nextLogin = DemoLogin.withHistory;
    unawaited(app.controller.login('a', 'b'));
    await app.settle(tester);
    final tool = fa.assistantLogToolsCreateAppointment;
    expect(find.text('$tool · ${fa.assistantLogOutcomesSucceeded}'), findsOneWidget);
    expect(find.text('$tool · ${fa.assistantLogOutcomesExpired}'), findsOneWidget);
    await app.close(tester);
  });

  testWidgets('another bridge version closes both ways in and says once which side to update', (tester) async {
    final app = TestApp();
    await app.pump(tester);
    for (final (search, login, message) in [
      (DemoSearch.computerOlder, DemoLogin.computerOlder, fa.mobileErrorsUpdateComputer),
      (DemoSearch.phoneOlder, DemoLogin.phoneOlder, fa.mobileErrorsUpdatePhone),
      (DemoSearch.versionUnclear, DemoLogin.versionUnclear, fa.mobileErrorsUpdateBoth),
    ]) {
      app.fake.search = search;
      unawaited(app.controller.searchAgain());
      await app.settle(tester);
      expect(_enabled(tester, 'login'), isFalse);
      expect(_enabled(tester, 'qrLogin'), isFalse);
      // A login that was waiting for the search comes back with the same reason.
      app.fake.nextLogin = login;
      unawaited(app.controller.login('a', 'b'));
      await app.settle(tester);
      expect(find.text(message), findsOneWidget, reason: 'connect, ${search.name}');
      app.controller.openQrList();
      await app.settle(tester);
      expect(find.text(message), findsOneWidget, reason: 'QR list, ${search.name}');
      expect(find.text(fa.mobileErrorsUpdateHint), findsNothing);
      app.controller.backToConnect();
      await app.settle(tester);
    }
    await app.close(tester);
  });

  Future<TestApp> openList(WidgetTester tester, {Size size = const Size(360, 640)}) async {
    final app = TestApp();
    await app.pump(tester, size: size);
    app.fake.nextLogin = DemoLogin.withHistory;
    unawaited(app.controller.login('a', 'b'));
    await app.settle(tester);
    await _choose(app, tester, 'chats');
    expect(find.text(fa.mobileChatsTitle), findsOneWidget);
    return app;
  }

  testWidgets('the list marks the open conversation, opens another and comes back', (tester) async {
    final app = await openList(tester);
    expect(find.text(fa.mobileChatsCurrent), findsOneWidget);
    expect(
      find.descendant(of: find.byKey(const ValueKey('chat-1')), matching: find.text(fa.mobileChatsCurrent)),
      findsOneWidget,
    );
    expect(find.text(fa.assistantUntitled), findsOneWidget);
    expect(find.textContaining('DESKTOP-7F3K2QJ', findRichText: true), findsOneWidget);
    await _tap(app, tester, find.byKey(const Key('open.chat-2')));
    expect(app.controller.screen, AppScreen.assistant);
    expect(app.controller.chat.conversation, 'chat-2');
    await _choose(app, tester, 'chats');
    await tester.binding.handlePopRoute();
    await app.settle(tester);
    expect(app.controller.screen, AppScreen.assistant);
    await app.close(tester);
  });

  testWidgets('the next page of the list comes while scrolling', (tester) async {
    final app = await openList(tester);
    expect(app.controller.chats.items, hasLength(FakeBridgeClient.chatPage));
    await tester.fling(find.byType(ListView), const Offset(0, -3000), 4000);
    await app.settle(tester);
    await app.settle(tester);
    expect(app.controller.chats.items, hasLength(26));
    expect(app.controller.chats.more, isFalse);
    await app.close(tester);
  });

  testWidgets('a delete is asked about, back and a tap outside keep it, and it names what goes', (tester) async {
    final app = await openList(tester);
    final bin = find.byKey(const Key('delete.chat-2'));
    await _tap(app, tester, bin);
    expect(find.text(fa.assistantDeleteDialogDescription(title: fa.mobileDemoReply)), findsOneWidget);
    await tester.binding.handlePopRoute();
    await app.settle(tester);
    expect(find.byKey(const Key('confirmQuestion')), findsNothing);
    expect(app.controller.screen, AppScreen.chats);
    await _tap(app, tester, bin);
    await tester.tapAt(const Offset(180, 80));
    await app.settle(tester);
    expect(find.byKey(const Key('confirmQuestion')), findsNothing);
    await _tap(app, tester, bin);
    await _tap(app, tester, find.byKey(const Key('confirmQuestion')));
    expect(bin, findsNothing);
    expect(app.controller.chat.conversation, 'chat-1');
    // Deleting the open one leaves an empty new conversation behind the list.
    await _tap(app, tester, find.byKey(const Key('delete.chat-1'), skipOffstage: false));
    await _tap(app, tester, find.byKey(const Key('confirmQuestion')));
    expect(app.controller.screen, AppScreen.chats);
    expect(app.controller.chat.isEmpty, isTrue);
    await app.close(tester);
  });

  testWidgets('without a link nothing in the list can be opened or deleted, and the question waits', (tester) async {
    final app = await openList(tester);
    await _tap(app, tester, find.byKey(const Key('delete.chat-2')));
    app.fake.playLink(DemoLink.drop);
    await app.settle(tester);
    expect(_enabled(tester, 'confirmQuestion'), isFalse);
    expect(find.text(fa.mobileAssistantReconnectLine), findsNWidgets(2));
    await _tap(app, tester, find.byKey(const Key('cancelQuestion')));
    expect(tester.widget<IconButton>(find.byKey(const Key('delete.chat-2'))).onPressed, isNull);
    expect(tester.widget<InkWell>(find.byKey(const Key('open.chat-2'))).onTap, isNull);
    await tester.pump(FakeBridgeClient.dropTime);
    await app.settle(tester);
    expect(find.text(fa.mobileAssistantReconnectLine), findsNothing);
    expect(tester.widget<InkWell>(find.byKey(const Key('open.chat-2'))).onTap, isNotNull);
    await app.close(tester);
  });

  testWidgets('an empty list and one that could not be read', (tester) async {
    final app = await openList(tester);
    app.controller.closeChats();
    app.fake.nextChats = DemoChats.empty;
    app.controller.openChats();
    await app.settle(tester);
    expect(find.text(fa.assistantNoConversations), findsOneWidget);
    expect(find.byKey(const Key('newFromList')), findsOneWidget);
    app.controller.closeChats();
    app.fake.nextChats = DemoChats.failed;
    app.controller.openChats();
    await app.settle(tester);
    expect(find.text(fa.mobileChatsLoadFailed), findsOneWidget);
    await _tap(app, tester, find.byKey(const Key('retryChats')));
    expect(find.byKey(const Key('open.chat-2')), findsOneWidget);
    await app.close(tester);
  });

  testWidgets('a waiting card is named before another conversation opens', (tester) async {
    final app = TestApp();
    await app.pump(tester);
    await app.connect(tester);
    await app.play(tester, DemoTurn.book);
    await _choose(app, tester, 'newConversation');
    expect(find.text(fa.mobileChatsCardCloses), findsOneWidget);
    // Back keeps the card.
    await tester.binding.handlePopRoute();
    await app.settle(tester);
    expect(find.text(fa.mobileChatsCardCloses), findsNothing);
    expect(find.byKey(const Key('confirm')), findsOneWidget);
    await _choose(app, tester, 'chats');
    await _tap(app, tester, find.byKey(const Key('open.chat-2')));
    expect(find.text(fa.mobileChatsCardCloses), findsOneWidget);
    await _tap(app, tester, find.byKey(const Key('confirmQuestion')));
    expect(app.controller.chat.conversation, 'chat-2');
    expect(find.byKey(const Key('confirm')), findsNothing);
    await app.close(tester);
  });

  testWidgets('a conversation that runs on the computer has no buttons and no message box', (tester) async {
    final app = TestApp();
    await app.pump(tester);
    await app.connect(tester);
    app.fake.playLink(DemoLink.busy);
    await app.settle(tester);
    expect(find.text(fa.mobileChatsBusyOnComputer), findsOneWidget);
    expect(find.text(fa.mobileChatsCardOnComputer), findsOneWidget);
    for (final key in ['confirm', 'dismiss', 'message', 'send']) {
      expect(find.byKey(Key(key)), findsNothing, reason: key);
    }
    await tester.pump(FakeBridgeClient.offlineTime);
    await app.settle(tester);
    expect(find.byKey(const Key('message')), findsOneWidget);
    await app.close(tester);
  });

  testWidgets('a long absence shows who and which computer, and no message until it is read again', (tester) async {
    final app = TestApp();
    await app.pump(tester);
    await app.connect(tester);
    await app.play(tester, DemoTurn.patient);
    app.fake.playLink(DemoLink.lost);
    app.controller.didChangeAppLifecycleState(AppLifecycleState.paused);
    app.now += const Duration(minutes: 3);
    app.controller.didChangeAppLifecycleState(AppLifecycleState.hidden);
    await app.settle(tester);
    expect(find.text(fa.mobileDemoPeopleColleague1), findsOneWidget);
    expect(find.textContaining(fa.mobileDemoPeoplePatientLast), findsNothing);
    expect(find.byIcon(Icons.wifi_off), findsNothing);
    expect(find.byKey(const Key('disconnect')), findsOneWidget);
    await tester.pump(FakeBridgeClient.dropTime);
    await app.settle(tester);
    expect(find.text(fa.mobileEndedLost), findsOneWidget);
    await app.close(tester);
  });

  testWidgets('a computer that is not found is said after 10 seconds', (tester) async {
    final app = TestApp();
    await app.pump(tester);
    await app.connect(tester);
    app.fake.playLink(DemoLink.longDrop);
    await tester.pump(awayLimit);
    await app.settle(tester);
    expect(app.controller.screen, AppScreen.connecting);
    expect(find.byIcon(Icons.wifi_off), findsNothing);
    await tester.pump(const Duration(seconds: 10));
    expect(find.byIcon(Icons.wifi_off), findsOneWidget);
    await tester.pump(FakeBridgeClient.longDropTime - awayLimit);
    await app.settle(tester);
    expect(app.controller.screen, AppScreen.assistant);
    await app.close(tester);
  });

  testWidgets('disconnecting shows no reason', (tester) async {
    final app = TestApp();
    await app.pump(tester);
    await app.connect(tester);
    await _choose(app, tester, 'disconnect');
    expect(app.controller.screen, AppScreen.connect);
    expect(app.controller.endReason, isNull);
    await app.close(tester);
  });

  testWidgets('every state of the demo list has its label and plays', (tester) async {
    final app = TestApp();
    await app.pump(tester);
    for (final (group, values) in [
      ('search', DemoSearch.values),
      ('login', DemoLogin.values),
      ('scan', DemoScan.values),
      ('turn', DemoTurn.values),
      ('link', DemoLink.values),
      ('chats', DemoChats.values),
    ]) {
      for (final name in ['title', for (final Enum value in values) value.name]) {
        expect(demoLabel(fa, group, name), isNotNull, reason: '$group.$name');
      }
    }
    await _tap(app, tester, find.byKey(const Key('demoStates')));
    await _tap(app, tester, find.byKey(const Key('demo.login.ok')));
    await app.settle(tester);
    expect(app.controller.screen, AppScreen.assistant);
    await app.close(tester);
  });

  // AC-60: no overflow (a RenderFlex overflow fails the test) at the smallest and a large size, both themes.
  for (final size in const [Size(360, 640), Size(430, 932)]) {
    for (final brightness in Brightness.values) {
      testWidgets('every state fits at ${size.width.toInt()}x${size.height.toInt()}, ${brightness.name}', (
        tester,
      ) async {
        final app = TestApp();
        await app.pump(tester, size: size, brightness: brightness);
        for (final search in DemoSearch.values) {
          app.fake.search = search;
          unawaited(app.controller.searchAgain());
          await app.settle(tester);
          app.controller.openQrList();
          await app.settle(tester);
          app.controller.backToConnect();
          await app.settle(tester);
        }
        await app.connect(tester);
        app.controller.openSettings();
        await app.settle(tester);
        app.controller.closeSettings();
        for (final turn in DemoTurn.values) {
          await app.play(tester, turn);
        }
        app.controller.openChats();
        await app.settle(tester);
        unawaited(app.controller.openChat(app.controller.chats.items[1]));
        await app.settle(tester);
        app.fake.playLink(DemoLink.busy);
        await app.settle(tester);
        app.fake.playLink(DemoLink.gone);
        await app.settle(tester);
        app.controller.askDelete(app.controller.chats.items.first);
        app.fake.playLink(DemoLink.longDrop);
        await app.settle(tester);
        app.controller.keepChat();
        await tester.pump(awayLimit);
        await tester.pump(const Duration(seconds: 10));
        await app.settle(tester);
        await app.close(tester);
      });
    }
  }
}
