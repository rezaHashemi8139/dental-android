import 'assistant_models.dart';

/// The phone's only door to the clinic computers. The real implementation is the Rust bridge
/// (flutter_rust_bridge); [FakeBridgeClient] drives every state for the UI. Everything that protects
/// the colleague (certificate checks, the signed username match, QR fingerprints, attempt limits, the
/// resume secret) happens behind this interface, never in the UI. See docs/bridge-interface.md.
///
/// Every call that fails throws [BridgeFailure], with a locale key and never free text; no other error leaves
/// this interface (MC-4).
abstract interface class BridgeClient {
  /// Finding computers (FR-2). Emits the current state at once, then every change. The search runs while
  /// the app is in the foreground; the UI calls [searchAgain] for «دوباره جست‌وجو».
  Stream<Discovery> get discovery;

  Future<void> searchAgain();

  /// The app went to the background or came back (MC-2). While it is hidden the bridge searches for nothing, and
  /// after 2 minutes it ends the session by itself: it drops the resume secret, tells the computer and sends
  /// [SessionEnded] with [EndReason.linkLost]. Back earlier, it resumes a dropped link and searches again.
  Future<void> setVisible({required bool visible});

  /// Method a (FR-4..FR-9): the password goes only to the computer whose signed username matches.
  Future<ConnectOutcome> login(String username, String password);

  /// Method b (FR-11): asks the computer to show its code. Call after the camera permission is granted. The
  /// bridge makes a new handshake with it, and answers [QrRequestOutcome.unavailable] without asking for a code
  /// when its certificate key is not the one [computerId] stands for (MC-3).
  Future<QrRequestOutcome> requestQr(String computerId);

  /// A scanned code for the computer of the last [requestQr] (FR-12, FR-13).
  Future<QrSubmitOutcome> submitQr(String scannedText);

  /// The colleague left the scanner: the code closes on the computer (FR-13).
  Future<void> closeQr();

  /// The code of the last [requestQr] closed on the computer while the scanner was open (FR-13). Nothing comes
  /// for a code that [closeQr] or a scan already closed.
  Stream<QrCloseReason> get qrClosed;

  /// Sends a typed message (FR-24). Like [decide], [undo], [recheck] and [retryTurn], it completes when the
  /// turn waits for a card or ends (its events come before that), and throws [BridgeFailure] when the
  /// computer refuses it.
  Future<void> sendTurn(String text);

  /// «توقف» (FR-29a).
  Future<void> stopTurn();

  /// A card button: [confirm] true for its action (or a chooser row), false for «انصراف» (FR-28).
  Future<void> decide(String token, {required bool confirm});

  /// «برگرداندن», one tap (FR-29).
  Future<void> undo(String token);

  /// «بررسی دوباره» on a card whose other computers were not checked.
  Future<void> recheck(String token);

  /// «تلاش دوباره» after a [NoticeEvent] that allows it.
  Future<void> retryTurn();

  /// «گفت‌وگوی جدید».
  Future<void> newConversation();

  /// «قطع اتصال» (FR-18). The computer session is not affected. Ends [session] only: nothing happens when it is
  /// already over or another one took its place.
  Future<void> disconnect(Session session);
}

/// A verified computer with a colleague logged in and unlocked, from its signed certificate (FR-2, FR-10).
class Computer {
  const Computer({required this.id, required this.fullName, required this.hostname});

  /// A handle the bridge makes up for one verified certificate key (MC-3): the same computer with another key
  /// gets another id. The UI only hands it back.
  final String id;
  final String fullName;

  /// The Windows hostname, shown in Latin as Windows shows it.
  final String hostname;
}

enum DiscoveryStatus {
  searching,

  /// No presence record and no verified computer.
  noComputer,

  /// Presence records, but no verified computer with an account open.
  noAccount,

  /// No computer can be used, and at least one answered with another bridge version (FR-7 b, AC-59):
  /// [Discovery.otherVersion] says which side is older. Neither the password nor QR works.
  otherVersion,
  found,
}

/// Which side has the older bridge version, when computers answered with another one than the phone's.
enum OtherVersion {
  computerOlder,
  phoneOlder,

  /// The phone cannot tell, or it found both older and newer computers: update both.
  unclear,
}

class Discovery {
  const Discovery(this.status, [this.computers = const []]) : otherVersion = null;

  const Discovery.otherVersion(OtherVersion this.otherVersion)
    : status = DiscoveryStatus.otherVersion,
      computers = const [];

  final DiscoveryStatus status;

  /// Computers where a colleague with `mobile.use` is logged in (the QR list), in the order they appeared.
  final List<Computer> computers;

  /// Set exactly when [status] is [DiscoveryStatus.otherVersion].
  final OtherVersion? otherVersion;
}

/// The connected session (FR-6, FR-22).
class Session {
  const Session({
    required this.events,
    required this.fullName,
    required this.hostname,
    this.acceptsMedia = false,
    this.history = const [],
    this.computerOffline = false,
  });

  /// Everything that happens to this session, and to no other (MC-1): assistant events, link changes, the computer
  /// going offline, the end. One listener; events before it listens wait for it. The last one is [SessionEnded];
  /// a stream that fails or closes without it counts as a lost link.
  final Stream<SessionEvent> events;
  final String fullName;
  final String hostname;

  /// The computer's assistant takes photos and voice (desktop step 2, told by the bridge version, FR-21).
  final bool acceptsMedia;

  /// The colleague's latest phone conversation on that computer, if still open; empty for a new one. The computer
  /// sends its newest messages only: at most 100, and fewer when they are long.
  final List<HistoryItem> history;
  final bool computerOffline;
}

sealed class ConnectOutcome {
  const ConnectOutcome();
}

class Connected extends ConnectOutcome {
  const Connected(this.session);

  final Session session;
}

enum RefusalReason {
  noComputer,
  noAccount,

  /// The account is not open on any verified computer; the password never left the phone (FR-4). With
  /// [Refused.otherVersion] when a computer was left out because of its version.
  notOpen,
  wrongPassword,

  /// Too many wrong passwords (FR-9); [Refused.lockMinutes] says for how long.
  locked,

  /// Correct password, but the role lacks `mobile.use` (FR-30).
  roleNotAllowed,

  /// The certificate has no signed username (FR-7 a, AC-63), so the password was not sent. The only reason whose
  /// message offers QR.
  noSignedUsername,

  /// No computer can be used because of its bridge version (FR-7 b), with [Refused.otherVersion].
  otherVersion,

  /// Anything else, such as a link that broke during the login.
  failed,
}

class Refused extends ConnectOutcome {
  const Refused(this.reason, {this.lockMinutes = 0, this.otherVersion});

  final RefusalReason reason;
  final int lockMinutes;

  /// Which side to update; only with [RefusalReason.otherVersion] and [RefusalReason.notOpen].
  final OtherVersion? otherVersion;
}

enum QrRequestOutcome {
  /// The computer shows its code; open the scanner.
  shown,

  /// The computer no longer qualifies; the discovery list was refreshed without it (FR-10). Also when its
  /// colleague's role lost `mobile.use`, or its app is of another version: such a computer is never listed.
  unavailable,

  /// Already showing a code, asked too often, or within 60 s after «انصراف» (FR-12).
  busy,
}

sealed class QrSubmitOutcome {
  const QrSubmitOutcome();
}

class QrConnected extends QrSubmitOutcome {
  const QrConnected(this.session);

  final Session session;
}

/// A code from another computer or a forged one: nothing was sent, stay in the scanner (FR-12).
class QrWrongComputer extends QrSubmitOutcome {
  const QrWrongComputer();
}

class QrRejected extends QrSubmitOutcome {
  const QrRejected(this.reason);

  final QrCloseReason reason;
}

enum QrCloseReason {
  /// Expired or burnt: «این کد دیگر معتبر نیست».
  expired,

  /// «انصراف» on the computer.
  cancelledOnComputer,
}

enum EndReason {
  /// Locked, logged out, another colleague logged in or session ended on the computer (FR-17).
  computerSessionEnded,

  /// The 2-minute resume window passed (FR-19), or the app was closed on the computer (AC-41). A computer that
  /// closes may not get to say so: the link drops, and the resume is refused.
  linkLost,

  /// Another phone connected to the same session (FR-16).
  replaced,

  /// `mobile.use` was removed from the role (AC-54), while connected or while the link was down.
  roleRemoved,
}

sealed class SessionEvent {
  const SessionEvent();
}

class AssistantUpdate extends SessionEvent {
  const AssistantUpdate(this.event);

  final AssistantEvent event;
}

/// The computer sent the whole conversation again, after a resume whose missed events were too many: it takes
/// the place of what is on screen.
class ConversationReplaced extends SessionEvent {
  const ConversationReplaced(this.history);

  final List<HistoryItem> history;
}

/// The link dropped and the bridge is resuming (FR-19), or it is back.
class LinkChanged extends SessionEvent {
  const LinkChanged({required this.reconnecting});

  final bool reconnecting;
}

/// The computer lost or regained the internet (AC-20); the connection stays.
class ComputerOfflineChanged extends SessionEvent {
  const ComputerOfflineChanged({required this.offline});

  final bool offline;
}

/// The connection is over; the UI wipes everything and returns to the connect screen.
class SessionEnded extends SessionEvent {
  const SessionEnded(this.reason);

  final EndReason reason;
}

/// A refused request: a locale key (desktop keys such as `assistant.errors.busy`) with its values.
class BridgeFailure implements Exception {
  const BridgeFailure(this.key, [this.values = const {}]);

  /// Anything without a message of its own.
  static const unexpected = BridgeFailure('mobile.errors.unexpected');

  final String key;
  final Map<String, String> values;

  @override
  String toString() => 'BridgeFailure($key)';
}
