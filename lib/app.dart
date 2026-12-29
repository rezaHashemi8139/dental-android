import 'package:flutter/foundation.dart' show kReleaseMode;
import 'package:material_ui/material_ui.dart';

import 'app_controller.dart';
import 'bridge/fake_bridge_client.dart';
import 'build_config.dart';
import 'demo/demo_bar.dart';
import 'l10n/generated/app_localizations.dart';
import 'screens/assistant_screen.dart';
import 'screens/camera_denied_screen.dart';
import 'screens/camera_screen.dart';
import 'screens/chats_screen.dart';
import 'screens/connect_screen.dart';
import 'screens/connecting_screen.dart';
import 'screens/qr_list_screen.dart';
import 'screens/scanner_screen.dart';
import 'theme/app_theme.dart';
import 'widgets/demo_mode_bar.dart';
import 'widgets/file_panel.dart';
import 'widgets/test_build_bar.dart';

/// Persian only, right to left (v1). One screen at a time, chosen by the controller: no page stack, so nothing
/// of an ended session is left under another page. No state restoration anywhere (FR-29f).
class DentalApp extends StatefulWidget {
  const DentalApp({
    super.key,
    required this.controller,
    this.cameraView = QrCameraView.new,
    this.testBuild = BuildConfig.testBuild,
  });

  final AppController controller;
  final CameraViewBuilder cameraView;

  /// Password login only, and a bar on every screen.
  final bool testBuild;

  @override
  State<DentalApp> createState() => _DentalAppState();
}

class _DentalAppState extends State<DentalApp> {
  final _navigator = GlobalKey<NavigatorState>();

  AppController get _controller => widget.controller;

  @override
  Widget build(BuildContext context) => MaterialApp(
    onGenerateTitle: (context) => AppLocalizations.of(context).assistantTitle,
    debugShowCheckedModeBanner: false,
    navigatorKey: _navigator,
    locale: const Locale('fa'),
    supportedLocales: AppLocalizations.supportedLocales,
    localizationsDelegates: const [AppLocalizations.delegate, ...GlobalMaterialLocalizations.delegates],
    theme: buildTheme(Brightness.light),
    darkTheme: buildTheme(Brightness.dark),
    builder: (context, child) =>
        ListenableBuilder(listenable: _controller, builder: (context, _) => _withBar(context, child!)),
    home: ListenableBuilder(
      listenable: Listenable.merge([_controller, _controller.files]),
      builder: (context, _) => PopScope(
        canPop: switch (_controller.screen) {
          _ when _controller.files.offer != null => false,
          AppScreen.connect || AppScreen.connecting => true,
          AppScreen.assistant =>
            _controller.leaving == null &&
                !_controller.picking &&
                !_controller.settingsOpen &&
                !_controller.offeringSpeech,
          _ => false,
        },
        onPopInvokedWithResult: (popped, _) {
          if (!popped) _back();
        },
        child: FileLayer(files: _controller.files, hostname: _controller.session?.hostname, child: _screen()),
      ),
    ),
  );

  /// The demo bar is tied to the client itself, so a build with the fake client always says so.
  Widget _withBar(BuildContext context, Widget child) {
    final bridge = _controller.bridge;
    final bar = switch (bridge) {
      // The condition leaves the demo bar out of a release build.
      FakeBridgeClient() when !kReleaseMode => DemoBar(controller: _controller, fake: bridge, navigator: _navigator),
      _ when _controller.session?.isDemo ?? false => const DemoModeBar(),
      _ when widget.testBuild => const TestBuildBar(),
      _ => null,
    };
    // Also without a bar: the pages keep their place when it comes and goes with a session.
    return Column(
      // Painted last, though on top: a page hides from screen readers what is painted before it.
      verticalDirection: VerticalDirection.up,
      children: [
        Expanded(
          child: MediaQuery.removePadding(context: context, removeTop: bar != null, child: child),
        ),
        ?bar,
      ],
    );
  }

  void _back() => switch (_controller.screen) {
    // The question needs an answer of its own: a file is not refused by accident.
    _ when _controller.files.offer != null => null,
    AppScreen.qrList => _controller.backToConnect(),
    AppScreen.cameraDenied => _controller.openQrList(),
    AppScreen.scanner => _controller.cancelScan(),
    AppScreen.assistant when _controller.picking => _controller.closePicker(),
    AppScreen.assistant when _controller.settingsOpen => _controller.closeSettings(),
    AppScreen.assistant when _controller.offeringSpeech => _controller.closeSpeechOffer(),
    AppScreen.assistant => _controller.stay(),
    AppScreen.camera => _controller.closeCamera(),
    AppScreen.chats when _controller.deleting != null => _controller.keepChat(),
    AppScreen.chats when _controller.leaving != null => _controller.stay(),
    AppScreen.chats => _controller.closeChats(),
    AppScreen.connect || AppScreen.connecting => null,
  };

  Widget _screen() => switch (_controller.screen) {
    AppScreen.connect => ConnectScreen(controller: _controller, qrLogin: !widget.testBuild),
    AppScreen.qrList => QrListScreen(controller: _controller),
    AppScreen.cameraDenied => CameraDeniedScreen(controller: _controller),
    AppScreen.scanner => ScannerScreen(controller: _controller, cameraView: widget.cameraView),
    AppScreen.connecting => ConnectingScreen(controller: _controller),
    AppScreen.assistant => AssistantScreen(controller: _controller),
    AppScreen.chats => ChatsScreen(controller: _controller),
    AppScreen.camera => CameraScreen(controller: _controller),
  };
}
