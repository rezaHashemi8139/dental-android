import 'dart:async';

import 'package:flutter/foundation.dart' show Uint8List;
import 'package:material_ui/material_ui.dart';

import 'assistant/attachments.dart';
import 'assistant/chat_list.dart';
import 'assistant/chat_state.dart';
import 'bridge/assistant_models.dart';
import 'bridge/bridge_client.dart';
import 'files/file_transfers.dart';
import 'platform/camera_access.dart';
import 'platform/elapsed_clock.dart';
import 'platform/phone_files.dart';
import 'platform/phone_media.dart';

/// [connecting]: a session whose conversation left the screen and is read again (FR-19). [chats]: the list (FR-32).
/// [camera]: a photo for the next message (FR-25).
enum AppScreen { connect, qrList, scanner, cameraDenied, connecting, assistant, chats, camera }

/// A message on the QR list (FR-10, FR-12, FR-13).
enum QrListMessage { stale, expired, cancelledOnComputer, busy, failed }

enum ScanState { scanning, wrongComputer, read }

/// After this long in the background or without a link, what the computer sent leaves the memory and the screen
/// until it is read again (FR-19).
const awayLimit = Duration(minutes: 2);

/// Where the colleague wants to go while a card waits; [to] null is an empty new conversation.
class Leaving {
  const Leaving(this.to);

  final ListedConversation? to;
}

/// The app's whole state: which screen shows and what it holds. Everything lives in memory only and is
/// dropped by [_wipe] (FR-20, FR-29f).
class AppController extends ChangeNotifier with WidgetsBindingObserver {
  AppController(
    this.bridge, {
    this.camera = const CameraAccess(),
    this.phoneFiles = const PhoneFiles(),
    PhoneMedia? phoneMedia,
    ElapsedClock? clock,
  }) : phoneMedia = phoneMedia ?? PhoneMedia(),
       _clock = clock ?? elapsedClock() {
    void onDiscovery(Discovery value) {
      discovery = value;
      notifyListeners();
    }

    // A search that broke found nothing; the message offers to search again.
    _discoverySubscription = bridge.discovery.listen(
      onDiscovery,
      onError: (Object _) => onDiscovery(const Discovery(DiscoveryStatus.noComputer)),
    );
    _qrSubscription = bridge.qrClosed.listen((reason) {
      if (screen == AppScreen.scanner) _leaveScanner(_closeMessage(reason));
    }, onError: (Object _) => _failScan());
    attachments.addListener(_onAttachments);
    WidgetsBinding.instance.addObserver(this);
  }

  final BridgeClient bridge;
  final CameraAccess camera;
  final PhoneMedia phoneMedia;
  final PhoneFiles phoneFiles;
  final ElapsedClock _clock;
  late final StreamSubscription<Discovery> _discoverySubscription;
  late final StreamSubscription<QrCloseReason> _qrSubscription;

  /// The open session's events; cancelled with it, so nothing of it reaches the next one (MC-1).
  StreamSubscription<SessionEvent>? _sessionSubscription;

  bool _hidden = false;

  /// When the app went to the background; null when the clock could not be read.
  Duration? _hiddenAt;

  /// Times the app was away longer than [awayLimit]; the connect screen drops a typed password then.
  int longAbsences = 0;

  /// Counts openings and wipes, so an answer that belongs to an earlier connection is dropped.
  int _generation = 0;

  AppScreen screen = AppScreen.connect;
  Discovery discovery = const Discovery(DiscoveryStatus.searching);

  // Connect screen.
  bool signingIn = false;
  Refused? refusal;
  EndReason? endReason;

  /// «ورود با کد QR» was tapped, but the computer does not know this phone yet: the password comes first.
  bool loginFirst = false;

  /// Kept in memory after a refused login (FR-3), forgotten on wipe.
  String username = '';

  // QR.
  bool requestingQr = false;

  /// The screen the QR request started from.
  AppScreen? _qrFrom;
  QrListMessage? qrMessage;
  Computer? qrComputer;
  ScanState scanState = ScanState.scanning;

  /// Counts scanner openings, so an answer to a code of an earlier one is dropped.
  int _scannerOpening = 0;

  // Assistant.
  Session? session;
  ChatState chat = ChatState.empty;

  /// What is typed and not sent: it outlives the absence of the conversation, not the connection.
  final draft = TextEditingController();

  /// The message on its way, until the computer took it.
  String? _sending;
  bool running = false;

  /// Another conversation is being opened.
  bool moving = false;
  bool reconnecting = false;
  bool computerOffline = false;

  /// Photos and sound of the next message. It changes many times a second while it records, so the message box
  /// listens to it itself.
  late final attachments = Attachments(bridge, phoneMedia);
  bool _transcribing = false;

  /// Files to and from the computer: apart from the conversation, and shown over every screen of the session.
  late final files = FileTransfers(bridge, phoneFiles);

  /// The «+» sheet is open.
  bool picking = false;

  /// The «تنظیمات» sheet is open.
  bool settingsOpen = false;

  /// The question whether the computer may download its speech model is open.
  bool offeringSpeech = false;

  /// This phone asked for the download, which has not ended yet. Nothing waits for it.
  bool _installingSpeech = false;

  /// Why the last download did not end well.
  BridgeFailure? speechFailure;

  /// The newer version that was put off: the computer goes on with the one it has. In memory only, so it is offered
  /// again when the app was closed.
  String? _speechPutOff;
  BridgeFailure? turnError;

  /// The card button on its way, until the computer answered (FR-121).
  String? tapped;

  /// The «ثبت دریافتی» that never reached the computer: nothing is recorded, and its card says so.
  String? lostPayment;

  /// Runs while the link is down.
  Timer? _awayTimer;
  bool loadingOlder = false;

  /// What the computer suggests to ask in an empty conversation; null while it is asked. They name patients, so they leave
  /// the memory with the conversation.
  List<Suggestion>? suggestions;

  /// Counts readings of them, so an answer to an earlier one is dropped.
  int _suggestionReading = 0;

  /// A finger is on them: what comes meanwhile waits in [_lateSuggestions].
  bool _suggestionsPressed = false;
  List<Suggestion>? _lateSuggestions;

  /// The last try to read older messages failed.
  bool olderFailed = false;

  /// Set while the question shows whether to leave a waiting card.
  Leaving? leaving;

  // The list.
  ChatList chats = ChatList.empty;

  /// Counts readings of the list, so an answer to an earlier one is dropped.
  int _listReading = 0;

  /// One line above the list.
  BridgeFailure? chatsNotice;

  /// The conversation of the delete question, and whether the computer is deleting it.
  ListedConversation? deleting;
  bool deletingNow = false;

  /// Nothing to connect to: both ways in are closed, and the screen says why.
  bool get blockedByDiscovery =>
      discovery.status != DiscoveryStatus.searching && discovery.status != DiscoveryStatus.found;

  MediaAccess get media => attachments.access;

  /// Another conversation can be opened: not while a turn runs, a sound is turned into text or the link is down
  /// (FR-19, FR-33).
  bool get canLeave => session != null && !running && !moving && !reconnecting && !attachments.transcribing;

  /// Card buttons work: one turn at a time, in a conversation that is on the phone.
  bool get canDecide => canLeave && !chat.busy;

  bool get canSend => canDecide && !computerOffline && !chat.ended;

  Future<void> searchAgain() => _quietly(bridge.searchAgain);

  /// For calls whose failure leaves nothing to tell: the screen is already right without them. The error's text is
  /// not printed, as it could hold content.
  Future<void> _quietly(Future<void> Function() work) async {
    try {
      await work();
    } catch (_) {}
  }

  Future<void> login(String typedUsername, String password) async {
    if (signingIn || session != null || _qrRequestedHere) return;
    final generation = _generation;
    username = typedUsername;
    signingIn = true;
    refusal = null;
    endReason = null;
    loginFirst = false;
    notifyListeners();
    ConnectOutcome outcome;
    try {
      outcome = await bridge.login(typedUsername, password);
    } catch (_) {
      // A BridgeFailure, or an error that should have been one.
      outcome = const Refused(RefusalReason.failed);
    }
    signingIn = false;
    if (generation != _generation) {
      // The app was closed meanwhile.
      if (outcome case Connected(:final session)) await _quietly(() => bridge.disconnect(session));
      return;
    }
    switch (outcome) {
      case Connected(:final session):
        _open(session);
      case Refused():
        refusal = outcome;
        notifyListeners();
    }
  }

  /// Whether a QR code is a way in now: some computer here knows this phone.
  bool get mayUseQr => discovery.computers.any((computer) => computer.known);

  /// «ورود با کد QR»: with exactly one computer, straight to its code (AC-11); otherwise the list.
  Future<void> startQr() async {
    if (signingIn || requestingQr) return;
    if (discovery.computers.isNotEmpty && !mayUseQr) return _askPassword();
    if (discovery.computers.length == 1) return pickComputer(discovery.computers.single);
    openQrList();
  }

  void openQrList() {
    loginFirst = false;
    endReason = null;
    refusal = null;
    qrMessage = null;
    screen = AppScreen.qrList;
    notifyListeners();
  }

  /// The computer shows no code to a phone it does not know: back to the username and password, which say why.
  void _askPassword() {
    loginFirst = true;
    endReason = null;
    refusal = null;
    backToConnect();
  }

  void backToConnect() {
    qrMessage = null;
    qrComputer = null;
    screen = AppScreen.connect;
    notifyListeners();
  }

  /// A QR request that will open the scanner over the connect screen: no login meanwhile, or its code would stay on
  /// the computer.
  bool get _qrRequestedHere => requestingQr && _qrFrom == screen;

  /// Asks [computer] for a code, after the camera permission, so no code shows for nothing (FR-11, AC-16).
  Future<void> pickComputer(Computer computer) async {
    if (requestingQr || signingIn || session != null) return;
    if (!computer.known) return _askPassword();
    requestingQr = true;
    loginFirst = false;
    qrMessage = null;
    endReason = null;
    refusal = null;
    final from = _qrFrom = screen;
    final generation = _generation;
    bool left() => screen != from || generation != _generation;
    notifyListeners();
    try {
      if (!await camera.ensure()) {
        if (!left()) screen = AppScreen.cameraDenied;
        return;
      }
      if (left()) return;
      final outcome = await bridge.requestQr(computer.id);
      if (left()) {
        // The colleague left meanwhile: the code must not stay on the computer.
        if (outcome == QrRequestOutcome.shown) await _quietly(bridge.closeQr);
        return;
      }
      _showQrAnswer(computer, outcome);
    } catch (_) {
      if (!left()) {
        screen = AppScreen.qrList;
        qrMessage = QrListMessage.failed;
      }
      // Whether the code appeared is not known.
      await _quietly(bridge.closeQr);
    } finally {
      requestingQr = false;
      notifyListeners();
    }
  }

  void _showQrAnswer(Computer computer, QrRequestOutcome outcome) {
    if (outcome == QrRequestOutcome.shown) {
      qrComputer = computer;
      scanState = ScanState.scanning;
      _scannerOpening++;
      screen = AppScreen.scanner;
      return;
    }
    if (outcome == QrRequestOutcome.loginFirst) return _askPassword();
    screen = AppScreen.qrList;
    qrMessage = switch (outcome) {
      QrRequestOutcome.busy => QrListMessage.busy,
      QrRequestOutcome.unavailable || QrRequestOutcome.loginFirst || QrRequestOutcome.shown => QrListMessage.stale,
    };
  }

  Future<void> submitScan(String text) async {
    if (scanState == ScanState.read || screen != AppScreen.scanner) return;
    scanState = ScanState.read;
    final opening = _scannerOpening;
    bool left() => screen != AppScreen.scanner || opening != _scannerOpening;
    notifyListeners();
    QrSubmitOutcome outcome;
    try {
      outcome = await bridge.submitQr(text);
    } catch (_) {
      if (!left()) await _failScan();
      return;
    }
    if (left()) {
      // The code closed or the colleague left while the computer was answering, perhaps to another computer's code.
      if (outcome case QrConnected(:final session)) await _quietly(() => bridge.disconnect(session));
      return;
    }
    switch (outcome) {
      case QrConnected(:final session):
        _open(session);
      case QrWrongComputer():
        scanState = ScanState.wrongComputer;
        notifyListeners();
      case QrRejected(:final reason):
        _leaveScanner(_closeMessage(reason));
    }
  }

  static QrListMessage _closeMessage(QrCloseReason reason) => switch (reason) {
    QrCloseReason.expired => QrListMessage.expired,
    QrCloseReason.cancelledOnComputer => QrListMessage.cancelledOnComputer,
  };

  /// Whether the code still shows on the computer is not known, so it is closed.
  Future<void> _failScan() async {
    if (screen == AppScreen.scanner) _leaveScanner(QrListMessage.failed);
    await _quietly(bridge.closeQr);
  }

  /// «انصراف» or back in the scanner: the code closes on the computer, no message (FR-13).
  Future<void> cancelScan() async {
    _leaveScanner(null);
    await _quietly(bridge.closeQr);
  }

  void _leaveScanner(QrListMessage? message) {
    qrComputer = null;
    qrMessage = message;
    screen = AppScreen.qrList;
    notifyListeners();
  }

  void _open(Session value) {
    _generation++;
    session = value;
    // A broken or closed stream could no longer say that the session ended.
    unawaited(_sessionSubscription?.cancel());
    _sessionSubscription = value.events.listen(_onEvent, onError: (Object _) => _lose(), onDone: _lose);
    chat = ChatState.of(value.conversation);
    draft.clear();
    computerOffline = value.computerOffline;
    attachments.allow(value.media);
    reconnecting = false;
    turnError = null;
    refusal = null;
    endReason = null;
    loginFirst = false;
    qrComputer = null;
    username = '';
    screen = AppScreen.assistant;
    unawaited(_readSuggestions());
    notifyListeners();
  }

  void _dropSuggestions() {
    _suggestionReading++;
    suggestions = null;
    _suggestionsPressed = false;
    _lateSuggestions = null;
  }

  /// Asks anew for each empty conversation: what is near today changes, and so does whom the colleague asked about.
  Future<void> _readSuggestions() async {
    _dropSuggestions();
    if (!chat.isEmpty || chat.state != ConversationState.open) return;
    final reading = _suggestionReading;
    await _quietly(
      () => bridge.suggestions((read) {
        if (reading == _suggestionReading) _suggest(read);
      }),
    );
    // Nothing came: the general ones show.
    if (reading == _suggestionReading && suggestions == null) _suggest(const []);
  }

  void _suggest(List<Suggestion> read) {
    if (suggestions != null) {
      // Later ones only take the place of others while nobody is using them.
      if (read.isEmpty || draft.text.isNotEmpty || running) return;
      if (_suggestionsPressed) {
        _lateSuggestions = read;
        return;
      }
    }
    suggestions = read;
    notifyListeners();
  }

  /// A finger went down on the suggestions, or left them.
  void pressSuggestions({required bool pressed}) {
    _suggestionsPressed = pressed;
    final late = _lateSuggestions;
    if (pressed || late == null) return;
    _lateSuggestions = null;
    final reading = _suggestionReading;
    // After the tap, which fills the message box.
    Timer.run(() {
      if (reading == _suggestionReading) _suggest(late);
    });
  }

  /// [withPhotos]: from the message box; a button in the conversation sends its words alone.
  Future<void> send(String text, {bool withPhotos = false}) async {
    final message = text.trim();
    final photos = withPhotos ? [...attachments.photos] : const <Uint8List>[];
    if ((message.isEmpty && photos.isEmpty) || !canSend) return;
    _sending = message;
    final generation = _generation;
    await _runTurn(
      () => bridge.sendTurn(message, photos: photos, onProgress: photos.isEmpty ? null : attachments.photosOnTheirWay),
    );
    if (generation == _generation) attachments.photosTaken(0);
  }

  /// The computer took [text] with [photos]: the message box empties, unless something else is typed by now. Until then
  /// it keeps them, so an ended conversation does not lose them (desktop AC-83).
  /// Returns its photos.
  List<Uint8List> _taken(String text, int photos) {
    if (text != _sending) return const [];
    _sending = null;
    final pictures = attachments.photosTaken(photos);
    if (attachments.transcript.text.trim() == text) attachments.transcriptTaken();
    if (draft.text.trim() == text) draft.clear();
    return pictures;
  }

  void _onAttachments() {
    if (attachments.transcribing == _transcribing) return;
    _transcribing = attachments.transcribing;
    notifyListeners();
  }

  void openPicker() {
    if (screen != AppScreen.assistant) return;
    picking = true;
    notifyListeners();
  }

  void closePicker() {
    picking = false;
    notifyListeners();
  }

  /// The microphone button is there: recordings are taken, or will be after a download.
  bool get hasMicrophone => media.voice || media.speech?.offer != null || (media.speech?.installed ?? false);

  bool get canUseMicrophone => canSend && (media.voice || _offersSpeech);

  /// The download comes before a recording: always while the computer has no model, once for each newer version.
  bool get _offersSpeech => switch (media.speech) {
    SpeechModel(:final installed, :final offer?) => !installed || offer.version != _speechPutOff,
    _ => false,
  };

  /// How far the download is, in percent, whoever started it; null when there is none.
  int? get speechDownload => media.speech?.downloading ?? (_installingSpeech ? 0 : null);

  bool get canInstallSpeech => speechDownload == null && !reconnecting && !computerOffline;

  Future<void> useMicrophone() async {
    if (screen != AppScreen.assistant || !canUseMicrophone) return;
    if (!_offersSpeech) return attachments.record();
    offeringSpeech = true;
    notifyListeners();
  }

  /// A download goes on without the question.
  void closeSpeechOffer() {
    _speechPutOff = media.speech?.offer?.version;
    offeringSpeech = false;
    notifyListeners();
  }

  Future<void> installSpeech() async {
    if (!offeringSpeech || !canInstallSpeech) return;
    final generation = _generation;
    _installingSpeech = true;
    speechFailure = null;
    notifyListeners();
    BridgeFailure? failed;
    try {
      await bridge.installSpeechModel();
    } catch (error) {
      failed = _failure(error);
    }
    if (generation != _generation) return;
    _installingSpeech = false;
    if (failed == null) {
      offeringSpeech = false;
    } else if (media.speech?.downloading == null) {
      speechFailure = failed;
    }
    // Otherwise it was started at the computer at the same moment, and that download shows.
    notifyListeners();
  }

  void _allowMedia(MediaAccess value) {
    attachments.allow(value);
    if (value.speech?.downloading != null) speechFailure = null;
    // Downloaded, or not on offer any more.
    if (value.speech?.offer == null) offeringSpeech = false;
  }

  void openSettings() {
    if (screen != AppScreen.assistant) return;
    settingsOpen = true;
    notifyListeners();
  }

  void closeSettings() {
    settingsOpen = false;
    notifyListeners();
  }

  /// The camera for a photo, after its permission; not when no other photo fits.
  Future<void> openCamera() async {
    if (screen != AppScreen.assistant || !attachments.hasRoom()) return;
    final generation = _generation;
    final allowed = await camera.ensure();
    if (generation != _generation || screen != AppScreen.assistant) return;
    if (!allowed) return attachments.tell(const BridgeFailure('mobile.photos.cameraDenied'), settings: true);
    screen = AppScreen.camera;
    notifyListeners();
  }

  /// [photo]: «همین عکس».
  void closeCamera([Uint8List? photo]) {
    if (screen != AppScreen.camera) return;
    if (photo != null) attachments.addPhoto(photo);
    screen = AppScreen.assistant;
    notifyListeners();
  }

  Future<void> decide(String token, {required bool confirm}) =>
      _runTurn(() => bridge.decide(token, confirm: confirm), token: token);

  /// Records a payment. It goes once: only another tap of the colleague sends it again (FR-121).
  Future<void> pay(String token, {required String method, required bool advance}) => _runTurn(
    () => bridge.pay(token, method: method, advance: advance),
    token: token,
    onFailure: (failure) {
      if (failure.key != _notArrived) return false;
      lostPayment = token;
      return true;
    },
  );

  Future<void> undo(String token) =>
      _runTurn(() => bridge.undo(token), token: token, onDone: () => chat = chat.spendUndo(token));

  Future<void> recheck(String token) => _runTurn(() => bridge.recheck(token), token: token);

  Future<void> retry() => _runTurn(bridge.retryTurn);

  Future<void> stop() async {
    final generation = _generation;
    try {
      await bridge.stopTurn();
    } catch (error) {
      if (generation != _generation) return;
      turnError = _failure(error);
      notifyListeners();
    }
  }

  /// Any other error than a [BridgeFailure] shows the general message (MC-4).
  static BridgeFailure _failure(Object error) => error is BridgeFailure ? error : BridgeFailure.unexpected;

  /// Earlier messages of the open conversation, while the colleague scrolls up (FR-33).
  Future<void> loadOlder() async {
    final id = chat.conversation;
    if (id == null || !chat.more || loadingOlder || reconnecting) return;
    final generation = _generation;
    final before = chat.from;
    loadingOlder = true;
    olderFailed = false;
    notifyListeners();
    HistoryPart? part;
    try {
      part = await bridge.messagesBefore(id, before);
    } catch (_) {}
    // What was read may belong to a conversation that is not on screen any more, or came anew meanwhile.
    if (generation != _generation) return;
    loadingOlder = false;
    if (chat.conversation == id && chat.from == before) {
      if (part == null) {
        olderFailed = true;
      } else {
        chat = chat.withOlder(part);
      }
    }
    notifyListeners();
  }

  void openChats() {
    if (screen != AppScreen.assistant || reconnecting) return;
    _showChats(null);
  }

  void _showChats(BridgeFailure? notice) {
    screen = AppScreen.chats;
    chats = ChatList.empty;
    chatsNotice = notice;
    notifyListeners();
    unawaited(loadChats());
  }

  void closeChats() {
    _dropChats();
    screen = AppScreen.assistant;
    notifyListeners();
  }

  void _dropChats() {
    _listReading++;
    chats = ChatList.empty;
    chatsNotice = null;
    deleting = null;
    leaving = null;
  }

  /// Reads the list from its start; the rows on screen stay until the answer is there.
  Future<void> loadChats() => _readChats(ChatList.empty);

  Future<void> loadMoreChats() async {
    if (chats.more && !chats.loading) await _readChats(chats);
  }

  /// Reads the page after the rows of [before].
  Future<void> _readChats(ChatList before) async {
    if (session == null || reconnecting) return;
    final reading = ++_listReading;
    chats = chats.asLoading;
    notifyListeners();
    ChatList? read;
    try {
      read = before.withNext(await bridge.conversations(after: before.items.lastOrNull));
    } catch (_) {}
    if (reading != _listReading) return;
    chats = read ?? chats.asFailed;
    notifyListeners();
  }

  Future<void> openChat(ListedConversation chosen) async {
    if (!canLeave) return;
    if (chosen.id == chat.conversation) return closeChats();
    await _leave(Leaving(chosen));
  }

  Future<void> newConversation() => _leave(const Leaving(null));

  /// A waiting card closes with nothing recorded: that is said first.
  Future<void> _leave(Leaving to) async {
    if (!canLeave) return;
    if (!chat.cardWaits) return _move(to);
    leaving = to;
    notifyListeners();
  }

  void stay() {
    leaving = null;
    notifyListeners();
  }

  Future<void> leaveCard() async {
    final to = leaving;
    if (to == null || !canLeave) return;
    leaving = null;
    await _move(to);
  }

  Future<void> _move(Leaving leaving) async {
    final generation = _generation;
    final to = leaving.to;
    moving = true;
    turnError = null;
    chatsNotice = null;
    notifyListeners();
    BridgeFailure? failed;
    try {
      await (to == null ? bridge.newConversation() : bridge.openConversation(to.id));
    } catch (error) {
      failed = _failure(error);
    }
    if (generation != _generation) return;
    moving = false;
    if (failed == null) {
      if (screen == AppScreen.chats) return closeChats();
    } else if (screen == AppScreen.chats) {
      final gone = failed.key == _notFound;
      chatsNotice = gone ? _gone : failed;
      if (gone) chats = chats.without(to!.id);
    } else {
      turnError = failed;
    }
    notifyListeners();
  }

  static const _notArrived = 'mobile.errors.notArrived';
  static const _notFound = 'assistant.errors.conversationNotFound';
  static const _gone = BridgeFailure('mobile.chats.gone');

  /// The bin only asks (FR-34).
  void askDelete(ListedConversation chosen) {
    if (reconnecting || deletingNow) return;
    if (running && chosen.id == chat.conversation) {
      chatsNotice = const BridgeFailure('assistant.errors.deleteWhileRunning');
    } else {
      chatsNotice = null;
      deleting = chosen;
    }
    notifyListeners();
  }

  void keepChat() {
    if (deletingNow) return;
    deleting = null;
    notifyListeners();
  }

  Future<void> deleteChat() async {
    final chosen = deleting;
    if (chosen == null || deletingNow || reconnecting) return;
    final generation = _generation;
    deletingNow = true;
    notifyListeners();
    BridgeFailure? failed;
    try {
      await bridge.deleteConversation(chosen.id);
    } catch (error) {
      failed = _failure(error);
    }
    if (generation != _generation) return;
    deletingNow = false;
    // Closed meanwhile: the link dropped, and the list is read again.
    if (identical(deleting, chosen)) {
      deleting = null;
      // One that is gone already is deleted.
      if (failed == null || failed.key == _notFound) {
        chats = chats.without(chosen.id);
      } else {
        chatsNotice = failed;
      }
    }
    notifyListeners();
  }

  /// One turn at a time (FR-24); the box stays locked until it waits for a card or ends.
  /// [token]: the card button behind it. [onFailure]: true when it shows the failure itself.
  Future<void> _runTurn(
    Future<void> Function() work, {
    String? token,
    VoidCallback? onDone,
    bool Function(BridgeFailure failure)? onFailure,
  }) async {
    if (!canDecide) return;
    final generation = _generation;
    running = true;
    tapped = token;
    lostPayment = null;
    turnError = null;
    notifyListeners();
    BridgeFailure? failed;
    try {
      await work();
    } catch (error) {
      failed = _failure(error);
    }
    if (generation != _generation) return;
    // «توقف» while the photos went over: the message is still in the box.
    if (failed?.key == BridgeFailure.stopped.key) failed = null;
    if (failed == null) onDone?.call();
    turnError = failed != null && (onFailure?.call(failed) ?? false) ? null : failed;
    running = false;
    tapped = null;
    // It told to wait for this turn.
    chatsNotice = null;
    chat = chat.idle();
    notifyListeners();
  }

  /// «قطع اتصال»: no reason line (design notes, `ended`).
  Future<void> disconnect() => _end(null);

  Future<void> _lose() => _end(EndReason.linkLost);

  /// Wipes first, then tells the computer: the screen never waits for it.
  Future<void> _end(EndReason? reason) async {
    final ended = session;
    _wipe(reason);
    if (ended != null) await _quietly(() => bridge.disconnect(ended));
  }

  void _onEvent(SessionEvent event) {
    switch (event) {
      case AssistantUpdate(:final event):
        chat = chat.apply(event, at: DateTime.now());
        if (event case SentEvent(:final text, :final photos)) chat = chat.withPictures(_taken(text, photos));
      case ConversationOpened(:final conversation):
        _show(conversation);
        return;
      case LinkChanged(:final reconnecting):
        _linkChanged(reconnecting: reconnecting);
        return;
      case ComputerOfflineChanged(:final offline):
        computerOffline = offline;
      case MediaAccessChanged(:final media):
        _allowMedia(media);
      case FileOffered():
        files.offered(event);
        return;
      case FileOfferEnded():
        files.offerEnded(event);
        return;
      case SessionEnded(:final reason):
        _wipe(reason);
        return;
    }
    notifyListeners();
  }

  void _show(ConversationView? conversation) {
    chat = ChatState.of(conversation);
    olderFailed = false;
    leaving = null;
    for (final event in conversation?.live ?? const <AssistantEvent>[]) {
      if (event case SentEvent(:final text, :final photos)) chat = chat.withPictures(_taken(text, photos));
    }
    if (conversation?.state == ConversationState.gone) return _showChats(_gone);
    if (screen == AppScreen.connecting) screen = AppScreen.assistant;
    // Otherwise as soon as the link is back.
    if (!reconnecting) unawaited(_readSuggestions());
    notifyListeners();
  }

  void _linkChanged({required bool reconnecting}) {
    this.reconnecting = reconnecting;
    _awayTimer?.cancel();
    if (reconnecting) {
      if (screen != AppScreen.connecting) _awayTimer = Timer(awayLimit, _dropConversation);
      if (deletingNow) {
        deleting = null;
        chatsNotice = const BridgeFailure('mobile.chats.deleteUnknown');
      }
    } else {
      unawaited(_readSuggestions());
      if (screen == AppScreen.chats) {
        chatsNotice = null;
        unawaited(loadChats());
      }
    }
    notifyListeners();
  }

  /// The computer's content leaves the memory; the connecting screen shows until it is read again (FR-19).
  void _dropConversation() {
    _awayTimer?.cancel();
    chat = ChatState.empty;
    _dropSuggestions();
    loadingOlder = false;
    olderFailed = false;
    turnError = null;
    _dropChats();
    picking = false;
    settingsOpen = false;
    offeringSpeech = false;
    screen = AppScreen.connecting;
    _clearImages();
    unawaited(_quietly(bridge.forgetConversation));
    notifyListeners();
  }

  static void _clearImages() => PaintingBinding.instance.imageCache
    ..clear()
    ..clearLiveImages();

  /// Drops everything the connection showed (FR-17, FR-20, FR-29f).
  void _wipe(EndReason? reason) {
    _generation++;
    unawaited(_sessionSubscription?.cancel());
    _sessionSubscription = null;
    session = null;
    _awayTimer?.cancel();
    chat = ChatState.empty;
    _dropSuggestions();
    draft.clear();
    _sending = null;
    running = false;
    tapped = null;
    lostPayment = null;
    moving = false;
    loadingOlder = false;
    olderFailed = false;
    _dropChats();
    deletingNow = false;
    reconnecting = false;
    computerOffline = false;
    picking = false;
    settingsOpen = false;
    offeringSpeech = false;
    _installingSpeech = false;
    speechFailure = null;
    attachments.clear();
    files.clear();
    turnError = null;
    qrComputer = null;
    qrMessage = null;
    refusal = null;
    username = '';
    endReason = reason;
    screen = AppScreen.connect;
    _clearImages();
    notifyListeners();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.detached) {
      // The app is closing: the connection goes with it (AC-48).
      unawaited(_end(null));
      unawaited(_quietly(bridge.closeQr));
      return;
    }
    if (state == AppLifecycleState.paused) {
      if (_hidden) return;
      _hidden = true;
      _hiddenAt = _readClock();
      unawaited(_quietly(() => bridge.setVisible(visible: false)));
      return;
    }
    // The first state on the way back is `hidden`, while frames are still off: the conversation is gone before any
    // frame of it (AC-45).
    if (!_hidden) return;
    _hidden = false;
    final hiddenAt = _hiddenAt;
    final now = _readClock();
    // Without a clock the absence counts as too long.
    if (hiddenAt == null || now == null || now - hiddenAt > awayLimit) {
      longAbsences++;
      if (session == null) {
        notifyListeners();
      } else {
        _dropConversation();
      }
    }
    unawaited(_quietly(() => bridge.setVisible(visible: true)));
  }

  Duration? _readClock() {
    try {
      return _clock();
    } catch (_) {
      return null;
    }
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _discoverySubscription.cancel();
    _qrSubscription.cancel();
    _sessionSubscription?.cancel();
    _awayTimer?.cancel();
    attachments.dispose();
    files.dispose();
    draft.dispose();
    super.dispose();
  }
}
