// Builds an APK without the camera packages, so nothing for them is needed from Google's repository.
//
//   dart run tool/test_build/build.dart [--bridge fake|real]
//   dart run tool/test_build/build.dart --trial <key file> --signing-key <folder>
//
// The first is the debug build for development. The second is the trial build for one phone: release mode, arm64 only, the
// real client only. It builds the Rust client with the trial server's public key (<key file>) and signs with the trial key
// (<folder>/key.properties: storeFile, storePassword, keyAlias). That folder stays outside every repository, and nothing of it
// is printed. For --bridge real, run tool/build_rust.dart first.
//
// It works in a copy of the repository's files under build/test_build, so the normal build and its lock file stay as they
// are. The app's code is the same; what differs is in this folder, in android/app/src/testBuild and behind TEST_BUILD and
// -PtestBuild. The result is build/dental-mobile-test.apk or build/dental-mobile-trial.apk.
import 'dart:io';

const workDir = 'build/test_build';
const overridesFile = 'tool/test_build/pubspec_overrides.yaml';

/// Where tool/build_rust.dart puts the Rust client. Git ignores it.
const jniLibs = 'android/app/src/main/jniLibs';
const outputs = '$workDir/build/app/outputs/flutter-apk';
const trialApk = 'build/dental-mobile-trial.apk';

/// The packages overridesFile replaces.
const standIns = {'camera', 'flutter_zxing', 'permission_handler'};

/// Kept between runs, for speed.
const caches = {'build', '.dart_tool', '.gradle'};

/// Gradle leaves no process behind.
const gradleOptions = '-Dorg.gradle.daemon=false -Dkotlin.compiler.execution.strategy=in-process';

Future<void> main(List<String> args) async {
  final Build build = switch (args) {
    [] => debugBuild('fake'),
    ['--bridge', final kind] when kind == 'fake' || kind == 'real' => debugBuild(kind),
    ['--trial', final keyFile, '--signing-key', final folder] => await trialBuild(keyFile, folder),
    _ => fail('Usage: build.dart [--bridge fake|real] | --trial <key file> --signing-key <folder>'),
  };
  if (!File(overridesFile).existsSync()) fail('Run it in the root of the repository.');

  await copyRepository();
  copyRustClient(build);
  // Offline: the packages are exactly those of the normal build, already on this computer.
  await run('flutter', ['pub', 'get', '--offline'], folder: workDir);
  checkPackages();
  await run(
    'flutter',
    ['build', 'apk', '--no-pub', '--dart-define=TEST_BUILD=true', ...build.arguments],
    folder: workDir,
    environment: build.environment,
  );
  final apk = File('$outputs/${build.output}').copySync(build.result);
  stdout.writeln('${build.result}: ${(apk.lengthSync() / (1024 * 1024)).toStringAsFixed(1)} MB');
}

typedef Build = ({List<String> arguments, Map<String, String> environment, String output, String result});

Build debugBuild(String bridge) => (
  arguments: ['--debug', '--dart-define=BRIDGE=$bridge', '--android-project-arg=testBuild=debug'],
  environment: const {},
  output: 'app-debug.apk',
  result: 'build/dental-mobile-test.apk',
);

/// app/build.gradle.kts checks both inputs, and that no other build gets the server key.
Future<Build> trialBuild(String keyFile, String signingFolder) async {
  await run('dart', ['run', 'tool/build_rust.dart', '--trial', keyFile]);
  return (
    arguments: [
      '--release',
      '--target-platform=android-arm64',
      '--dart-define=BRIDGE=real',
      '--android-project-arg=testBuild=trial',
    ],
    environment: {
      'DENTAL_TRIAL_PUBLIC_KEY': File(keyFile).readAsStringSync().trim(),
      'DENTAL_TRIAL_KEY_DIR': Directory(signingFolder).absolute.path,
    },
    output: 'app-release.apk',
    result: trialApk,
  );
}

/// A library with the trial server's key does not stay where the normal build would pack it.
void copyRustClient(Build build) {
  final source = Directory(jniLibs);
  if (!source.existsSync()) return;
  for (final file in source.listSync(recursive: true).whereType<File>()) {
    final path = file.path.replaceAll(r'\', '/');
    file.copySync((File('$workDir/$path')..parent.createSync(recursive: true)).path);
  }
  if (build.result == trialApk) source.deleteSync(recursive: true);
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

/// These builds may leave packages out, never bring in another package, version or content (sha256).
void checkPackages() {
  final normal = lockedPackages('pubspec.lock');
  lockedPackages('$workDir/pubspec.lock').forEach((name, package) {
    if (standIns.contains(name)) {
      if (!package.contains('path: "tool/test_build/stubs/$name"')) fail('$name is not the stand-in');
    } else if (normal[name] != package) {
      fail('$name is not what pubspec.lock has:\n$package');
    }
  });
}

/// Each package's entry: version, source and sha256. How it is depended on (direct, transitive) may differ.
Map<String, String> lockedPackages(String path) => {
  for (final match in RegExp(
    r'^  (\w+):\n((?:    .*\n)+)',
    multiLine: true,
  ).allMatches(File(path).readAsStringSync().replaceAll('\r\n', '\n')))
    match.group(1)!: match.group(2)!.replaceFirst(RegExp(r'    dependency: .*\n'), ''),
};

Future<void> run(
  String program,
  List<String> arguments, {
  String folder = '.',
  Map<String, String> environment = const {},
}) async {
  final process = await Process.start(
    program,
    arguments,
    workingDirectory: folder,
    environment: {if (!Platform.environment.containsKey('GRADLE_OPTS')) 'GRADLE_OPTS': gradleOptions, ...environment},
    runInShell: true,
    mode: ProcessStartMode.inheritStdio,
  );
  final code = await process.exitCode;
  if (code != 0) fail('$program ${arguments.first} failed ($code)');
}

Never fail(String message) {
  stderr.writeln(message);
  exit(1);
}
