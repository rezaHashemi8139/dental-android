import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'assistant_models.dart';
import 'bridge_client.dart';
import 'bridge_json.dart';
import 'computer_finder.dart';
import 'rust/api.dart' as rust;
import 'rust/frb_generated.dart';

/// The real client: the Rust code in rust/ makes every connection and every check, this class keeps the screens told.
class RustBridgeClient implements BridgeClient {
  RustBridgeClient({ComputerFinder? finder, Future<void> Function()? load})
    : _finder = finder ?? PresenceFinder(),
      _load = load ?? _loadLibrary {
    _show(const Discovery(DiscoveryStatus.searching));
    unawaited(_startSearch());
  }

  static const _checkEvery = Duration(seconds: 10);

  /// Presence records take a moment to arrive; before that "no computer" would be wrong.
  static const _firstAnswers = Duration(seconds: 4);

  final ComputerFinder _finder;
  final Future<void> Function() _load;
  late final Future<void> _ready = _load();

  final _states = StreamController<Discovery>();

  /// The last answer that is on screen; null while it says "searching".
  String? _shown;
  Timer? _checks;
  bool _checking = false;
  DateTime _searchStart = DateTime.now();

  /// Grows whenever the search starts or stops, so an answer of an earlier one is dropped.
  int _search = 0;
  bool _visible = true;
  bool _loggingIn = false;

  /// The code on a computer's screen while the scanner is open (its number in Rust).
  int? _code;
  final _qrClosed = StreamController<QrCloseReason>.broadcast();
  _Link? _link;

  /// The app's visibility reaches Rust in order.
  Future<void> _visibility = Future.value();

  static Future<void> _loadLibrary() async {
    await RustLib.init();
    rust.prepare();
  }

  @override
  Stream<Discovery> get discovery => _states.stream;

  void _show(Discovery state) => _states.add(state);

  @override
  Future<void> searchAgain() async {
    if (_link != null) return;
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
    if (_checking || _loggingIn || _code != null || _link != null || !_visible) return;
    final addresses = _finder.addresses;
    if (addresses.isEmpty && DateTime.now().difference(_searchStart) < _firstAnswers) return;
    _checking = true;
    final search = _search;
    try {
      await _ready;
      final answer = await rust.search(addresses: addresses);
      if (search != _search || _loggingIn || answer == _shown) return;
      final state = discoveryFrom(jsonDecode(answer));
      _shown = answer;
      _show(state);
    } catch (_) {
      if (search == _search && _shown != '') {
        _shown = '';
        _show(const Discovery(DiscoveryStatus.noComputer));
      }
    } finally {
      _checking = false;
      // The search started again or a computer appeared while the others were asked.
      if (search != _search || !_same(addresses, _finder.addresses)) unawaited(_check());
    }
  }

  static bool _same(List<String> a, List<String> b) => a.length == b.length && a.toSet().containsAll(b);

  @override
  Future<void> setVisible({required bool visible}) {
    _visible = visible;
    final told = _visibility.then(
      (_) => _guarded(() async {
        await _ready;
        await rust.setVisible(visible: visible);
      }),
    );
    _visibility = told.catchError((Object _) {});
    if (_link case final link?) {
      unawaited(_seek(link));
    } else {
      unawaited(visible ? _startSearch() : _stopSearch());
    }
    return told;
  }

  /// Looks for the computer of [link] while its link is down: its address may have changed.
  Future<void> _seek(_Link link) async {
    bool wanted() => _link == link && link.reconnecting && _visible;
    try {
      if (wanted()) {
        await _finder.start(
          () => unawaited(
            rust.foundAddresses(number: link.number, addresses: _finder.addresses).catchError((Object _) {}),
          ),
        );
      }
      // Also when it came back while the search started.
      if (_link == link && !wanted()) await _finder.stop();
    } catch (_) {
      // It is still tried where it was last.
    }
  }

  @override
  Future<ConnectOutcome> login(String username, String password) => _guarded(() async {
    _loggingIn = true;
    try {
      await _ready;
      // The session of before, if any, ends first (MC-10).
      _link?.close();
      final Json answer = jsonDecode(
        await rust.login(addresses: _finder.addresses, username: username, password: password),
      );
      if (answer['refused'] case final Json refused) return refusedFrom(refused);
      return Connected(_open(answer['connected']));
    } finally {
      _loggingIn = false;
    }
  });

  Session _open(Json connected) {
    final link = _link = _Link(connected, onLink: _seek, onClosed: _closed);
    unawaited(_stopSearch());
    return link.session;
  }

  void _closed(_Link link) {
    if (_link != link) return;
    _link = null;
    _shown = null;
    _show(const Discovery(DiscoveryStatus.searching));
    if (_visible) unawaited(_startSearch());
  }

  @override
  Future<void> disconnect(Session session) async {
    final link = _link;
    if (link == null || !identical(link.session, session)) return;
    link.close();
    await _guarded(() => rust.disconnect(number: link.number));
  }

  /// What it reads, if anything.
  Future<Object?> _request(rust.RequestKind kind, {String value = '', bool confirm = false, int at = 0}) =>
      _guarded(() async {
        final link = _link;
        if (link == null) throw BridgeFailure.unexpected;
        return link.request(kind, value, confirm, at);
      });

  /// Photos and sound wait for the computer's side: until then it reports that it takes none ([MediaAccess]), so neither
  /// of these is reached with them. Then: [attach] each, and name them in the request.
  @override
  Future<void> sendTurn(
    String text, {
    List<Uint8List> photos = const [],
    void Function(double sent)? onProgress,
  }) async {
    if (photos.isNotEmpty) throw BridgeFailure.unexpected;
    await _request(rust.RequestKind.send, value: text);
  }

  @override
  Future<String> transcribe(AttachmentKind kind, Uint8List sound, {void Function(double sent)? onProgress}) async =>
      throw BridgeFailure.unexpected;

  @override
  Future<void> discardTranscript() async {}

  /// Sends a photo or recording ahead of the message it belongs to (FR-37), one at a time; completes when the computer
  /// has all of it. [onProgress] gets the bytes that arrived so far. Fails when the link drops: the computer then has
  /// nothing of it, and nothing is sent again.
  Future<void> attach(AttachmentKind kind, Uint8List data, {void Function(int bytes)? onProgress}) =>
      _guarded(() async {
        final link = _link;
        if (link == null) throw BridgeFailure.unexpected;
        await link.attach(rust.AttachmentKind.values.byName(kind.name), data, onProgress);
      });

  /// The computer forgets what was attached and not used: the colleague stopped, or a part of the message failed. An
  /// [attach] still on its way fails with [BridgeFailure.stopped].
  Future<void> dropAttachments() => _guarded(() async => _link?.dropAttachments());

  @override
  Future<void> stopTurn() => _request(rust.RequestKind.stop);

  @override
  Future<void> decide(String token, {required bool confirm}) =>
      _request(rust.RequestKind.decide, value: token, confirm: confirm);

  @override
  Future<void> pay(String token, {required String method, required bool advance}) => _guarded(() async {
    final link = _link;
    if (link == null) throw BridgeFailure.unexpected;
    await link.pay(token, method, advance);
  });

  @override
  Future<void> undo(String token) => _request(rust.RequestKind.undo, value: token);

  @override
  Future<void> recheck(String token) => _request(rust.RequestKind.recheck, value: token);

  @override
  Future<void> retryTurn() => _request(rust.RequestKind.retry);

  @override
  Future<void> newConversation() => _request(rust.RequestKind.newConversation);

  @override
  Future<ConversationPage> conversations({ListedConversation? after}) async => await _request(
    rust.RequestKind.conversations,
    value: after?.id ?? '',
    at: after?.updatedAt.millisecondsSinceEpoch ?? 0,
  ) as ConversationPage;

  @override
  Future<void> openConversation(String id) => _request(rust.RequestKind.open, value: id);

  @override
  Future<HistoryPart> messagesBefore(String id, int before) async =>
      await _request(rust.RequestKind.messages, value: id, at: before) as HistoryPart;

  @override
  Future<void> deleteConversation(String id) => _request(rust.RequestKind.delete, value: id);

  @override
  Future<void> forgetConversation() => _guarded(() async {
    if (_link case final link?) await rust.forgetConversation(number: link.number);
  });

  @override
  Future<QrRequestOutcome> requestQr(String computerId) => _guarded(() async {
    await _ready;
    final Json answer = jsonDecode(await rust.requestQr(addresses: _finder.addresses, computer: computerId));
    if (answer['shown'] case final int code) {
      _code = code;
      unawaited(_waitForClose(code));
      return QrRequestOutcome.shown;
    }
    switch (answer['refused']) {
      case 'busy':
        return QrRequestOutcome.busy;
      case 'unavailable':
        // The list without it comes first: the screen says it was refreshed (FR-10).
        await _check();
        return QrRequestOutcome.unavailable;
    }
    throw BridgeFailure.unexpected;
  });

  /// Tells the scanner when the computer closes [code] before anything was scanned (FR-13).
  Future<void> _waitForClose(int code) async {
    Object? reason;
    try {
      reason = jsonDecode(await rust.qrClosed(number: code));
    } catch (_) {
      reason = 'failed';
    }
    if (_code != code || reason == null) return;
    _code = null;
    switch (_closeReason(reason)) {
      case final QrCloseReason reason:
        _qrClosed.add(reason);
      case null:
        _qrClosed.addError(BridgeFailure.unexpected);
    }
  }

  /// Null for a fault or a broken link, which only has the general message.
  static QrCloseReason? _closeReason(Object? reason) => switch (reason) {
    'expired' => QrCloseReason.expired,
    'cancelledOnComputer' => QrCloseReason.cancelledOnComputer,
    _ => null,
  };

  @override
  Future<QrSubmitOutcome> submitQr(String scannedText) => _guarded(() async {
    final code = _code;
    final Json answer = jsonDecode(await rust.submitQr(scanned: scannedText));
    if (answer.containsKey('wrongComputer')) return const QrWrongComputer();
    if (_code == code) _code = null;
    if (answer['connected'] case final Json connected) {
      _link?.close();
      return QrConnected(_open(connected));
    }
    final reason = _closeReason(answer['closed']);
    if (reason == null) throw BridgeFailure.unexpected;
    return QrRejected(reason);
  });

  @override
  Future<void> closeQr() => _guarded(() async {
    _code = null;
    await _ready;
    await rust.closeQr();
  });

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

/// One connected session (MC-1): its events, and its requests that wait for their end.
class _Link {
  _Link(Json connected, {required this.onLink, required this.onClosed})
    : number = connected['session'],
      _mayCreatePatients = connected['canCreatePatients'] {
    session = Session(
      events: _events.stream,
      fullName: connected['fullName'],
      hostname: connected['hostname'],
      media: mediaFrom(connected),
      conversation: conversationFrom(connected['conversation'], mayCreatePatients: _mayCreatePatients),
      computerOffline: connected['offline'],
    );
    _updates = rust
        .sessionUpdates(number: number)
        .listen(_onUpdate, onError: (Object _) => _end(EndReason.linkLost), onDone: () => _end(EndReason.linkLost));
  }

  final int number;
  bool _mayCreatePatients;

  /// [reconnecting] changed.
  final void Function(_Link link) onLink;
  final void Function(_Link link) onClosed;
  late final Session session;
  final _events = StreamController<SessionEvent>();
  late final StreamSubscription<String> _updates;
  final Map<int, Completer<Object?>> _waiting = {};

  /// What the requests in [_waiting] read.
  final Map<int, Object> _read = {};
  int _nextRequest = 1;
  bool reconnecting = false;
  bool _closed = false;

  /// The attachment on its way, and whoever follows it.
  int? _attaching;
  void Function(int bytes)? _onProgress;

  Future<Object?> request(rust.RequestKind kind, String value, bool confirm, int at) =>
      _ask((id) => rust.request(number: number, id: id, kind: kind, value: value, confirm: confirm, at: at));

  Future<void> pay(String token, String method, bool advance) =>
      _ask((id) => rust.pay(number: number, id: id, token: token, method: method, advance: advance));

  Future<Object?> _ask(Future<bool> Function(int id) send) async {
    final id = _nextRequest++;
    final done = _waiting[id] = Completer<Object?>();
    // It may fail before anyone waits for it below.
    done.future.ignore();
    if (!await send(id)) {
      _waiting.remove(id);
      throw BridgeFailure.unexpected;
    }
    return done.future;
  }

  Future<void> attach(rust.AttachmentKind kind, Uint8List data, void Function(int bytes)? onProgress) => _ask((id) {
    _attaching = id;
    _onProgress = onProgress;
    return rust.attach(number: number, id: id, kind: kind, data: data);
  });

  Future<void> dropAttachments() async {
    _waiting.remove(_attaching)?.completeError(BridgeFailure.stopped);
    await rust.dropAttachments(number: number);
  }

  void _onUpdate(String text) {
    if (_closed) return;
    try {
      final Json update = jsonDecode(text);
      switch (update['type']) {
        case 'assistant':
          _events.add(AssistantUpdate(eventFrom(update['event'], mayCreatePatients: _mayCreatePatients)));
        case 'conversation':
          _events.add(
            ConversationOpened(conversationFrom(update['conversation'], mayCreatePatients: _mayCreatePatients)),
          );
        case 'conversations':
          _read[update['request']] = pageFrom(update);
        case 'messages':
          _read[update['request']] = partFrom(update);
        case 'done':
          final int request = update['request'];
          _waiting.remove(request)?.complete(_read.remove(request));
        case 'failed':
          _waiting.remove(update['request'])?.completeError(failureFrom(update['message']));
        case 'link':
          reconnecting = update['reconnecting'];
          _events.add(LinkChanged(reconnecting: reconnecting));
          onLink(this);
        case 'progress':
          if (update['request'] == _attaching) _onProgress?.call(update['bytes']);
        case 'status':
          _mayCreatePatients = update['canCreatePatients'];
          _events
            ..add(ComputerOfflineChanged(offline: update['offline']))
            ..add(MediaAccessChanged(mediaFrom(update)));
        case 'ended':
          _end(EndReason.values.byName(update['reason']));
      }
    } catch (_) {
      _end(EndReason.linkLost);
      unawaited(rust.disconnect(number: number).catchError((Object _) {}));
    }
  }

  void _end(EndReason reason) {
    if (_closed) return;
    _events.add(SessionEnded(reason));
    close();
  }

  /// Nothing of this session is told any more (MC-10).
  void close() {
    if (_closed) return;
    _closed = true;
    unawaited(_updates.cancel());
    unawaited(_events.close());
    for (final request in _waiting.values) {
      request.completeError(BridgeFailure.unexpected);
    }
    _waiting.clear();
    _read.clear();
    onClosed(this);
  }
}
