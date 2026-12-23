# dental_mobile

«دندان هوشمند» on the phone: the clinic's smart assistant, over the clinic network, in the session a colleague has open
on a computer. Flutter, Android only in v1, Persian only.

**State: UI shell with a fake bridge.** It connects to no computer yet; see `docs/bridge-interface.md`.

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

The first build downloads Android libraries from Google's Maven repository (dl.google.com). `flutter test` compiles the QR
reader for this computer, which needs Visual Studio's C++ tools on Windows.

## Test build

```
dart run tool/test_build/build.dart [--bridge fake|real]     # build/dental-mobile-test.apk
```

An APK without the camera packages, for trying the app while Google's repository cannot be reached. Password login only, no QR
button, its own name («دندان آزمایشی») and id, a bar on every screen, always a debug build. It is built from the same code in
a copy under `build/test_build`; the normal build does not change. Android 8.0 and later.

| Where | What differs |
|---|---|
| `tool/test_build/` | The build script, and empty stand-ins for `flutter_zxing` and `permission_handler` |
| `android/app/src/testBuild/`, `-PtestBuild` | Name, id, no camera permission, no release build |
| `lib/build_config.dart` | `TEST_BUILD`: no QR on the connect screen, the bar |

## Texts

All texts come from the desktop's `fa.json`; `tool/l10n/phone_keys.fa.json` holds those not there yet. A
key in both must have the same text, or the tool stops. After a change:

```
dart run tool/l10n/sync_locale.dart --desktop <dental-desktop>/src/locales/fa.json
flutter gen-l10n
```

## Rules

- Nothing is stored on the phone: no files, preferences, state restoration or logs with content.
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
| `lib/bridge/` | The interface to the computers, its models and the fake client |
| `lib/screens/`, `lib/widgets/` | The screens, the cards and the message box |
| `lib/format/` | Jalali dates |
| `lib/build_config.dart`, `lib/bridge/create_bridge.dart` | What a build contains; the choice of the bridge client |
| `lib/platform/` | The sleep-proof clock and the camera permission |
