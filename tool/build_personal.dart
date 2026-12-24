// The client's own signed build, for his phone and the local server on his computer, whose key is the development
// one (SEC-060). Never published, and nothing that is published may be signed with its key.
//
//   dart run tool/build_personal.dart --signing-key <folder>     build/dental-mobile-personal-release-arm64.apk
//
// <folder>/key.properties: storeFile, storePassword, keyAlias. The folder stays outside every repository, and nothing of it
// is printed. android/app/build.gradle.kts checks what goes in.
import 'dart:io';

const result = 'build/dental-mobile-personal-release-arm64.apk';

/// Gradle leaves no process behind.
const gradleOptions = '-Dorg.gradle.daemon=false -Dkotlin.compiler.execution.strategy=in-process';

Future<void> main(List<String> args) async {
  if (args case ['--signing-key', final folder]) {
    if (!File('tool/build_personal.dart').existsSync()) fail('Run it in the root of the repository.');
    if (!File('$folder/key.properties').existsSync()) fail('No key.properties in the folder of the signing key.');
    // All of it new: an earlier file would leave its libraries as holes in this one.
    remove('build/app');
    if (File(result).existsSync()) File(result).deleteSync();
    try {
      await run('dart', ['run', 'tool/build_rust.dart', '--personal']);
      await run(
        'flutter',
        [
          'build',
          'apk',
          '--release',
          '--target-platform=android-arm64',
          '--dart-define=BRIDGE=real',
          '--android-project-arg=personalBuild=true',
        ],
        {
          'DENTAL_PERSONAL_KEY_DIR': Directory(folder).absolute.path,
          if (!Platform.environment.containsKey('GRADLE_OPTS')) 'GRADLE_OPTS': gradleOptions,
        },
      );
    } finally {
      // It does not stay where another build would pack it.
      remove('android/app/src/main/jniLibs');
    }
    final apk = File('build/app/outputs/flutter-apk/app-release.apk').renameSync(result);
    stdout.writeln('$result: ${apk.lengthSync()} bytes');
  } else {
    fail('Usage: dart run tool/build_personal.dart --signing-key <folder>');
  }
}

void remove(String folder) {
  if (Directory(folder).existsSync()) Directory(folder).deleteSync(recursive: true);
}

Future<void> run(String program, List<String> arguments, [Map<String, String> environment = const {}]) async {
  final process = await Process.start(
    program,
    arguments,
    environment: environment,
    runInShell: true,
    mode: ProcessStartMode.inheritStdio,
  );
  final code = await process.exitCode;
  if (code != 0) throw ProcessException(program, arguments, 'failed', code);
}

Never fail(String message) {
  stderr.writeln(message);
  exit(1);
}
