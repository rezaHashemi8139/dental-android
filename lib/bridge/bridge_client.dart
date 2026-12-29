import 'dart:typed_data';

import 'assistant_models.dart';

/// The phone's only door to the clinic computers. The real implementation is LanBridgeClient
/// (lib/bridge/link/); [FakeBridgeClient] drives every state for the UI. Everything that protects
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
  /// after 2 minutes it closes the link, not the session. Back on screen it searches again, and brings a dropped
  /// link back by itself for as long as that takes (FR-19).
  Future<void> setVisible({required bool visible});

  /// Method a (FR-4..FR-9): the password goes only to the computer whose signed username matches. That computer knows this
  /// phone from then on ([Computer.known]).
  Future<ConnectOutcome> login(String username, String password);

  /// Method b (FR-11): asks the computer to show its code, which it does only for a phone it knows. Call after the camera permission is granted. The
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

  /// Sends a message with [photos] (FR-24, FR-37). [onProgress]: how much of the photos arrived, 0 to 1. Like
  /// [decide], [undo], [recheck] and [retryTurn], it completes when the turn waits for a card or ends (its events
  /// come before that), and throws [BridgeFailure] when the computer refuses it.
  Future<void> sendTurn(String text, {List<Uint8List> photos = const [], void Function(double sent)? onProgress});

  /// The text of [sound], a WAV file of PhoneMedia (FR-27, FR-36). Nothing is asked of the assistant with it. Fails with
  /// [BridgeFailure.stopped] after [stopTurn].
  Future<String> transcribe(AttachmentKind kind, Uint8List sound, {void Function(double sent)? onProgress});

  /// Has the computer download the speech model it offers ([SpeechModel.offer]), which it does itself: it goes on when the
  /// link drops. Completes when the model is there and recordings are taken; how far it is comes as [MediaAccessChanged].
  Future<void> installSpeechModel();

  /// The text of the last [transcribe] is not wanted.
  Future<void> discardTranscript();

  /// «توقف» (FR-29a), also while photos or sound go over (FR-37).
  Future<void> stopTurn();

  /// A card button: [confirm] true for its action (or a chooser row), false for «انصراف» (FR-28).
  Future<void> decide(String token, {required bool confirm});

  /// «ثبت دریافتی» on a payment card: all the phone adds is the [method] and the tick [advance] (FR-117). Like every tap
  /// it is sent once and never again by itself (FR-121).
  Future<void> pay(String token, {required String method, required bool advance});

  /// «برگرداندن», one tap (FR-29).
  Future<void> undo(String token);

  /// «بررسی دوباره» on a card whose other computers were not checked.
  Future<void> recheck(String token);

  /// «تلاش دوباره» after a [NoticeEvent] that allows it.
  Future<void> retryTurn();

  /// «گفت‌وگوی جدید». Its [ConversationOpened] comes before this completes, as for [openConversation].
  Future<void> newConversation();

  /// The colleague's own conversations on the computer (FR-32), newest activity first, those after [after]; from
  /// the first one without it. Reading fails when the link drops, and is not tried again.
  Future<ConversationPage> conversations({ListedConversation? after});

  /// What the colleague may want to ask in an empty conversation, the best first. [onRead] gets what the computer finds
  /// itself at once, and may get the assistant's sentences some seconds later, in place of those. Completes after the last
  /// ones; nothing comes when the computer is too old to suggest.
  Future<void> suggestions(void Function(List<Suggestion> suggestions) onRead);

  /// Shows the conversation [id] on the phone in place of the one it has (FR-33).
  Future<void> openConversation(String id);

  /// The messages of conversation [id] before number [before] ([HistoryPart.from]).
  Future<HistoryPart> messagesBefore(String id, int before);

  /// Deletes a conversation on the computer (FR-34). When the link drops meanwhile, this fails although it
  /// may have happened; the bridge never repeats it. Deleting the open one opens an empty new one.
  Future<void> deleteConversation(String id);

  /// Sends a file to the computer, where the colleague is asked first where to save it: [onAccepted] says that he was.
  /// [onProgress]: how many bytes are saved there. Completes when all of it is. Fails with [BridgeFailure.stopped] after
  /// [stopSending]; one file at a time. While the link is down it waits a moment for it. Whoever calls it closes [content].
  Future<void> sendFile(
    String name,
    int size,
    FileReader content, {
    void Function()? onAccepted,
    void Function(int bytes)? onProgress,
  });

  /// The colleague stopped [sendFile].
  Future<void> stopSending();

  /// Takes the file of a [FileOffered] into [target], where the colleague wants it. Completes when all of it is there;
  /// when it fails, [target] was discarded. [BridgeFailure.stopped] after [stopTaking]. Waits for the link as [sendFile].
  Future<void> takeFile(int file, FileWriter target, {void Function(int bytes)? onProgress});

  /// The colleague does not want the offered file.
  Future<void> declineFile(int file);

  /// The colleague stopped [takeFile].
  Future<void> stopTaking();

  /// The screens dropped the conversation (FR-19): the bridge hands over nothing more of it until it has read it
  /// from the computer again, as a [ConversationOpened].
  Future<void> forgetConversation();

  /// «قطع اتصال» (FR-18). The computer session is not affected. Ends [session] only: nothing happens when it is
  /// already over or another one took its place.
  Future<void> disconnect(Session session);
}

/// A file of this phone, read from its start to its end.
abstract interface class FileReader {
  /// The next [length] bytes; fewer only at the end of the file.
  Future<Uint8List> read(int length);
}

/// A new file at the place the colleague chose.
abstract interface class FileWriter {
  Future<void> write(Uint8List bytes);

  /// All of it is written: it must be there when this completes.
  Future<void> finish();

  /// Deletes what is written.
  Future<void> discard();
}

/// A verified computer with a colleague logged in and unlocked, from its signed certificate (FR-2, FR-10).
class Computer {
  const Computer({required this.id, required this.fullName, required this.hostname, required this.known});

  /// A handle the bridge makes up for one verified certificate key (MC-3): the same computer with another key
  /// gets another id. The UI only hands it back.
  final String id;
  final String fullName;

  /// The Windows hostname, shown in Latin as Windows shows it.
  final String hostname;

  /// The colleague logged in there from this phone with the password before: it may be asked for a QR code.
  final bool known;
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

enum AttachmentKind {
  photo,

  /// Spoken just now on this phone.
  recording,

  /// A picked file: whatever it asks for needs a card (FR-36).
  audioFile,
}

/// What the computer's assistant takes besides text now.
class MediaAccess {
  const MediaAccess({this.photos = 0, this.voice = false, this.speech});

  /// How many photos a message may have; 0: none (FR-25).
  final int photos;

  /// Recordings and audio files.
  final bool voice;

  /// Null: a computer from before it could download one for a phone; it is not asked to, as it would close the link.
  final SpeechModel? speech;
}

/// What turns Persian speech into text on the computer. It is not part of the computer's app and is downloaded once.
class SpeechModel {
  const SpeechModel({required this.installed, this.offer, this.downloading});

  final bool installed;

  /// The first version, or a newer one than the computer has; null: nothing to download.
  final SpeechOffer? offer;

  /// How much of the offer is there while the computer downloads it, in percent.
  final int? downloading;
}

class SpeechOffer {
  const SpeechOffer({required this.version, required this.size});

  final String version;

  /// In bytes.
  final int size;
}

/// The connected session (FR-6, FR-22).
class Session {
  const Session({
    required this.events,
    required this.fullName,
    required this.hostname,
    this.media = const MediaAccess(),
    this.conversation,
    this.computerOffline = false,
    this.isDemo = false,
  });

  /// Everything that happens to this session, and to no other (MC-1): assistant events, link changes, the computer
  /// going offline, the end. One listener; events before it listens wait for it. The last one is [SessionEnded];
  /// a stream that fails or closes without it counts as a lost link.
  final Stream<SessionEvent> events;
  final String fullName;
  final String hostname;

  final MediaAccess media;

  /// The colleague's latest phone conversation on that computer, if it still takes messages; null for an empty new
  /// one, which the first message starts.
  final ConversationView? conversation;
  final bool computerOffline;

  /// The computer is in demo mode: its clinic is invented.
  final bool isDemo;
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

  /// The computer does not know this phone, or not any more: a login with the password comes first.
  loginFirst,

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

  /// The computer does not know the session any more, and not why: its app was closed (AC-41).
  linkLost,

  /// Another phone connected to the same session (FR-16).
  replaced,

  /// `mobile.use` was removed from the role (AC-54), while connected or while the link was down.
  roleRemoved,

  /// «قطع اتصال گوشی» on the computer (FR-31).
  byComputer,
}

sealed class SessionEvent {
  const SessionEvent();
}

class AssistantUpdate extends SessionEvent {
  const AssistantUpdate(this.event);

  final AssistantEvent event;
}

/// The conversation the phone shows from now on, in place of what is on screen: another one, the same after a
/// return, or the one that was busy on the computer. Null: an empty new one.
class ConversationOpened extends SessionEvent {
  const ConversationOpened(this.conversation);

  final ConversationView? conversation;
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

/// The owner switched voice or photos on or off, or the internet is back; the connection stays.
class MediaAccessChanged extends SessionEvent {
  const MediaAccessChanged(this.media);

  final MediaAccess media;
}

/// The computer wants to send a file. Nothing of it comes before [BridgeClient.takeFile]; one at a time.
class FileOffered extends SessionEvent {
  const FileOffered(this.file, {required this.name, required this.size});

  final int file;

  /// As the computer sent it: a name to show or to save under goes through `fileName` (lib/files/file_names.dart).
  final String name;
  final int size;
}

/// The offered file does not come any more, because of [reason]. Nothing comes for one that was taken or declined.
class FileOfferEnded extends SessionEvent {
  const FileOfferEnded(this.file, this.reason);

  final int file;
  final BridgeFailure reason;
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

  /// The colleague stopped it himself: never shown.
  static const stopped = BridgeFailure('assistant.voice.errors.stopped');

  final String key;
  final Map<String, String> values;

  @override
  String toString() => 'BridgeFailure($key)';
}
