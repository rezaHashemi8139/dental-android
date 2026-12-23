/// What this build contains, fixed when it is built (`--dart-define`). `tool/test_build/build.dart` sets it.
abstract final class BuildConfig {
  /// The test build: no camera packages, so no QR login, and a bar that says so (README.md, "Test build").
  static const testBuild = bool.fromEnvironment('TEST_BUILD');

  /// Which bridge client runs: `fake` or `real` (`lib/bridge/create_bridge.dart`).
  static const bridge = String.fromEnvironment('BRIDGE', defaultValue: 'fake');
}
