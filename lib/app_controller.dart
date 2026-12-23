import 'dart:async';

import 'package:material_ui/material_ui.dart';

import 'assistant/chat_state.dart';
import 'bridge/assistant_models.dart';
import 'bridge/bridge_client.dart';
import 'platform/camera_access.dart';
import 'platform/elapsed_clock.dart';

enum AppScreen { connect, qrList, scanner, cameraDenied, assistant }

/// A message on the QR list (FR-10, FR-12, FR-13).
enum QrListMessage { stale, expired, cancelledOnComputer, busy, failed }

enum ScanState { scanning, wrongComputer, read }

/// After this long in the background the conversation is wiped before the next frame (FR-19).
const resumeWindow = Duration(minutes: 2);

/// The app's whole state: which screen shows and what it holds. Everything lives in memory only and is
/// dropped by [_wipe] (FR-20, FR-29f).
class AppController extends ChangeNotifier with WidgetsBindingObserver {
  AppController(this.bridge, {this.camera = const CameraAccess(), ElapsedClock? clock})
    : _clock = clock ?? elapsedClock() {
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
    WidgetsBinding.instance.addObserver(this);
  }

  final BridgeClient bridge;
  final CameraAccess camera;
  final ElapsedClock _clock;
  late final StreamSubscription<Discovery> _discoverySubscription;
  late final StreamSubscription<QrCloseReason> _qrSubscription;

  /// The open session's events; cancelled with it, so nothing of it reaches the next one (MC-1).
  StreamSubscription<SessionEvent>? _sessionSubscription;

  bool _hidden = false;

  /// When the app went to the background; null when the clock could not be read.
  Duration? _hiddenAt;

  /// Times the app was away longer than [resumeWindow]; the connect screen drops a typed password then.
  int longAbsences = 0;

  /// Counts openings and wipes, so an answer that belongs to an earlier connection is dropped.
  int _generation = 0;

  AppScreen screen = AppScreen.connect;
  Discovery discovery = const Discovery(DiscoveryStatus.searching);

  // Connect screen.
  bool signingIn = false;
  Refused? refusal;
  EndReason? endReason;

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

  /// Messages the computer took since the connection opened; the message box empties when it grows.
  int sentCount = 0;
  bool running = false;
  bool reconnecting = false;
  bool computerOffline = false;
  BridgeFailure? turnError;

  /// Nothing to connect to: both ways in are closed, and the screen says why.
  bool get blockedByDiscovery =>
      discovery.status != DiscoveryStatus.searching && discovery.status != DiscoveryStatus.found;

  /// Card buttons work: one turn at a time, and not while the link is down (FR-19).
  bool get canDecide => session != null && !running && !reconnecting;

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

  /// «ورود با کد QR»: with exactly one computer, straight to its code (AC-11); otherwise the list.
  Future<void> startQr() async {
    if (signingIn) return;
    if (discovery.computers.length == 1) return pickComputer(discovery.computers.single);
    openQrList();
  }

  void openQrList() {
    endReason = null;
    refusal = null;
    qrMessage = null;
    screen = AppScreen.qrList;
    notifyListeners();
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
    requestingQr = true;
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
    screen = AppScreen.qrList;
    qrMessage = switch (outcome) {
      QrRequestOutcome.busy => QrListMessage.busy,
      QrRequestOutcome.unavailable || QrRequestOutcome.shown => QrListMessage.stale,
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
    chat = ChatState.fromHistory(value.history);
    sentCount = 0;
    computerOffline = value.computerOffline;
    reconnecting = false;
    turnError = null;
    refusal = null;
    endReason = null;
    qrComputer = null;
    username = '';
    screen = AppScreen.assistant;
    notifyListeners();
  }

  Future<void> send(String text) async {
    final message = text.trim();
    if (message.isEmpty || !canSend) return;
    await _runTurn(() => bridge.sendTurn(message));
  }

  Future<void> decide(String token, {required bool confirm}) => _runTurn(() => bridge.decide(token, confirm: confirm));

  Future<void> undo(String token) => _runTurn(() => bridge.undo(token), onDone: () => chat = chat.spendUndo(token));

  Future<void> recheck(String token) => _runTurn(() => bridge.recheck(token));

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

  Future<void> newConversation() => _runTurn(bridge.newConversation, onDone: () => chat = ChatState.empty);

  /// One turn at a time (FR-24); the box stays locked until it waits for a card or ends.
  Future<void> _runTurn(Future<void> Function() work, {VoidCallback? onDone}) async {
    if (!canDecide) return;
    final generation = _generation;
    running = true;
    turnError = null;
    notifyListeners();
    BridgeFailure? failed;
    try {
      await work();
    } catch (error) {
      failed = _failure(error);
    }
    if (generation != _generation) return;
    if (failed == null) onDone?.call();
    turnError = failed;
    running = false;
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
        if (event is SentEvent) sentCount++;
        chat = chat.apply(event, at: DateTime.now());
      case ConversationReplaced(:final history):
        chat = ChatState.fromHistory(history);
      case LinkChanged(:final reconnecting):
        this.reconnecting = reconnecting;
      case ComputerOfflineChanged(:final offline):
        computerOffline = offline;
      case SessionEnded(:final reason):
        _wipe(reason);
        return;
    }
    notifyListeners();
  }

  /// Drops everything the connection showed (FR-17, FR-20, FR-29f).
  void _wipe(EndReason? reason) {
    _generation++;
    unawaited(_sessionSubscription?.cancel());
    _sessionSubscription = null;
    session = null;
    chat = ChatState.empty;
    sentCount = 0;
    running = false;
    reconnecting = false;
    computerOffline = false;
    turnError = null;
    qrComputer = null;
    qrMessage = null;
    refusal = null;
    username = '';
    endReason = reason;
    screen = AppScreen.connect;
    PaintingBinding.instance.imageCache
      ..clear()
      ..clearLiveImages();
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
    // The first state on the way back is `hidden`, while frames are still off: the wipe comes before any
    // frame of the conversation (AC-45).
    if (!_hidden) return;
    _hidden = false;
    final hiddenAt = _hiddenAt;
    final now = _readClock();
    // Without a clock the absence counts as too long.
    if (hiddenAt == null || now == null || now - hiddenAt > resumeWindow) {
      longAbsences++;
      if (session == null) {
        notifyListeners();
      } else {
        unawaited(_lose());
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
    super.dispose();
  }
}
