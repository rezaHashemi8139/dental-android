import 'dart:async';

import 'package:dental_mobile/app.dart';
import 'package:dental_mobile/app_controller.dart';
import 'package:dental_mobile/bridge/bridge_client.dart';
import 'package:dental_mobile/bridge/create_bridge.dart';
import 'package:dental_mobile/bridge/fake_bridge_client.dart';
import 'package:dental_mobile/demo/demo_bar.dart';
import 'package:dental_mobile/widgets/demo_mode_bar.dart';
import 'package:dental_mobile/widgets/test_build_bar.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'support/support.dart';

void main() {
  setUpAll(loadAppFonts);

  testWidgets('the bridge is chosen by name, and an unknown name never gives the fake one', (tester) async {
    expect(createBridge('fake'), isA<FakeBridgeClient>());
    expect(() => createBridge('Fake'), throwsArgumentError);
    expect(() => createBridge(''), throwsArgumentError);
    await tester.pump(const Duration(seconds: 2));
  });

  testWidgets('the test build logs in with the password and never mentions QR', (tester) async {
    final app = TestApp();
    await app.pump(tester, testBuild: true);
    expect(find.byKey(const Key('qrLogin')), findsNothing);
    expect(find.text(fa.mobileConnectOr), findsNothing);
    for (final login in [DemoLogin.locked, DemoLogin.noSignedUsername]) {
      app.fake.nextLogin = login;
      unawaited(app.controller.login('a', 'b'));
      await app.settle(tester);
      expect(app.controller.refusal, isNotNull);
      expect(find.textContaining('QR', findRichText: true), findsNothing, reason: login.name);
    }
    await app.connect(tester);
    await app.close(tester);
  });

  testWidgets('the normal build has the QR login', (tester) async {
    final app = TestApp();
    await app.pump(tester);
    expect(find.byKey(const Key('qrLogin')), findsOneWidget);
    expect(find.byType(TestBuildBar), findsNothing);
    await app.close(tester);
  });

  testWidgets('with a client other than the fake one, only the test build has a bar', (tester) async {
    final bridge = ManualBridge();
    final controller = AppController(bridge, camera: FakeCamera());
    for (final testBuild in [true, false]) {
      await tester.pumpWidget(DentalApp(controller: controller, testBuild: testBuild));
      expect(find.text(fa.mobileTestBuildBanner), testBuild ? findsOneWidget : findsNothing);
      expect(find.byType(DemoBar), findsNothing);
    }
    // It stays on the screens of a session.
    await tester.pumpWidget(DentalApp(controller: controller, testBuild: true));
    unawaited(controller.login('user', 'password'));
    bridge.loginAnswer.complete(Connected(bridge.newSession()));
    await tester.pump();
    await tester.pump();
    expect(controller.screen, AppScreen.assistant);
    expect(find.text(fa.mobileTestBuildBanner), findsOneWidget);
    expect(find.byType(DemoModeBar), findsNothing);
  });

  testWidgets('a session with a computer in demo mode says so on top, until it ends', (tester) async {
    final bridge = ManualBridge();
    final controller = AppController(bridge, camera: FakeCamera());
    await tester.pumpWidget(DentalApp(controller: controller));
    expect(find.byType(DemoModeBar), findsNothing);
    unawaited(controller.login('demo', 'demo'));
    bridge.loginAnswer.complete(Connected(bridge.newSession(isDemo: true)));
    await tester.pump();
    await tester.pump();
    expect(controller.screen, AppScreen.assistant);
    expect(find.bySemanticsLabel(fa.mobileDemoModeBanner), findsOneWidget);
    expect(tester.getTopLeft(find.byType(DemoModeBar)), Offset.zero);
    expect(find.text(fa.mobileDemoModeAssistantOff), findsOneWidget);
    expect(find.textContaining('اینترنت', findRichText: true), findsNothing);
    unawaited(bridge.sessionEvents.close());
    await tester.pump();
    await tester.pump();
    expect(controller.session, isNull);
    expect(find.byType(DemoModeBar), findsNothing);
  });
}
