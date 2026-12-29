import 'dart:async';
import 'dart:typed_data';

import '../platform/elapsed_clock.dart';
import 'assistant_models.dart';
import 'bridge_client.dart';
import 'computer_finder.dart';
import 'link/computers.dart';
import 'link/link.dart';
import 'link/phone_session.dart';
import 'link/qr.dart';

/// The real client: lib/bridge/link/ makes every connection and every check, this class searches and keeps the screens told.
class LanBridgeClient implements BridgeClient {
  LanBridgeClient({ComputerFinder? finder, Computers? computers, ElapsedClock? clock})
    : _finder = finder ?? PresenceFinder(),
      _computers = computers ?? Computers(),
      _clock = clock ?? elapsedClock() {
    _show(const Discovery(DiscoveryStatus.searching));
    unawaited(_startSearch());
  }

  static const _checkEvery = Duration(seconds: 10);

  /// Presence records take a moment to arrive; before that "no computer" would be wrong.
  static const _firstAnswers = Duration(seconds: 4);

  final ComputerFinder _finder;
  final Computers _computers;
  final ElapsedClock _clock;

  final _states = StreamController<Discovery>();

  /// The last answer that is on screen; null while it says "searching".
  Discovery? _shown;
  Timer? _checks;
  bool _checking = false;
  DateTime _searchStart = DateTime.now();

  /// Grows whenever the search starts or stops, so an answer of an earlier one is dropped.
  int _search = 0;

  /// Since when the app is in the background; null while it is on screen. A session that starts meanwhile gets it.
  Duration? _hiddenSince;
  bool _visible = true;
  bool _loggingIn = false;

  final _qrClosed = StreamController<QrCloseReason>.broadcast();
  late final _scanner = QrScanner(
    _computers,
    // A fault or a broken link only has the general message.
    onClosed: (reason) => reason == null ? _qrClosed.addError(BridgeFailure.unexpected) : _qrClosed.add(reason),
  );

  /// The app's one session, if any.
  PhoneSession? _session;

  List<Address> get _addresses => _computers.usable(_finder.addresses);

  @override
  Stream<Discovery> get discovery => _states.stream;

  void _show(Discovery state) => _states.add(state);

  @override
  Future<void> searchAgain() async {
    if (_session != null) return;
    _shown = null;
    _show(const Discovery(DiscoveryStatus.searching));
    await _startSearch();
  }

  /// Searches while the app is on screen and nothing is connected.
  Future<void> _startSearch() async {
    final search = ++_search;
    _checks?.cancel();
    _checks = null;
    _searchStart = DateTime.now();
    try {
      await _finder.start(() => unawaited(_check()));
    } catch (_) {
      // Without the service nothing is found, and the screen says so.
    }
    if (search != _search) return;
    _checks = Timer.periodic(_checkEvery, (_) => unawaited(_check()));
    Timer(_firstAnswers, () => unawaited(_check()));
  }

  Future<void> _stopSearch() async {
    _search++;
    _checks?.cancel();
    _checks = null;
    try {
      await _finder.stop();
    } catch (_) {}
  }

  /// Asks the found computers who is logged in, and shows the answer when it changed.
  Future<void> _check() async {
    if (_checking || _loggingIn || _scanner.isShown || _session != null || !_visible) return;
    final addresses = _finder.addresses;
    if (addresses.isEmpty && DateTime.now().difference(_searchStart) < _firstAnswers) return;
    _checking = true;
    final search = _search;
    try {
      final found = await _computers.askAll(_computers.usable(addresses));
      final state = await _discoveryOf(found);
      found.close();
      if (search != _search || _loggingIn || _same(state, _shown)) return;
      _shown = state;
      _show(state);
    } finally {
      _checking = false;
      // The search started again or a computer appeared while the others were asked.
      if (search != _search || !_sameAddresses(addresses, _finder.addresses)) unawaited(_check());
    }
  }

  static bool _sameAddresses(List<String> a, List<String> b) => a.length == b.length && a.toSet().containsAll(b);

  static bool _same(Discovery a, Discovery? b) {
    if (b == null || a.status != b.status || a.otherVersion != b.otherVersion) return false;
    if (a.computers.length != b.computers.length) return false;
    for (final (index, computer) in a.computers.indexed) {
      final other = b.computers[index];
      if (computer.id != other.id || computer.known != other.known) return false;
      if ((computer.fullName, computer.hostname) != (other.fullName, other.hostname)) return false;
    }
    return true;
  }

  /// Names come from the certificate, except the computer's own name (MC-7).
  Future<Discovery> _discoveryOf(Found found) async => switch (found) {
    Found(computers: [_, ...]) => Discovery(DiscoveryStatus.found, [
      for (final OpenComputer(:certificate, :hostname, :mobileAllowed) in found.computers)
        if (mobileAllowed)
          Computer(
            id: certificate.fingerprint,
            fullName: certificate.fullName,
            hostname: hostname,
            known: await _computers.known.keyFor(certificate) != null,
          ),
    ]),
    Found(:final otherVersion?) => Discovery.otherVersion(otherVersion),
    Found(noAccount: true) => const Discovery(DiscoveryStatus.noAccount),
    _ => const Discovery(DiscoveryStatus.noComputer),
  };

  @override
  Future<void> setVisible({required bool visible}) => _guarded(() async {
    _visible = visible;
    final session = _session;
    try {
      _hiddenSince = visible ? null : _clock();
      session?.setVisible(visible: visible);
    } finally {
      if (session != null) {
        unawaited(_seek(session));
      } else {
        unawaited(visible ? _startSearch() : _stopSearch());
      }
    }
  });

  /// Looks for the computer of [session] while its link is down: its address may have changed.
  Future<void> _seek(PhoneSession session) async {
    bool wanted() => _session == session && session.reconnecting && _visible;
    try {
      if (wanted()) await _finder.start(() => session.setAddresses(_addresses));
      // Also when it came back while the search started.
      if (_session == session && !wanted()) await _finder.stop();
    } catch (_) {
      // It is still tried where it was last.
    }
  }

  @override
  Future<ConnectOutcome> login(String username, String password) => _guarded(() async {
    _loggingIn = true;
    try {
      // The session of before, if any, ends first (MC-10).
      _scanner.close();
      _session?.disconnect();
      final (:loggedIn, :refused) = await _computers.login(_addresses, username, password);
      return refused ?? Connected(_open(loggedIn!));
    } finally {
      _loggingIn = false;
    }
  });

  /// Makes a logged-in link the app's one session.
  Session _open(LoggedIn loggedIn) {
    final fingerprint = loggedIn.computer.certificate.fingerprint;
    final session = _session = PhoneSession(
      loggedIn,
      clock: _clock,
      reach: (addresses) => _computers.reach(addresses, fingerprint),
      hiddenSince: _hiddenSince,
      onLink: (session) => unawaited(_seek(session)),
      onEnd: _ended,
    );
    unawaited(_stopSearch());
    return session.session;
  }

  void _ended(PhoneSession session) {
    if (_session != session) return;
    _session = null;
    _shown = null;
    _show(const Discovery(DiscoveryStatus.searching));
    if (_visible) unawaited(_startSearch());
  }

  @override
  Future<void> disconnect(Session session) async {
    if (_session case final open? when identical(open.session, session)) open.disconnect();
  }

  /// Sends a request of the app's session; what it reads, if anything.
  Future<Object?> _request(Json frame) => _guarded(() => _connected.request(frame));

  PhoneSession get _connected => _session ?? (throw BridgeFailure.unexpected);

  /// The phone's time zone is not known yet; the computer works in its own.
  static const _timeZone = {'timeZone': ''};

  @override
  Future<void> sendTurn(String text, {List<Uint8List> photos = const [], void Function(double sent)? onProgress}) =>
      _guarded(() async {
        final session = _connected;
        final attached = await _attach(session, AttachmentKind.photo, photos, onProgress);
        await session.request({'type': 'send', 'text': text, ..._timeZone, if (photos.isNotEmpty) 'photos': attached});
      });

  @override
  Future<String> transcribe(AttachmentKind kind, Uint8List sound, {void Function(double sent)? onProgress}) =>
      _guarded(() async {
        final session = _connected;
        final [attached] = await _attach(session, kind, [sound], onProgress);
        return await session.request({'type': 'transcribe', 'attachment': attached, ..._timeZone}) as String;
      });

  @override
  Future<void> installSpeechModel() => _request(const {'type': 'installSpeechModel'});

  @override
  Future<void> discardTranscript() => _request(const {'type': 'discardTranscript'});

  /// Photos or sound are on their way to [_session].
  bool _attaching = false;

  /// Sends [all] ahead of the message they belong to (FR-37); completes with their numbers when the computer has them
  /// whole. When one fails, it forgets the others too: nothing is sent again by itself.
  Future<List<int>> _attach(
    PhoneSession session,
    AttachmentKind kind,
    List<Uint8List> all,
    void Function(double sent)? onProgress,
  ) async {
    if (all.isEmpty) return const [];
    if (_attaching) throw BridgeFailure.unexpected;
    final size = all.fold(0, (sum, data) => sum + data.length);
    final numbers = <int>[];
    var before = 0;
    void tell(int bytes) => onProgress?.call((before + bytes) / size);
    _attaching = true;
    try {
      tell(0);
      for (final data in all) {
        numbers.add(await session.attach(kind, data, onProgress: tell));
        before += data.length;
        tell(0);
      }
      return numbers;
    } on BridgeFailure catch (failure) {
      if (failure != BridgeFailure.stopped) session.dropAttachments();
      rethrow;
    } finally {
      _attaching = false;
    }
  }

  @override
  Future<void> stopTurn() => _guarded(() async {
    // Nothing was asked yet: what is on its way fails with [BridgeFailure.stopped].
    if (_attaching) return _connected.dropAttachments();
    await _connected.request(const {'type': 'stop'});
  });

  @override
  Future<void> decide(String token, {required bool confirm}) =>
      _request({'type': 'decide', 'token': token, 'confirm': confirm});

  @override
  Future<void> pay(String token, {required String method, required bool advance}) => _request({
    'type': 'decide',
    'token': token,
    'confirm': true,
    'payment': {'method': method, 'advance': advance},
  });

  @override
  Future<void> undo(String token) => _request({'type': 'undo', 'token': token});

  @override
  Future<void> recheck(String token) => _request({'type': 'recheck', 'token': token});

  @override
  Future<void> retryTurn() => _request(const {'type': 'retry'});

  @override
  Future<void> newConversation() => _request(const {'type': 'newConversation'});

  @override
  Future<ConversationPage> conversations({ListedConversation? after}) async => await _request({
    'type': 'conversations',
    'after': after == null ? null : {'updatedAt': after.updatedAt.millisecondsSinceEpoch, 'id': after.id},
  }) as ConversationPage;

  @override
  Future<void> suggestions(void Function(List<Suggestion> suggestions) onRead) =>
      _guarded(() => _connected.suggestions(onRead));

  @override
  Future<void> openConversation(String id) => _request({'type': 'open', 'conversation': id});

  @override
  Future<HistoryPart> messagesBefore(String id, int before) async =>
      await _request({'type': 'messages', 'conversation': id, 'before': before}) as HistoryPart;

  @override
  Future<void> deleteConversation(String id) => _request({'type': 'delete', 'conversation': id});

  @override
  Future<void> sendFile(
    String name,
    int size,
    FileReader content, {
    void Function()? onAccepted,
    void Function(int bytes)? onProgress,
  }) => _guarded(() => _connected.sendFile(name, size, content, onAccepted: onAccepted, onProgress: onProgress));

  @override
  Future<void> stopSending() => _guarded(() async => _session?.stopSending());

  @override
  Future<void> takeFile(int file, FileWriter target, {void Function(int bytes)? onProgress}) => _guarded(() async {
    final session = _session;
    if (session == null) {
      await target.discard();
      throw BridgeFailure.unexpected;
    }
    await session.takeFile(file, target, onProgress: onProgress);
  });

  @override
  Future<void> declineFile(int file) => _guarded(() async => _session?.declineFile(file));

  @override
  Future<void> stopTaking() => _guarded(() async => _session?.stopTaking());

  @override
  Future<void> forgetConversation() => _guarded(() async => _session?.forgetConversation());

  @override
  Future<QrRequestOutcome> requestQr(String computerId) => _guarded(() async {
    try {
      await _scanner.request(_addresses, computerId);
      return QrRequestOutcome.shown;
    } on NoCode catch (reason) {
      switch (reason) {
        case NoCode.busy:
          return QrRequestOutcome.busy;
        case NoCode.unknownPhone:
          // The list learns it first, so the next tap does not ask that computer again.
          await _check();
          return QrRequestOutcome.loginFirst;
        case NoCode.unavailable:
          // The list without it comes first: the screen says it was refreshed (FR-10).
          await _check();
          return QrRequestOutcome.unavailable;
        case NoCode.failed:
          throw BridgeFailure.unexpected;
      }
    }
  });

  @override
  Future<QrSubmitOutcome> submitQr(String scannedText) => _guarded(() async {
    switch (await _scanner.submit(scannedText)) {
      case ScannedForeign():
        return const QrWrongComputer();
      case ScannedClosed(:final reason):
        return QrRejected(reason ?? (throw BridgeFailure.unexpected));
      case ScannedConnected(:final loggedIn):
        // An earlier session ends before the new one starts (MC-10).
        _session?.disconnect();
        return QrConnected(_open(loggedIn));
    }
  });

  @override
  Future<void> closeQr() => _guarded(() async => _scanner.close());

  @override
  Stream<QrCloseReason> get qrClosed => _qrClosed.stream;

  /// Any other error becomes a general one, without its text (MC-4).
  static Future<T> _guarded<T>(Future<T> Function() work) async {
    try {
      return await work();
    } on BridgeFailure {
      rethrow;
    } catch (_) {
      throw BridgeFailure.unexpected;
    }
  }
}
