// Builds the test build: an APK without the camera packages, so nothing for them is needed from Google's repository.
//
//   dart run tool/test_build/build.dart [--bridge fake|real]
//
// It works in a copy of the repository's files under build/test_build, so the normal build and its lock file stay as they
// are. The app's code is the same; what differs is in this folder, in android/app/src/testBuild and behind TEST_BUILD and
// -PtestBuild. Always a debug build. The result is build/dental-mobile-test.apk.
import 'dart:io';

const workDir = 'build/test_build';
const overridesFile = 'tool/test_build/pubspec_overrides.yaml';
const builtApk = '$workDir/build/app/outputs/flutter-apk/app-debug.apk';
const resultApk = 'build/dental-mobile-test.apk';

/// Kept between runs, for speed.
const caches = {'build', '.dart_tool', '.gradle'};

/// Gradle leaves no process behind.
const gradleOptions = '-Dorg.gradle.daemon=false -Dkotlin.compiler.execution.strategy=in-process';

Future<void> main(List<String> args) async {
  final bridge = switch (args) {
    [] => 'fake',
    ['--bridge', final kind] when kind == 'fake' || kind == 'real' => kind,
    _ => fail('Usage: dart run tool/test_build/build.dart [--bridge fake|real]'),
  };
  if (!File(overridesFile).existsSync()) fail('Run it in the root of the repository.');

  await copyRepository();
  // Offline: the packages are exactly those of the normal build, already on this computer.
  await flutter(['pub', 'get', '--offline']);
  checkVersions();
  await flutter([
    'build',
    'apk',
    '--debug',
    '--no-pub',
    '--dart-define=TEST_BUILD=true',
    '--dart-define=BRIDGE=$bridge',
    '--android-project-arg=testBuild=true',
  ]);
  File(builtApk).copySync(resultApk);
  stdout.writeln('Test build with the $bridge client: $resultApk');
}

/// Every file Git tracks or would track; ignored files, such as keys and local settings, stay out.
Future<void> copyRepository() async {
  final work = Directory(workDir);
  if (work.existsSync()) clear(work);
  final listed = await Process.run('git', ['ls-files', '--cached', '--others', '--exclude-standard', '-z']);
  if (listed.exitCode != 0) fail('git ls-files failed: ${listed.stderr}');
  for (final path in (listed.stdout as String).split('\x00').where((path) => path.isNotEmpty)) {
    final source = File(path);
    // Deleted, but still in Git's index.
    if (!source.existsSync()) continue;
    final target = File('$workDir/$path')..parent.createSync(recursive: true);
    source.copySync(target.path);
  }
  File(overridesFile).copySync('$workDir/pubspec_overrides.yaml');
}

void clear(Directory folder) {
  for (final entry in folder.listSync(followLinks: false)) {
    final name = entry.uri.pathSegments.lastWhere((part) => part.isNotEmpty);
    if (caches.contains(name)) continue;
    if (entry is Directory) {
      clear(entry);
      if (entry.listSync().isEmpty) entry.deleteSync();
    } else {
      entry.deleteSync();
    }
  }
}

/// The test build may leave packages out, never bring in another package or version.
void checkVersions() {
  final normal = lockedVersions('pubspec.lock');
  lockedVersions('$workDir/pubspec.lock').forEach((name, version) {
    if (normal[name] != version) fail('$name $version is not what pubspec.lock has: ${normal[name]}');
  });
}

Map<String, String> lockedVersions(String path) => {
  for (final match in RegExp(
    r'^  (\w+):\n(?:    .*\n)*?    version: "(.+)"',
    multiLine: true,
  ).allMatches(File(path).readAsStringSync().replaceAll('\r\n', '\n')))
    match.group(1)!: match.group(2)!,
};

Future<void> flutter(List<String> arguments) async {
  final process = await Process.start(
    'flutter',
    arguments,
    workingDirectory: workDir,
    environment: {if (!Platform.environment.containsKey('GRADLE_OPTS')) 'GRADLE_OPTS': gradleOptions},
    runInShell: true,
    mode: ProcessStartMode.inheritStdio,
  );
  final code = await process.exitCode;
  if (code != 0) fail('flutter ${arguments.first} failed ($code)');
}

Never fail(String message) {
  stderr.writeln(message);
  exit(1);
}
