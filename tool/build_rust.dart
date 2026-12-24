// Builds the Rust client (rust/) for Android and puts it where Gradle packs it, android/app/src/main/jniLibs:
//
//   dart run tool/build_rust.dart --release            the release: needs DENTAL_SIGNING_PUBLIC_KEY
//   dart run tool/build_rust.dart --trial <key file>   the trial build, with the trial server's public key
//   dart run tool/build_rust.dart --personal           the client's own build (tool/build_personal.dart runs it)
//   dart run tool/build_rust.dart --emulator           the emulator test: typed address, debug assertions, x86_64
//
// Everything of an earlier build is removed first, so no app is packed with another build's library. It
// needs the NDK of android/app/build.gradle.kts and Rust's Android targets; it installs nothing.
import 'dart:convert';
import 'dart:io';

const jniLibs = 'android/app/src/main/jniLibs';
const ndkVersion = '28.2.13676358';

/// Android 8.0, as `minSdk` in android/app/build.gradle.kts.
const minSdk = 26;

const trialKey = 'DENTAL_TRIAL_PUBLIC_KEY';
const signingKey = 'DENTAL_SIGNING_PUBLIC_KEY';

Future<void> main(List<String> args) async {
  if (!File('rust/Cargo.toml').existsSync()) fail('Run it in the root of the repository.');
  final keys = <String, String>{};
  switch (args) {
    case ['--release']:
      await build('arm64-v8a', 'aarch64-linux-android', ['--release'], keys);
    case ['--trial', final file]:
      // The key never comes from the environment here, so a forgotten variable cannot choose it.
      if (Platform.environment.containsKey(signingKey)) {
        fail('Unset $signingKey: the trial build takes only its own key.');
      }
      keys[trialKey] = File(file).readAsStringSync().trim();
      await build('arm64-v8a', 'aarch64-linux-android', ['--release', '--features', 'trial'], keys);
    case ['--personal']:
      await build('arm64-v8a', 'aarch64-linux-android', ['--release', '--features', 'personal'], keys);
    case ['--emulator']:
      await build('x86_64', 'x86_64-linux-android', ['--features', 'typed-address'], keys);
    default:
      fail('Usage: dart run tool/build_rust.dart --release | --trial <key file> | --personal | --emulator');
  }
}

Future<void> build(String abi, String target, List<String> options, Map<String, String> keys) async {
  final libraries = Directory(jniLibs);
  if (libraries.existsSync()) libraries.deleteSync(recursive: true);

  final sdk = Platform.environment['ANDROID_HOME'] ?? '${Platform.environment['LOCALAPPDATA']}/Android/Sdk';
  final tools = '$sdk/ndk/$ndkVersion/toolchains/llvm/prebuilt/windows-x86_64/bin';
  final clang = '$tools/$target$minSdk-clang.cmd';
  final name = target.replaceAll('-', '_');
  // Panic messages name source files: without the folders of this computer, which hold the account's name.
  final home = Platform.environment['USERPROFILE']!;
  final sources = Directory.current.parent.path;
  final process = await Process.start(
    'cargo',
    ['rustc', '--lib', '--crate-type', 'cdylib', '--locked', '--offline', '--target', target, ...options],
    workingDirectory: 'rust',
    environment: {
      'CARGO_TARGET_${name.toUpperCase()}_LINKER': clang,
      // flutter_rust_bridge brings a little C (dart-sys).
      'CC_$name': clang,
      'AR_$name': '$tools/llvm-ar.exe',
      'CARGO_ENCODED_RUSTFLAGS': ['--remap-path-prefix=$home=/home', '--remap-path-prefix=$sources=/src'].join('\x1f'),
      ...keys,
    },
    mode: ProcessStartMode.inheritStdio,
  );
  final code = await process.exitCode;
  if (code != 0) fail('cargo failed ($code)');

  final built = File('rust/target/$target/${options.contains('--release') ? 'release' : 'debug'}/libdental_phone.so');
  final text = latin1.decode(built.readAsBytesSync());
  for (final folder in [home, sources]) {
    if (text.contains(folder) || text.contains(folder.replaceAll(r'\', '/'))) {
      fail('The library names a folder of this computer');
    }
  }
  final packed = File('$jniLibs/$abi/libdental_phone.so')..parent.createSync(recursive: true);
  built.copySync(packed.path);
  stdout.writeln('${packed.path}: ${packed.lengthSync()} bytes');
}

Never fail(String message) {
  stderr.writeln(message);
  exit(1);
}
