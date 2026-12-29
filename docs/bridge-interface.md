# The bridge interface

`lib/bridge/bridge_client.dart` is the phone's only door to the clinic computers. The UI knows nothing else about them.
The real implementation is `LanBridgeClient` on `lib/bridge/link/`, all Dart, speaking the desktop's wire protocol, version 4
(`dental-desktop` `src-tauri/src/phone_channel.rs` and `phone_bridge.rs`; the company's `dev-notes-phase-a.md`, section 8).
Every check that protects the colleague happens behind the interface: certificates, the signed username match, QR
fingerprints, the resume secret, the phone's keys.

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
| `connected.phoneKey` (after a password login) | Kept by the bridge; `Computer.known` from then on |
| `connected.canCreatePatients` | `NotFoundCard.mayCreatePatients` of every not-found card |
| `connected.conversation` after a resume | `ConversationOpened`, then `LinkChanged`; absent when the phone still holds it and gets only what it missed |
| `refused` (login) | `Refused` |
| login: the certificate has no username (FR-7 a) | `Refused(noSignedUsername)`, the password is not sent; the only message that offers QR |
| login: no usable computer, and one or more of another version (FR-7 b) | `Refused(otherVersion, otherVersion: side)` |
| login: usable computers, the account open on none, and one or more left out for their version | `Refused(notOpen, otherVersion: side)`; without such a computer the side is null |
| `refused` (resume) | `SessionEnded`: `mobile.ended.lost` linkLost, `mobile.errors.roleNotAllowed` roleRemoved (the role changed while the phone was away) |
| `refused` (QR request) | `loginFirst` for `mobile.errors.phoneUnknown`: the key is deleted; `busy`; or `unavailable` for not open, role not allowed and another version |
| `refused` while the code shows | `qrClosed`, unless `closeQr` or a scan closed the code already; as the answer to a scan: `QrRejected` |
| `assistant` | `AssistantUpdate`, only for the conversation on screen |
| `conversation` | `ConversationOpened`, before the call that asked for it completes; also unasked, when the one on the phone was busy on the computer, ended there or was deleted |
| `conversations` / `messages`, then `done` | The page that `conversations` / `messagesBefore` completes with |
| `suggestions`, once or twice, then `done` | `onRead` of `suggestions`. Asked only of a computer whose `connected` has `suggestions: true`, so version 4 needs no other number |
| `done` / `failed` | The call with that `request` completes / throws `BridgeFailure(key, params)`. More than 8 requests at once: `assistant.errors.busy`, and that one did not run |
| `connected`, `connectivity`: `photos`, `voice` | `Session.media`, `MediaAccessChanged`: how many photos a message may have (0: none), and whether recordings and audio files are taken |
| `connected`, `connectivity`: `speechModel` | `MediaAccess.speech`: `installed`, `offer` (`version`, `size` in bytes) and `downloading` in percent. Missing on an older computer, which must not get `installSpeechModel`: it closes the link on a frame it does not know. So version 4 needs no other number. Progress comes without `seq`, start and end with one |
| `done` / `failed` of `installSpeechModel` | `installSpeechModel` completes / throws. The request stays open for the whole download, also over a dropped link; `voice: true` comes before its `done` |
| `connectivity` | `ComputerOfflineChanged` |
| `received` | `onProgress` of the `sendTurn` or `transcribe` whose photo or sound is on its way |
| `fileAccepted`, then `received` | `onAccepted`, then `onProgress` of `sendFile`; its `done` or `failed` ends it |
| `fileOffer`, `connected.fileOffer` / `fileWithdrawn` | `FileOffered` / `FileOfferEnded`, or the failure of the running `takeFile` |
| a piece (no JSON) | Bytes of the file being taken, for its `FileWriter` |
| `transcript`, then `done` | The text that `transcribe` completes with |
| `chooser.asks` | `ChooserCard.asks`: `whichPatient` (also when it is missing), `meantPatient`, `meantDoctor` (the row's `patient` is a doctor, with a name alone). A pick that books nothing gets no card: `ChatState` marks the chooser answered once the turn goes on |
| A card or event this app does not know | `UnknownCard`, `UnknownEvent`; the connection goes on (FR-38). Only for what has no button: a new button needs a new bridge version |
| `ended` | `SessionEnded`: `mobile.ended.locked` computerSessionEnded, `byComputer` byComputer, `replaced` replaced, `lost` linkLost (also the app closed on the computer, AC-41), `mobile.errors.roleNotAllowed` roleRemoved |

Rules for the implementation:

- `ended` can be missing: the link just closes. Resume then, and the refusal gives the reason. Never report a closed link as
  an end before that.
- Send `ping` every 10 s and always keep reading: a phone more than 320 frames behind loses its link (it may resume).
- A conversation comes with its newest messages, as many as fit one frame (1 MiB). Earlier ones are read in parts of at most 256 KiB.
- The session has no time limit while the phone is away (D-136): it ends when the computer locks, another phone logs in, the
  permission goes, or either side disconnects. The bridge reconnects by itself while the app is on screen and for 120 s after.
- A `deleteConversation` whose link breaks fails, although the computer may have deleted it: the UI says it does not know and reads
  the list again. It is never sent twice.
- A request that never reached the computer fails with `mobile.errors.notArrived`: nothing was done.
- Each photo or sound goes ahead of its message or `transcribe` as an `attach`, in frames of at most 256 KiB, not as JSON: `0x00`, the request's number (8 bytes, big-endian),
  the bytes. At most two are ahead of the computer's `received`. One at a time; `send` (`photos`) and `transcribe` (`attachment`) then
  name them by their request numbers. An attachment ends with its link and is never sent again by itself: the message fails with
  `mobile.errors.notArrived`. `dropAttachments` makes room on the computer after «توقف» or a failure.
- **Files** (`file_transfer.dart`; the flow is in the desktop's crate, `phone-protocol/src/files.rs`): one in each direction, of any size, never whole in
  memory. The receiver first chooses where to save it. Pieces have the form of a photo's, with the request's number to the computer and the offer's
  number to the phone, at most two ahead of what the receiver has **written**. A file on its way ends with its link, the unfinished one is deleted, and nothing is
  sent again by itself. Android cuts the app's network a few seconds after its file screen covers it, so an offer without an answer outlives the link
  (`connected.fileOffer` names it again), and a file or place chosen meanwhile waits up to 20 seconds for the next link. While one is on its way, the link stays open in the background too. Programs and scripts are refused by both sides, with the same
  list (`lib/files/file_names.dart`). Files never reach the assistant.
- **The phone's key.** A computer shows a QR code only to a phone that logged in there with the password before. `login` carries the phone's model
  (`device`) and the key it already has (`key`, or null), which the new one replaces; `connected.phoneKey` is the new one, 32 bytes in hex; `qrRequest`
  carries it (`key`). The computer keeps only its hash. The phone finds a key by the clinic, installation and user of the signed certificate
  (`PeerCertificate.account`), as the certificate's own key changes with every login, so no other computer ever gets it. A phone without a
  key asks for nothing: `requestQr` answers `loginFirst`. «قطع اتصال» leaves the key alone.
- **Which phone it is.** `login` and `qrRequest` carry `phone`: `id` (SHA-256 of Android's own id for this app, in hex, or null), `name` (from Android's
  settings, or "") and `model`. The id needs no permission, and nothing is stored for it. It stays when the app is installed again, and changes with a factory
  reset, another Android user or another signing key, so each kind of build has its own. It proves nothing: only the key opens a QR code. Once the computer has an id with a key, that key counts only with the same id, and a login with the same id replaces the key of before.
- **Suggestions** in an empty conversation come from the computer, within the colleague's permissions. The first ones it finds in its local
  database: a kind and names, of which the phone writes the sentence (`mobile.suggest.*`). Some seconds later the assistant's own sentences may come
  (`text`) in place of them, unless a finger is on the list or something is typed. The phone sends no names for it. It asks anew for each empty conversation, and drops them with it.
  Without any it shows general sentences that name nobody.
- Events of a turn come before its call completes.
- Quiet searches while a screen is open do not emit `searching`; only `searchAgain` does. Rows are never reordered.
- `Session.conversation` is null for an empty new one; the bridge then sends `newConversation` before the first `send`.
- A `send` whose `sent` event never came throws, so the text stays in the box and can be sent again.
- Times are unix milliseconds, except `lastSyncedAt` in seconds (0: never synced, the epoch here). `dateChoice` options
  are `YYYY-MM-DD`.
- `disconnect(session)` may be called at any time, also when the link is down. For a session that is over or replaced it does
  nothing. The UI also calls it after an end it noticed itself, and when the app closes.
- `setVisible(false)` comes when the app goes to the background, `setVisible(true)` when it returns.
- `forgetConversation` comes when the UI dropped the conversation, after 2 minutes away or without a link: the bridge drops what
  it holds too, and asks for the whole conversation instead of the missed events.

## Requirements for the real client ([SEC], SEC-019)

MC-1 to MC-4 shaped the interface. The implementation has to keep all of them.

| # | Requirement | Rule |
|---|---|---|
| MC-1 | Events belong to a session: each `Session` has its own stream, and a late event never reaches another one | RC-5 |
| MC-2 | `setVisible(false)`: stop searching. The session goes on (D-136); after 120 s away the UI drops the conversation before the first frame on return, and shows it only after the computer sent it again | RC-5, FR-19 |
| MC-3 | `Computer.id` stands for one verified certificate key. `requestQr` makes a new handshake and stops (`unavailable`) if the key differs | RC-2, RC-4 |
| MC-4 | Every error becomes `BridgeFailure` with a locale key, never free text | RC-5, AC-48 |
| MC-5 | **Password.** Sent only after the full handshake, only if the certificate is unexpired and its username is not empty and equals the typed one (trimmed, ASCII case only); with two, the later signed `issued_at`. Otherwise nothing is sent. Checked in one function just before sending | RC-1 |
| MC-6 | **Handshake** as in section 8.3 of the protocol, all checks, fail closed: signature with the domain prefix, 32-byte key, expiry, all-zero result. `welcome` must open before the computer is listed or used | RC-2 |
| MC-7 | **Names** come from the certificate, not from mDNS and not from `connected.fullName`. The server key is fixed at build time; a release build cannot contain the development key | RC-2 |
| MC-8 | **QR.** Length and format checked first; the fingerprint compared with the certificate of the asked link; if it differs, nothing is sent. Only the secret is sent, once. `closeQr` closes the link | RC-4 |
| MC-9 | **Resume.** The secret stays in `phone_session.dart` and never reaches the UI. Same `public_key` required, new handshake, secret replaced each time, in memory only. The UI's 120 s use CLOCK_BOOTTIME, which counts while the phone sleeps | RC-5 |
| MC-14 | **The phone's key** is the only thing kept between two starts: sealed with AES-256-GCM by a key that never leaves Android's keystore, in the app's no-backup folder. Never in a log, an error text or the UI. When it cannot be read, the colleague logs in with the password | - |
| MC-10 | **After `disconnect` or an end**, no event, reconnect or answer of that session follows, and its keys and secret are erased. A new login first ends the old session | RC-5 |
| MC-11 | **Memory and logs.** Key bytes are overwritten after use where Dart allows it. **Weaker than the Rust client was:** Dart may have copied them, and strings (password, resume secret) cannot be overwritten, only dropped. No content, name, username or code in any log or error text | RC-7, AC-49 |
| MC-12 | **Network.** Connect only to private or link-local addresses from mDNS; limit records and parallel handshakes; frame limit 1 MiB; strict parsing; time limits everywhere. Nothing else is contacted | RC-8, AC-68 |
| MC-13 | **Manifest.** INTERNET (in) and only what discovery needs, each explained; `usesCleartextTraffic="false"` (in). [SEC] checks the merged manifest of the full release build | RC-8 |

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
stream per session, 8 requests at once, a conversation read in parts.

`--dart-define=BRIDGE=real` runs the real client (`lib/bridge/create_bridge.dart`), in the test build `--bridge real`. Still to do: make `real` the default in
`lib/build_config.dart`, move the fake client to `test/` (the widget tests use it), and delete `lib/demo/`, its bar in
`lib/app.dart` and the `mobile.demo.*` keys.

For the builds without the camera (README.md), with the real client:

- The bar "test build, invented data only" takes the place of the demo bar by itself.
- The script copies the files Git does not ignore.
- Every new plugin must build without Google's repository. Check the Android plugin version its Gradle file asks for: only
  8.12.1, 8.13.1, 9.1.1 and 9.3.1 are cached on the development computer.
