# dental_mobile

«دندان هوشمند» on the phone: the clinic's smart assistant, over the clinic network, in the session a colleague has open
on a computer. Flutter, Android only in v1, Persian only.

**State:** text chat over the real connection, with password or QR login. The link comes back by itself, also
after the phone was locked, and the colleague reads and deletes their own conversations on the computer. Photos, recordings and audio files go to the
computer when its clinic takes them. Files of any size go both ways («ارسال فایل»), apart from the assistant; the receiver chooses where to save them,
the only thing the app ever stores. The pickers and the file screens were not yet tried on a real phone. A build has the fake client unless it names the real one (`--dart-define=BRIDGE=real`); see `docs/bridge-interface.md`.

## Run and check

```
flutter pub get
flutter analyze
flutter test
flutter build apk --debug      # build/app/outputs/flutter-apk/app-debug.apk
adb install -r build/app/outputs/flutter-apk/app-debug.apk
```

A release build is unsigned and cannot be installed until the real key exists; it never falls back to the debug key. It also
refuses to start with the fake bridge.

The real client is Dart (`lib/bridge/link/`), so a build needs nothing but this repository. It speaks the desktop's phone protocol,
version 4; `test/link/crypto_test.dart` holds it to the desktop's own fixed vectors. A release also names the server's public key,
`--dart-define=DENTAL_SIGNING_PUBLIC_KEY=<base64>`; `lib/bridge/link/server_key.dart` does not compile without the right one.

The first build downloads Android libraries from Google's Maven repository (dl.google.com). `flutter test` compiles the QR
reader for this computer, which needs Visual Studio's C++ tools on Windows.

## The personal build

```
dart run tool/build_personal.dart --signing-key <folder>      # build/dental-mobile-personal-release-arm64.apk
```

In VS Code: Ctrl+Shift+B, the task `build: android`, with the key folder `.local/signing-key`.

The client's own signed build for his phone and the local server on his computer (SEC-060): release mode, arm64, the real client, its
own id (`ir.dental.mobile.personal`). It is the only release that trusts the development server's key, and the only build signed with that
folder's key (`key.properties` as for the trial, outside every repository). Never publish it, and never sign a published app
with its key. Gradle stops when the app's compiled code does not have the key of its build.

## Against the desktop's real bridge

With `DENTAL_PHONE_TEST_CONTROL=<free port>` for both sides; without it these tests are skipped:

```
cargo test --lib phone_test_host -- --ignored --nocapture          # in dental-desktop/src-tauri: its bridge, invented people, loopback only
flutter test test/end_to_end                                       # here, once the port answers; about 2 minutes
```

## Builds without the camera

```
dart run tool/test_build/build.dart [--bridge fake|real]                          # build/dental-mobile-test.apk, debug
dart run tool/test_build/build.dart --trial <key file> --signing-key <folder>     # build/dental-mobile-trial.apk
```

APKs without the camera packages, while Google's repository cannot be reached. Password login only, no QR button, their own name
(«دندان آزمایشی») and id, a bar on every screen. Built from the same code in a copy under `build/test_build`; the normal
build does not change. Android 8.0 and later.

- **Debug**, for development: every processor type, about 150 MB.
- **Trial**, for one phone: release mode, arm64 only, about 18 MB, the real client only. `<key file>` holds the trial server's
  public key, which the script builds in. `<folder>` holds the trial signing key: `key.properties` with
  `storeFile`, `storePassword` and `keyAlias`, outside every repository.

| Where | What differs |
|---|---|
| `tool/test_build/` | The build script, and empty stand-ins for `flutter_zxing` and `permission_handler` |
| `android/app/src/testBuild/`, `-PtestBuild` | Name, id, no camera permission, the trial's signature |
| `lib/build_config.dart` | `TEST_BUILD`: no QR on the connect screen, the bar |

The build stops when: a package differs from `pubspec.lock` in version or content; `DENTAL_TRIAL_PUBLIC_KEY` is defined for any
other build; the trial has no valid key, no bar or the fake client.

## Texts

All texts come from the desktop's `fa.json`; `tool/l10n/phone_keys.fa.json` holds those not there yet. A
key in both must have the same text, or the tool stops. After a change:

```
dart run tool/l10n/sync_locale.dart --desktop <dental-desktop>/src/locales/fa.json
flutter gen-l10n
```

## Rules

- One thing is stored on the phone: the keys it asks computers for a QR code with, sealed by Android's keystore (`PhoneKeys.kt`,
  `lib/bridge/link/known_computers.dart`; asked for by the client on 2026-12-25). Nothing else: no password, names, preferences, state
  restoration or logs with content.
- Every dependency needs the client's approval and an exact version.
- No Persian text in Dart strings. The logo files are never changed.
- The message field has `autofillHints: null`: any other value hands its text to the phone's autofill service.
- Update `distributionSha256Sum` together with the Gradle version. A wrong value stops the build, with an unclear
  `FileNotFoundException`.
- `FLAG_SECURE` is on for the whole app: screenshots are black.

## Layout

| Path | What |
|---|---|
| `lib/app_controller.dart` | The whole state; wipes it when a connection ends |
| `lib/assistant/` | The conversation built from the computer's events |
| `lib/bridge/` | The interface to the computers, its models, the real client and the fake one |
| `lib/bridge/link/` | The connection: keys, certificates, frames, sessions, QR |
| `lib/screens/`, `lib/widgets/` | The screens, the cards and the message box |
| `lib/format/` | Jalali dates |
| `lib/build_config.dart`, `lib/bridge/create_bridge.dart` | What a build contains; the choice of the bridge client |
| `lib/files/` | Files between the phone and the computer: names, and the ones on their way |
| `lib/platform/` | The sleep-proof clock, the camera permission, photos and sound, picking and saving files |
| `android/.../PhoneFiles.kt` | Reads a picked file and writes to a chosen place, in pieces |
| `android/.../media/` | Picks, records, converts and plays in memory; its limits are checked by `gradle -p android :app:checkMedia`, the rest needs a phone |
