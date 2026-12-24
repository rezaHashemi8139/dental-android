import 'package:flutter/foundation.dart' show kDebugMode;
import 'package:material_ui/material_ui.dart';

import 'app.dart';
import 'app_controller.dart';
import 'bridge/computer_finder.dart';
import 'bridge/lan_bridge_client.dart';

/// The emulator test only (SEC-022, E-1): an emulator gets no presence records, so the computer's address is fixed at
/// build time. Everything after that is the app's own code. main.dart never imports this file, and only a debug build
/// without the trial's or the personal build's key compiles:
///
///     flutter run -t lib/main_typed_address.dart --dart-define=TYPED_ADDRESS=10.0.2.2:47616
void main() {
  if (_allowed != 1) throw StateError('for the emulator test only');
  WidgetsFlutterBinding.ensureInitialized();
  final bridge = LanBridgeClient(finder: const _TypedAddress());
  runApp(DentalApp(controller: AppController(bridge), testBuild: true));
}

/// Divides by zero, which does not compile, in any other build.
const _allowed =
    1 ~/ (kDebugMode && !bool.fromEnvironment('TRIAL_BUILD') && !bool.fromEnvironment('PERSONAL_BUILD') ? 1 : 0);

class _TypedAddress implements ComputerFinder {
  const _TypedAddress();

  @override
  List<String> get addresses => const [String.fromEnvironment('TYPED_ADDRESS')];

  @override
  Future<void> start(void Function() changed) async => changed();

  @override
  Future<void> stop() async {}
}
