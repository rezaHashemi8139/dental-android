// One connected session: carries requests to the computer and hands what comes back to the screens, until either side ends
// it. A dropped link does not end it: while the app is on screen the session comes back by itself, for as long as it takes
// (FR-19), with a secret that lives only here. After an end nothing of it reaches the screens any more (MC-10).
import 'dart:async';
import 'dart:math';
import 'dart:typed_data';

import '../../platform/elapsed_clock.dart';
import '../assistant_models.dart';
import '../bridge_client.dart';
import '../bridge_json.dart';
import 'computers.dart';
import 'file_transfer.dart';
import 'link.dart';
import 'link_error.dart';

const _pingEvery = Duration(seconds: 10);

/// The computer answers every ping: silent this long, the link is gone.
const _silenceLimit = Duration(seconds: 30);

/// Back on screen, the link has this long to prove that it still works.
const proofTime = Duration(seconds: 3);

/// A file chosen while Android had cut the network waits this long for the link.
const _linkTime = Duration(seconds: 20);

/// How often a quiet link looks at the clock.
const _poll = Duration(milliseconds: 500);
const _frameTime = Duration(seconds: 15);

/// After this long in the background the link is closed: it would only cost battery. Android cuts it anyway.
const hiddenLimit = Duration(seconds: 120);

/// The longest wait between two tries to come back; the first one is at once.
const _maxWait = Duration(seconds: 5);

/// Refusing the resume secret; the older one may still work (RC-5).
const _lost = 'mobile.ended.lost';

/// The computer never got it, so nothing was done (FR-121).
const notArrived = BridgeFailure('mobile.errors.notArrived');

/// Looks for the session's computer at these addresses, the first being where it was last.
typedef Reach = Future<Reached> Function(List<Address> addresses);

/// The frames that answer a request; the computer sends them again to a phone that comes back.
const _answers = {'transcript', 'done', 'failed'};

/// What only shows something: asked again by whoever still wants it.
const _reading = {'conversations', 'messages', 'suggestions', 'open', 'delete', 'dropAttachments'};

/// What needs a conversation on the computer, and starts one when there is none.
const _startsConversation = {'send', 'transcribe'};

/// Whoever waits for the end of a request, and what it read so far.
class _Asked {
  _Asked({this.onProgress, this.onSuggestions});

  final Completer<Object?> _end = Completer();
  final void Function(int bytes)? onProgress;
  final void Function(List<Suggestion> suggestions)? onSuggestions;
  Object? read;

  Future<Object?> get end => _end.future;

  void done() => _end.complete(read);

  void fail(BridgeFailure failure) => _end.completeError(failure);
}

class _Pending {
  const _Pending(this.id, this.asked, {required this.reads, this.then});

  final int id;

  /// Null: asked by this session.
  final _Asked? asked;
  final bool reads;

  /// The first message, for the conversation this request starts.
  final Json? then;
}

/// A photo or recording on its way.
class _Upload {
  _Upload(this.id, this.data);

  /// The request that announced it.
  final int id;
  final Uint8List data;
  int sent = 0;
  int received = 0;

  /// The next piece, unless enough are on their way.
  Uint8List? nextPiece() {
    if (sent == data.length || sent - received >= piecesAhead * pieceBytes) return null;
    final start = sent;
    sent = min(start + pieceBytes, data.length);
    return Uint8List.sublistView(data, start, sent);
  }
}

/// The computer's `connected` frame. Reading a frame of another shape throws.
class _Connected {
  _Connected(Json json)
    : secret = json['resumeSecret'],
      resumed = json['resumed'],
      lastSeq = json['lastSeq'],
      lastRequest = json['lastRequest'],
      running = {...(json['running'] as List).cast<int>()},
      status = _Status(json),
      suggests = json['suggestions'] ?? false,
      fileOffer = switch (json['fileOffer']) {
        null => null,
        final Json offer => FileOffered(offer['file'], name: offer['name'], size: offer['size']),
        _ => throw const LinkRefused('invalid offer'),
      },
      conversation = conversationFrom(json['conversation'], mayCreatePatients: json['canCreatePatients']);

  final String secret;

  /// The phone keeps its screen, and the frames it missed follow. Otherwise it shows [conversation].
  final bool resumed;

  /// The last numbered frame that [conversation] or the phone's screen has already.
  final int lastSeq;

  /// The last request the computer took from this phone, 0 for none, and those of them not ended yet.
  final int lastRequest;
  final Set<int> running;
  final _Status status;

  /// Whether the computer answers a request for suggestions; an older one would close the link.
  final bool suggests;

  /// The computer's file that still waits for an answer.
  final FileOffered? fileOffer;
  final ConversationView? conversation;
}

class _Status {
  _Status(Json json)
    : offline = json['offline'],
      mayCreatePatients = json['canCreatePatients'],
      media = mediaFrom(json);

  final bool offline;
  final bool mayCreatePatients;
  final MediaAccess media;
}

class PhoneSession {
  /// Serves the link of [loggedIn] from now on. [hiddenSince]: the app is in the background already, since then by [clock].
  /// Throws, with the link closed, when the computer's answer has another shape.
  factory PhoneSession(
    LoggedIn loggedIn, {
    required ElapsedClock clock,
    required Reach reach,
    required void Function(PhoneSession session) onLink,
    required void Function(PhoneSession session) onEnd,
    Duration? hiddenSince,
  }) {
    try {
      final connected = _Connected(loggedIn.connected);
      return PhoneSession._(loggedIn.computer, connected, clock, reach, onLink, onEnd, hiddenSince);
    } catch (_) {
      loggedIn.computer.link.destroy();
      throw BridgeFailure.unexpected;
    }
  }

  PhoneSession._(
    OpenComputer computer,
    _Connected connected,
    this._clock,
    this._reach,
    this._onLink,
    this._onEnd,
    this._hiddenSince,
  ) : _addresses = [computer.address],
      _link = computer.link,
      _secret = connected.secret,
      _lastSeq = connected.lastSeq,
      _mayCreatePatients = connected.status.mayCreatePatients,
      _suggests = connected.suggests,
      _conversation = _idOf(connected.conversation) {
    session = Session(
      events: _events.stream,
      fullName: computer.certificate.fullName,
      hostname: computer.hostname,
      media: connected.status.media,
      conversation: connected.conversation,
      computerOffline: connected.status.offline,
      isDemo: computer.certificate.isDemo,
    );
    unawaited(_serve(computer.link));
  }

  final ElapsedClock _clock;
  final Reach _reach;

  /// [reconnecting] changed.
  final void Function(PhoneSession session) _onLink;

  /// The session is over, however it ended. Called once.
  final void Function(PhoneSession session) _onEnd;

  /// What the screens get of it.
  late final Session session;
  final _events = StreamController<SessionEvent>();
  bool _over = false;

  /// Null while the link is down.
  Link? _link;

  /// The conversation on screen; null until the first message starts one.
  String? _conversation;
  bool _mayCreatePatients;
  bool _suggests;

  /// The number of the last request sent; the computer knows them by it, on every link.
  int _lastRequest = 0;

  /// Requests without an answer yet, in the order they were sent.
  List<_Pending> _pending = [];

  /// Those of an earlier link that ended meanwhile: whatever is kept of them comes before the next pong.
  List<int> _settling = [];

  /// What is on its way to the computer, one at a time.
  _Upload? _upload;

  /// Files on their way, one in each direction. They end with their link.
  late final _outgoing = OutgoingFile();
  late final _incoming = IncomingFile(_events.add);

  /// Completed when the colleague stops a file that waits for the link.
  Completer<void>? _sendWaits;
  Completer<void>? _takeWaits;

  /// For the next link, and the one before it until the computer proved that it counts no more (RC-5).
  String _secret;
  String? _olderSecret;

  /// The last numbered frame.
  int _lastSeq;

  /// The screens dropped what they showed: no events until the conversation came anew.
  bool _needsConversation = false;
  Duration? _hiddenSince;

  /// Back on screen: the link must prove itself.
  bool _probe = false;

  /// It was asked to, and has not answered yet.
  bool _proving = false;

  /// Something changed that is worth a try at once.
  bool _woken = false;
  List<Address> _addresses;
  Completer<void> _change = Completer();

  bool get reconnecting => !_over && _link == null;

  // What the screens ask.

  /// Sends a request; completes with what it read when it ended or waits for a card's button. Throws [BridgeFailure].
  Future<Object?> request(Json frame) {
    final asked = _Asked();
    if (_startsConversation.contains(frame['type']) && _conversation == null) {
      _ask(asked, const {'type': 'newConversation'}, then: frame);
    } else {
      _ask(asked, frame);
    }
    return asked.end;
  }

  /// See [BridgeClient.suggestions].
  Future<void> suggestions(void Function(List<Suggestion> suggestions) onRead) async {
    if (!_suggests) return;
    final asked = _Asked(onSuggestions: onRead);
    _ask(asked, const {'type': 'suggestions'});
    await asked.end;
  }

  /// Sends a photo or recording ahead of the message it belongs to, one at a time; completes with the number that the message
  /// names it by. It never survives its link: the colleague sends again.
  Future<int> attach(AttachmentKind kind, Uint8List data, {void Function(int bytes)? onProgress}) async {
    if (_over || _upload != null) throw BridgeFailure.unexpected;
    final link = _link;
    if (link == null) throw notArrived;
    final asked = _Asked(onProgress: onProgress);
    final id = _number(asked, reads: true);
    _upload = _Upload(id, data);
    link.send({'id': id, 'type': 'attach', 'kind': kind.name, 'size': data.length});
    _sendPieces(link);
    await asked.end;
    return id;
  }

  /// The colleague stopped, or a part of the message failed: the computer forgets what was attached. The attachment on its
  /// way fails with [BridgeFailure.stopped].
  void dropAttachments() {
    if (_upload case _Upload(:final id)) _answered(id)?.asked?.fail(BridgeFailure.stopped);
    _ask(null, const {'type': 'dropAttachments'});
  }

  /// See [BridgeClient.sendFile].
  Future<void> sendFile(
    String name,
    int size,
    FileReader content, {
    void Function()? onAccepted,
    void Function(int bytes)? onProgress,
  }) async {
    if (_over || _outgoing.isBusy || _sendWaits != null) throw BridgeFailure.unexpected;
    var link = _provenLink;
    if (link == null) {
      final stopped = _sendWaits = Completer();
      try {
        link = await _linkBack(stopped);
      } finally {
        _sendWaits = null;
      }
      if (link == null) throw fileBroken;
    }
    final asked = _Asked(onProgress: onProgress);
    final id = _number(asked, reads: true);
    _outgoing.start(id, size, content, link, onAccepted: onAccepted, onUnreadable: () => _stopSending(fileUnreadable));
    link.send({'id': id, 'type': 'sendFile', 'name': name, 'size': size});
    await asked.end;
  }

  /// See [BridgeClient.stopSending].
  void stopSending() {
    if (_sendWaits case final waits?) return _stop(waits);
    _stopSending(BridgeFailure.stopped);
  }

  void _stopSending(BridgeFailure why) {
    final id = _outgoing.request;
    if (id == null) return;
    _link?.send({'type': 'stopFile', 'request': id});
    _answered(id)?.asked?.fail(why);
  }

  /// See [BridgeClient.takeFile].
  Future<void> takeFile(int file, FileWriter target, {void Function(int bytes)? onProgress}) async {
    var link = _provenLink;
    if (link == null) {
      final stopped = _takeWaits = Completer();
      try {
        link = await _linkBack(stopped);
      } on BridgeFailure {
        declineFile(file);
        await IncomingFile.discard(target);
        rethrow;
      } finally {
        _takeWaits = null;
      }
    }
    await _incoming.take(file, target, link, onProgress);
  }

  /// See [BridgeClient.declineFile].
  void declineFile(int file) => _incoming.decline(file, _link);

  /// See [BridgeClient.stopTaking].
  void stopTaking() {
    if (_takeWaits case final waits?) return _stop(waits);
    _incoming.stop();
  }

  static void _stop(Completer<void> waits) {
    if (!waits.isCompleted) waits.complete();
  }

  /// The link, unless Android may have cut it without a word.
  Link? get _provenLink => _hiddenSince != null || _probe || _proving ? null : _link;

  /// Android cuts the network while one of its own screens covers the app: the link after that, null when it does not come
  /// back soon. Throws [BridgeFailure.stopped] once [stopped] completes.
  Future<Link?> _linkBack(Completer<void> stopped) async {
    final started = Stopwatch()..start();
    while (_provenLink == null && !_over && !stopped.isCompleted) {
      final left = _linkTime - started.elapsed;
      if (left <= Duration.zero) return null;
      await Future.any([_change.future, stopped.future]).timeout(left, onTimeout: () {});
    }
    if (stopped.isCompleted) throw BridgeFailure.stopped;
    return _provenLink;
  }

  /// The app went to the background or came back.
  void setVisible({required bool visible}) {
    _hiddenSince = visible ? null : _clock();
    _probe = _woken = visible;
    _changed();
  }

  /// Where computers were found on the network now: this one may have another address.
  void setAddresses(List<Address> found) {
    final home = _addresses.first;
    _addresses = [home, ...found.where((address) => address != home)];
    _woken = true;
    _changed();
  }

  /// The screens dropped everything they showed: the conversation comes anew, on this link or with the next one.
  void forgetConversation() {
    _needsConversation = true;
    if (_link != null) _readConversation();
  }

  /// Ends the session without telling the screens, which asked for it.
  void disconnect() => _end(null);

  // The end.

  void _end(EndReason? reason) {
    if (_over) return;
    _over = true;
    if (reason != null) _events.add(SessionEnded(reason));
    unawaited(_events.close());
    final waiting = _pending;
    _pending = [];
    _settling = [];
    _upload = null;
    _outgoing.clear();
    _incoming.end();
    _secret = '';
    _olderSecret = null;
    final link = _link;
    _link = null;
    if (link != null) unawaited(link.closeAfter(_goodbye));
    _changed();
    _onEnd(this);
    for (final request in waiting) {
      request.asked?.fail(BridgeFailure.unexpected);
    }
  }

  static const _goodbye = {'id': 0, 'type': 'disconnect'};

  // Requests.

  /// The number of a request that goes out now.
  int _number(_Asked? asked, {required bool reads, Json? then}) {
    _pending.add(_Pending(++_lastRequest, asked, reads: reads, then: then));
    return _lastRequest;
  }

  void _ask(_Asked? asked, Json frame, {Json? then}) {
    if (_over) return asked?.fail(BridgeFailure.unexpected);
    final link = _link;
    if (link == null) return asked?.fail(notArrived);
    final id = _number(asked, reads: _reading.contains(frame['type']), then: then);
    link.send({'id': id, ...frame});
  }

  void _ping() => _link?.send(const {'id': 0, 'type': 'ping'});

  void _sendPieces(Link link) {
    final upload = _upload;
    if (upload == null) return;
    for (var piece = upload.nextPiece(); piece != null; piece = upload.nextPiece()) {
      link.sendPiece(upload.id, piece);
    }
  }

  /// The computer has [bytes] of the attachment of request [request].
  void _received(int request, int bytes) {
    if (_outgoing.request == request) {
      _outgoing.received(bytes);
      _asked(request)?.onProgress?.call(bytes);
      return;
    }
    final upload = _upload;
    if (upload == null || upload.id != request) return;
    upload.received = min(bytes, upload.sent);
    if (_link case final link?) _sendPieces(link);
    _asked(request)?.onProgress?.call(bytes);
  }

  _Asked? _asked(int request) => _pending.where((pending) => pending.id == request).firstOrNull?.asked;

  /// Takes a request out that has its answer now; null when it had one.
  _Pending? _answered(int request) {
    if (_upload?.id == request) _upload = null;
    if (_outgoing.request == request) _outgoing.clear();
    final index = _pending.indexWhere((pending) => pending.id == request);
    return index < 0 ? null : _pending.removeAt(index);
  }

  /// Request [request] is done; the first message goes into the conversation it started.
  void _settle(int request) {
    final pending = _answered(request);
    if (pending?.then case final firstMessage?) {
      _ask(pending!.asked, firstMessage);
    } else {
      pending?.asked?.done();
    }
  }

  // The conversation.

  static String? _idOf(ConversationView? conversation) =>
      conversation?.state == ConversationState.gone ? null : conversation?.id;

  /// Asks for the conversation on screen again; without one there is nothing to wait for.
  void _readConversation() {
    if (_conversation case final conversation?) {
      _ask(null, {'type': 'open', 'conversation': conversation});
    } else {
      _show(null);
    }
  }

  void _show(ConversationView? conversation) {
    _conversation = _idOf(conversation);
    _needsConversation = false;
    _events.add(ConversationOpened(conversation));
  }

  void _tellStatus(_Status status) {
    _mayCreatePatients = status.mayCreatePatients;
    _events
      ..add(ComputerOfflineChanged(offline: status.offline))
      ..add(MediaAccessChanged(status.media));
  }

  // The links.

  Future<void> _serve(Link link) async {
    EndReason reason;
    try {
      reason = await _serveLinks(link);
    } catch (_) {
      reason = EndReason.linkLost;
    }
    _end(reason);
  }

  /// Reads links until the session is over; returns why.
  Future<EndReason> _serveLinks(Link link) async {
    while (true) {
      final reason = await _serveLink(link);
      if (reason != null) return reason;
      _linkDropped(link);
      final (next, over) = await _comeBack();
      if (next == null) return over;
      link = next;
    }
  }

  /// Reads one link; null when it dropped.
  Future<EndReason?> _serveLink(Link link) async {
    var pinged = _clock(), heard = pinged;
    Duration? mustAnswerBy;
    while (true) {
      if (_over) return EndReason.linkLost;
      // A file on its way goes on, as long as Android lets it.
      final transfers = _outgoing.isMoving || _incoming.isMoving;
      if (_hiddenSince case final since? when !transfers && _clock() - since >= hiddenLimit) return null;
      final probe = _probe;
      _probe = false;
      if (probe) {
        mustAnswerBy = _clock() + proofTime;
        _proving = true;
      }
      if (probe || _clock() - pinged >= _pingEvery) {
        _ping();
        pinged = _clock();
      }
      try {
        // First what arrived while the phone slept: it may say why the session ended.
        if (!await link.wait(_poll)) {
          final now = _clock();
          if (now - heard > _silenceLimit || (mustAnswerBy != null && now >= mustAnswerBy)) return null;
          continue;
        }
        final incoming = await link.receiveAny(_frameTime);
        if (_over) return EndReason.linkLost;
        heard = _clock();
        mustAnswerBy = null;
        if (_proving) {
          _proving = false;
          _changed();
        }
        switch (incoming) {
          case IncomingPiece(:final file, :final bytes):
            _incoming.piece(file, bytes);
          case IncomingFrame(:final json):
            if (_take(json) case final reason?) return reason;
        }
      } on LinkBroken {
        return null;
      } catch (_) {
        // Not a frame this app knows: it must not come again.
        _needsConversation = true;
        return null;
      }
    }
  }

  /// Handles one frame; the reason when it ends the session. Throws when it has another shape.
  EndReason? _take(Json frame) {
    final String type = frame['type'];
    final int? seq = frame['seq'];
    if (seq != null) {
      // Answers may come twice; the first one settles the request.
      if (seq <= _lastSeq && !_answers.contains(type)) return null;
      _lastSeq = max(_lastSeq, seq);
    }
    switch (type) {
      case 'assistant':
        if (!_needsConversation && _conversation != null && frame['conversation'] == _conversation) {
          _events.add(AssistantUpdate(eventFrom(frame['event'], mayCreatePatients: _mayCreatePatients)));
        }
      case 'conversation':
        _show(conversationFrom(frame, mayCreatePatients: _mayCreatePatients));
      case 'conversations':
        final page = pageFrom(frame);
        _asked(frame['request'])?.read = page;
      case 'messages':
        final part = partFrom(frame);
        _asked(frame['request'])?.read = part;
      case 'suggestions':
        final suggestions = suggestionsFrom(frame);
        _asked(frame['request'])?.onSuggestions?.call(suggestions);
      case 'transcript':
        final String text = frame['text'];
        _asked(frame['request'])?.read = text;
      case 'done':
        _settle(frame['request']);
      case 'failed':
        final failure = failureFrom(frame['message']);
        final pending = _answered(frame['request']);
        if (pending == null) return null;
        if (pending.asked case final asked?) {
          asked.fail(failure);
        } else {
          // What the session itself asked for: the next link starts afresh.
          _needsConversation = true;
          _link?.destroy();
        }
      case 'connectivity':
        _tellStatus(_Status(frame));
      case 'received':
        _received(frame['request'], frame['bytes']);
      case 'fileAccepted':
        final int request = frame['request'];
        if (_outgoing.request == request) _outgoing.accepted();
      case 'fileOffer':
        _incoming.offered(frame['file'], frame['name'], frame['size']);
      case 'fileWithdrawn':
        _incoming.withdrawn(frame['file'], failureFrom(frame['message']));
      case 'ended':
        return _endReason(_keyOf(frame));
      case 'pong':
        _olderSecret = null;
        final settled = _settling;
        _settling = [];
        settled.forEach(_settle);
      // Before a session only.
      case 'welcome' || 'qrShown' || 'refused' || 'connected':
        return EndReason.linkLost;
      default:
        throw const LinkRefused('unknown frame');
    }
    return null;
  }

  static String? _keyOf(Json frame) => switch (frame['message']) {
    {'key': final String key} => key,
    _ => null,
  };

  static EndReason _endReason(String? key) => switch (key) {
    'mobile.ended.locked' => EndReason.computerSessionEnded,
    'mobile.ended.replaced' => EndReason.replaced,
    'mobile.ended.byComputer' => EndReason.byComputer,
    'mobile.errors.roleNotAllowed' => EndReason.roleRemoved,
    _ => EndReason.linkLost,
  };

  void _linkDropped(Link link) {
    link.destroy();
    if (_over) return;
    _link = null;
    _proving = false;
    final reads = _pending.where((pending) => pending.reads).toList();
    _pending = _pending.where((pending) => !pending.reads).toList();
    final uploading = _upload?.id, sending = _outgoing.request;
    _upload = null;
    _outgoing.clear();
    _events.add(const LinkChanged(reconnecting: true));
    _incoming.linkDropped();
    _onLink(this);
    for (final read in reads) {
      // The message of an attachment was not sent yet.
      read.asked?.fail(
        read.id == uploading
            ? notArrived
            : read.id == sending
            ? fileBroken
            : BridgeFailure.unexpected,
      );
    }
  }

  /// Tries to come back until it works or the session is over, only while the app is on screen.
  Future<(Link?, EndReason)> _comeBack() async {
    var wait = Duration.zero;
    var others = 0;
    while (true) {
      await _pause(wait);
      if (_over) return (null, EndReason.linkLost);
      switch (await _reach(_addresses)) {
        case ReachedOpen(:final computer):
          final (link, over) = await _resume(computer);
          if (link != null) return (link, EndReason.linkLost);
          if (over != null) return (null, over);
          others = 0;
        case ReachedOther():
          // Asked twice: the network's records of a computer with a new address may come a moment later.
          if (++others == 2) return (null, EndReason.computerSessionEnded);
        case ReachedNobody():
          others = 0;
      }
      wait += const Duration(seconds: 1);
      if (wait > _maxWait) wait = _maxWait;
    }
  }

  void _changed() {
    final change = _change;
    _change = Completer();
    change.complete();
  }

  /// Waits [wait], or less when something changes, and in any case until the app is on screen.
  Future<void> _pause(Duration wait) async {
    final started = Stopwatch()..start();
    while (!_woken && !_over && started.elapsed < wait) {
      await _change.future.timeout(wait - started.elapsed, onTimeout: () {});
    }
    while (_hiddenSince != null && !_over) {
      await _change.future;
    }
    _woken = false;
  }

  /// Shows the secret on a new link to the session's computer: the link when the session is back, why when it is over,
  /// neither to try again.
  Future<(Link?, EndReason?)> _resume(OpenComputer computer) async {
    final link = computer.link;
    var back = false;
    try {
      if (_over) return (null, EndReason.linkLost);
      link.send({'type': 'resume', 'secret': _secret, 'lastSeq': _needsConversation ? null : _lastSeq});
      final answer = await link.receive(_frameTime);
      if (answer['type'] == 'connected') {
        final connected = _Connected(answer);
        back = true;
        if (_over) {
          // The colleague disconnected meanwhile.
          unawaited(link.closeAfter(_goodbye));
          return (null, EndReason.linkLost);
        }
        _resumed(computer.address, link, connected);
        return (link, null);
      }
      if (_over) return (null, EndReason.linkLost);
      if (answer['type'] != 'refused') return (null, null);
      final key = _keyOf(answer);
      final older = _olderSecret;
      if (key != _lost || older == null) return (null, _endReason(key));
      _secret = older;
      _olderSecret = null;
      return (null, null);
    } catch (_) {
      return (null, null);
    } finally {
      if (!back) link.destroy();
    }
  }

  void _resumed(Address address, Link link, _Connected connected) {
    _olderSecret = _secret;
    _secret = connected.secret;
    _suggests = connected.suggests;
    _addresses = [address, ..._addresses.where((known) => known != address)];
    _probe = false;
    if (!connected.resumed) _lastSeq = connected.lastSeq;
    final lost = _pending.where((pending) => pending.id > connected.lastRequest).toList();
    _pending = _pending.where((pending) => pending.id <= connected.lastRequest).toList();
    _settling = [
      for (final pending in _pending)
        if (!connected.running.contains(pending.id)) pending.id,
    ];
    _link = link;
    // These never reached the computer, so nothing was done; never sent again by itself.
    for (final pending in lost) {
      pending.asked?.fail(notArrived);
    }
    if (!connected.resumed) {
      _show(connected.conversation);
    } else if (_needsConversation) {
      // Dropped while this link was opening.
      _readConversation();
    }
    _tellStatus(connected.status);
    _events.add(const LinkChanged(reconnecting: false));
    _incoming.resumed(connected.fileOffer, link);
    _onLink(this);
    _changed();
    // Proves that the new secret arrived: the old one counts no more.
    _ping();
  }
}
