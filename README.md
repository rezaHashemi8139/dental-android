# dental-android

«دندان هوشمند» on the phone: the clinic's smart assistant, over the clinic network, in the session a colleague has open
on a computer. Android 8.0 and later, Kotlin, Persian only.

Text chat with password or QR login. The link comes back by itself, also after the phone was locked, and the colleague reads and
deletes their own conversations on the computer. Photos, recordings and audio files go to the computer when its clinic takes them. Files of any
size go both ways («ارسال فایل»), apart from the assistant; the receiver chooses where to save them.

## Build

JDK 17 or later (Android Studio's `jbr` will do) and the Android SDK, named in `local.properties` (`sdk.dir=…`) or `ANDROID_HOME`.

```
gradlew :app:assembleDebug        # app/build/outputs/apk/debug/app-debug.apk, beside the real app
gradlew :app:testDebugUnitTest
node tool/build.js                # asks for the version: build/dental-android-<version>.apk
```

In VS Code: Ctrl+Shift+B, the task `build: android`, makes the release.

Every build for a phone is a release, with a version of its own. `tool/build.js` asks for its three numbers, as the desktop's build does;
Enter raises the last one by one, and a version that is not higher than the last build is refused. It is written to
`version.properties` when the build succeeds: commit that file. Without questions: `gradlew :app:assembleRelease -PappVersion=1.1.0`.

- **Settings,** as `-P<name>=...` or lines in `local.properties`: `serverUrl`, where the app looks for new versions of itself
  (`https://...`, or `http://192.168.1.10:8080` for a server on the local network; without it, it looks for none), and `serverKey`, the
  server's public key in base64. Without `serverKey` the app trusts the development server; a release with an https address refuses that.
- **Signing:** with the key in `.local/signing-key` (or the folder in `DENTAL_SIGNING_KEY_DIR`): `key.properties` with `storeFile`,
  `storePassword` and `keyAlias`, outside of Git. A phone takes an update only with the same key and the same id
  (`ir.dental.mobile.personal`): when the key is lost, nobody can be updated any more.
- **Debug on an emulator:** it finds no computers by itself, so name the test host below: `-PtypedAddress=10.0.2.2:47616`. Only such a build
  allows screenshots, and it believes the test host only (`DENTAL_PHONE_TEST_PORT=47616`).

## Updates

The app asks the dental server (`phone.json`, described in dental-server's README) when it opens, and once an hour while it is on screen.
A new version is offered once each time the app starts, and stays in the settings; a required one ends the session and stands in the
place of every screen until it is installed. After the colleague agreed, the app downloads the file, checks its SHA-256 and hands it to
Android's installer. Nothing of this is stored, so an old version goes on working where the server cannot be reached.

`-PserverUrl=http://10.0.2.2:<port>` tries it on an emulator.

## Against the desktop's real bridge

With `DENTAL_PHONE_TEST_CONTROL=<free port>` for both sides; without it these tests are skipped:

```
cargo test --lib phone_test_host -- --ignored --nocapture     # in dental-desktop/src-tauri: its bridge, invented people, loopback only
gradlew :app:testDebugUnitTest --tests "*.host.*"             # here, once the port answers; about 2 minutes
```

`CryptoTest` holds the connection to the desktop's own fixed vectors, and `AttackTest` plays the computers it must refuse.

## Texts and fonts

All texts come from the desktop's `fa.json`; `tool/l10n/phone_keys.fa.json` holds those not there yet. A key in both must have
the same text, or the tool stops. After a change:

```
node tool/l10n/sync_locale.js [dental-desktop/src/locales/fa.json]
```

`tool/fonts.js` makes the small font files; its first lines say how. The texts are in Vazirmatn (SIL Open Font License, `docs/Vazirmatn-OFL.txt`), the
icons are from Google's Material Icons (Apache License 2.0).

## Rules

- One thing is stored on the phone: the keys it asks computers for a QR code with, sealed by Android's keystore (`platform/SealedKeys.kt`,
  `link/KnownComputers.kt`; asked for by the client on 2026-12-25). Received files go where the colleague chooses. Nothing else: no password, names,
  preferences, saved state or logs with content.
- The app is small on purpose: plain Android views and two libraries, no AndroidX, Compose or coroutines. Every dependency needs the client's
  approval and an exact version.
- No Persian text in the code. The logo is never changed.
- The message field takes no autofill: anything else hands its text to the phone's autofill service.
- Update `distributionSha256Sum` together with the Gradle version.
- `FLAG_SECURE` is on for the whole app: screenshots are black.
- R8 takes out Kotlin's null checks (`app/proguard-rules.pro`): what comes from the network is checked by `link/Json.kt`, never by a cast.

## Layout

Under `app/src/main/kotlin/ir/dental/mobile`:

| Path | What |
|---|---|
| `AppController.kt` | The whole state; wipes it when a connection ends |
| `async/` | Work on the one main thread, in turns, and what runs beside it |
| `link/` | The connection: keys, certificates, frames, sessions, QR, files |
| `bridge/` | The interface to the computers (`docs/bridge-interface.md`), its models, and the client |
| `assistant/`, `files/` | The conversation built from the computer's events; files on their way |
| `platform/`, `media/` | What Android gives: network discovery, keystore, clock, files, photos, sound, the installer |
| `update/` | New versions of this app: asking the server, offering, requiring |
| `format/` | Texts and Jalali dates |
| `ui/` | `Ui.kt` turns functions into views and keeps those that stay; the rest are the screens |
