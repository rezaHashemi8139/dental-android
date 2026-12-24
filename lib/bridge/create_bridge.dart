import 'dart:ui';

import '../build_config.dart';
import '../demo/demo_people.dart';
import '../l10n/generated/app_localizations.dart';
import 'bridge_client.dart';
import 'fake_bridge_client.dart';
import 'rust_bridge_client.dart';

/// The only place that chooses between the fake and the real client. `fake` is still the default in [BuildConfig], for
/// development; a signed release must name `real` (android/app/build.gradle.kts). An unknown name stops the app: it never falls back to the fake one.
BridgeClient createBridge([String kind = BuildConfig.bridge]) => switch (kind) {
  // Connects to no computer, and a bar on every screen says so.
  'fake' => FakeBridgeClient(people: demoPeople(lookupAppLocalizations(const Locale('fa')))),
  'real' => RustBridgeClient(),
  _ => throw ArgumentError.value(kind, 'BRIDGE'),
};
