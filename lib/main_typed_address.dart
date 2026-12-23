import 'package:material_ui/material_ui.dart';

import 'app.dart';
import 'app_controller.dart';
import 'bridge/computer_finder.dart';
import 'bridge/rust/api.dart';
import 'bridge/rust/frb_generated.dart';
import 'bridge/rust_bridge_client.dart';

/// The emulator test only (SEC-022, E-1): an emulator gets no presence records, so the computer's address is fixed at
/// build time. Everything after that is the app's own code. main.dart never imports this file, and the library must
/// be the one of `tool/build_rust.dart --emulator`, which no release can contain.
Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  await RustLib.init();
  prepare();
  if (!typedAddressAllowed()) throw StateError('Not the library of the emulator test');
  final bridge = RustBridgeClient(finder: const _TypedAddress(), load: () async {});
  runApp(DentalApp(controller: AppController(bridge), testBuild: true));
}

class _TypedAddress implements ComputerFinder {
  const _TypedAddress();

  @override
  List<String> get addresses => const [String.fromEnvironment('TYPED_ADDRESS')];

  @override
  Future<void> start(void Function() changed) async => changed();

  @override
  Future<void> stop() async {}
}
