# The bridge interface

`lib/bridge/bridge_client.dart` is the phone's only door to the clinic computers. The UI knows nothing else about them.
The real implementation will be Rust behind flutter_rust_bridge, speaking the desktop's wire protocol, version 1
(`dental-desktop` `src-tauri/src/phone_channel.rs` and `phone_bridge.rs`; the company's `dev-notes-phase-a.md`, section 8).
Every check that protects the colleague happens behind the interface: certificates, the signed username match, QR
fingerprints, the resume secret.

## Two kinds of streams

- `Session.events`: everything of one session and of no other, one listener, buffered until it listens. It ends with
  `SessionEnded`. If it fails or closes without that, the UI treats it as a lost link.
- `discovery` and `qrClosed`: what happens before a session.

## What the bridge does with each frame

| Computer sends | Bridge gives the UI |
|---|---|
| handshake `NO_ACCOUNT` from every computer | `Discovery(noAccount)`; no presence record at all: `noComputer` |
| handshake of another version, and no usable computer | `Discovery.otherVersion(side)`: `computerOlder`, `phoneOlder`, or `unclear` when both kinds answered or the phone cannot tell |
| `welcome` | A `Computer` for the QR list, only with `mobileAllowed` |
| `connected` | `Connected` / `QrConnected` with a `Session`; after a resume, `LinkChanged(reconnecting: false)` |
| `connected.canCreatePatients` | `NotFoundCard.mayCreatePatients` of every not-found card |
| `connected.conversation` after a resume | `ConversationReplaced`, then `LinkChanged` |
| `refused` (login) | `Refused` |
| login: the certificate has no username (FR-7 a) | `Refused(noSignedUsername)`, the password is not sent; the only message that offers QR |
| login: no usable computer, and one or more of another version (FR-7 b) | `Refused(otherVersion, otherVersion: side)` |
| login: usable computers, the account open on none, and one or more left out for their version | `Refused(notOpen, otherVersion: side)`; without such a computer the side is null |
| `refused` (resume) | `SessionEnded`: `mobile.ended.lost` linkLost, `mobile.errors.roleNotAllowed` roleRemoved (the role changed while the phone was away) |
| `refused` (QR request) | `busy`, or `unavailable` for not open, role not allowed and another version |
| `refused` while the code shows | `qrClosed`, unless `closeQr` or a scan closed the code already; as the answer to a scan: `QrRejected` |
| `assistant` | `AssistantUpdate`, only for the conversation on screen |
| `conversation` after `newConversation` | Nothing: the UI empties the screen when the call completes |
| `done` / `failed` | The call with that `request` completes / throws `BridgeFailure(key, params)`. More than 8 requests at once: `assistant.errors.busy`, and that one did not run |
| `connectivity` | `ComputerOfflineChanged` |
| `ended` | `SessionEnded`: `mobile.ended.locked` computerSessionEnded, `replaced` replaced, `lost` linkLost (also the app closed on the computer, AC-41), `mobile.errors.roleNotAllowed` roleRemoved |

Rules for the implementation:

- `ended` can be missing: the link just closes. Resume then, and the refusal gives the reason. Never report a closed link as
  an end before that.
- Send `ping` every 10 s and always keep reading: a phone more than 320 frames behind loses its link (it may resume).
- History is limited by the computer: at most 100 messages and about 960 KiB, the newest ones. Older ones are not asked for.
- Events of a turn come before its call completes.
- Quiet searches while a screen is open do not emit `searching`; only `searchAgain` does. Rows are never reordered.
- `Connected.history` is empty when `connected.conversation` is null; the bridge then sends `newConversation` before the
  first `send`.
- A `send` whose `sent` event never came throws, so the text stays in the box and can be sent again.
- Times are unix milliseconds, except `lastSyncedAt` in seconds (0: never synced, the epoch here). `dateChoice` options
  are `YYYY-MM-DD`.
- `disconnect(session)` may be called at any time, also when the link is down. For a session that is over or replaced it does
  nothing. The UI also calls it after an end it noticed itself, and when the app closes.
- `setVisible(false)` comes when the app goes to the background, `setVisible(true)` when it returns.

## Requirements for the real client ([SEC], SEC-019)

MC-1 to MC-4 shaped the interface. The implementation has to keep all of them.

| # | Requirement | Rule |
|---|---|---|
| MC-1 | Events belong to a session: each `Session` has its own stream, and a late event never reaches another one | RC-5 |
| MC-2 | `setVisible(false)`: stop searching. After 120 s hidden, end the session by itself: drop the secret, tell the computer, send `SessionEnded(linkLost)`. The UI's own wipe on return is a second barrier, not a replacement | RC-5, FR-19 |
| MC-3 | `Computer.id` stands for one verified certificate key. `requestQr` makes a new handshake and stops (`unavailable`) if the key differs | RC-2, RC-4 |
| MC-4 | Every error, a Rust panic included, becomes `BridgeFailure` with a locale key, never free text. The Rust side also ends the session when the Dart side is gone | RC-5, AC-48 |
| MC-5 | **Password.** Sent only after the full handshake, only if the certificate is unexpired and its username is not empty and equals the typed one (trimmed, ASCII case only); with two, the later signed `issued_at`. Otherwise nothing is sent. Checked in one function just before sending | RC-1 |
| MC-6 | **Handshake** as in section 8.3 of the protocol, all checks, fail closed: signature with the domain prefix, 32-byte key, expiry, all-zero result. `welcome` must open before the computer is listed or used | RC-2 |
| MC-7 | **Names** come from the certificate, not from mDNS and not from `connected.fullName`. The server key is fixed at build time; a release build cannot contain the development key | RC-2 |
| MC-8 | **QR.** Length and format checked first; the fingerprint compared with the certificate of the asked link; if it differs, nothing is sent. Only the secret is sent, once. `closeQr` closes the link | RC-4 |
| MC-9 | **Resume.** The secret never reaches Dart. Same `public_key` required, new handshake, secret replaced each time. The 120 s use CLOCK_BOOTTIME: Rust's `Instant` stops while the phone sleeps | RC-5 |
| MC-10 | **After `disconnect` or an end**, no event, reconnect or answer of that session follows, and its keys and secret are erased. A new login first ends the old session | RC-5 |
| MC-11 | **Memory and logs.** Password, keys and secrets are zeroized in Rust. No content, name, username or code in any log or panic text; flutter_rust_bridge's default log setup is off in release | RC-7, AC-49 |
| MC-12 | **Network.** Connect only to private or link-local addresses from mDNS; limit records and parallel handshakes; frame limit 1 MiB; strict parsing; time limits everywhere. Nothing else is contacted | RC-8, AC-68 |
| MC-13 | **Manifest.** Add INTERNET (today only debug and profile builds have it, for Flutter's tools) and only what discovery needs, each explained; set `usesCleartextTraffic="false"`. [SEC] checks the merged manifest of the full release build | RC-8 |

Tests to deliver with it:

- a certificate for another username, without a username, expired, wrongly signed, and copied without its key (AC-7, AC-62,
  AC-63);
- a foreign QR code (AC-64); a changed key on resume, and a reused secret (AC-65);
- a late event after a new login; 3 minutes in the background with the phone asleep;
- a resume refused for the role, and one refused after a link that closed without `ended`;
- the fake client moved to `test/`.

## The fake client

`FakeBridgeClient` opens no connection. While it is in use a purple bar on every screen says so (`lib/demo/`), and its
button lists the states that can be played on that screen. Everyone in it is invented. Log in as `n.tavakoli` with any
password except `wrong`. It refuses to run in a release build. It follows the rules above where the UI can see them: a
stream per session, 2 minutes in the background, 8 requests at once, at most 100 messages of history.

To plug in the real bridge: implement `BridgeClient` and create it in the `real` line of `lib/bridge/create_bridge.dart`.
`--dart-define=BRIDGE=real` then runs it, in the test build `--bridge real`. When it works, make `real` the default in
`lib/build_config.dart`, move the fake client to `test/` (the widget tests use it), and delete `lib/demo/`, its bar in
`lib/app.dart` and the `mobile.demo.*` keys.

For the test build with the real client:

- The bar "test build, invented data only" takes the place of the demo bar by itself, and INTERNET is already in its manifest.
- The script copies only files Git does not ignore: a git-ignored link to shared Rust code has to be added to it.
- Every new plugin must build without Google's repository. Check the Android plugin version its Gradle file asks for: only
  8.12.1, 8.13.1, 9.1.1 and 9.3.1 are cached on the development computer.
