// The encrypted connection to a computer, over TCP on the clinic network: the phone's side of the desktop's crate
// `phone-protocol` (channel.rs, channel/phone.rs, frames.rs, media.rs, files.rs), bridge version 3.
//
// One-sided: the computer proves who is logged in there with the server's certificate of that colleague's X25519 key; the
// phone proves nothing until it logs in inside the channel. Phone P, computer C, each with a fresh key e, and the
// computer's certified key s_C:
//   1. P -> C: MAGIC || VERSION || e_P
//   2. C -> P: MAGIC || VERSION || READY || e_C || seal(handshake key, certificate of C)
//      (or MAGIC || VERSION || NO_ACCOUNT / OLD_VERSION, and the link closes)
// The handshake key comes from X25519(e_P, e_C) only: it hides the certificate from anyone listening. The channel keys come
// from X25519(e_P, e_C) || X25519(e_P, s_C) with the transcript as the salt, so only the holder of the certificate's private
// key derives them. The computer's first frame, `welcome`, proves it. Frames: a 4-byte big-endian length, then the sealed
// JSON, or a piece of an attachment.
import 'dart:async';
import 'dart:collection';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'certificate.dart';
import 'crypto.dart';
import 'link_error.dart';

typedef Json = Map<String, dynamic>;

/// The bridge protocol's version: a computer of another version is not used (FR-7, AC-59).
const bridgeVersion = 3;

/// The largest frame, sealed: anything bigger is a broken or hostile computer.
const maxFrame = 1 << 20;

/// The answer to the hello.
const maxHandshakeFrame = 4 * 1024;

/// The most bytes of one piece of a photo, recording or file.
const pieceBytes = 256 * 1024;

/// Pieces on their way at the same time: on a slow network a ping or «توقف» waits behind these only.
const piecesAhead = 2;

final _magic = ascii.encode('DMOB');
const _ready = 0;
const _noAccount = 1;
final _handshakeInfo = ascii.encode('dental/phone/v1/handshake');
final _channelInfo = ascii.encode('dental/phone/v1/channel');

/// How a computer answered the phone's hello.
sealed class Answer {
  const Answer();
}

/// The computer holds the key of [certificate], which the server signed: its first frame opened.
class Open extends Answer {
  const Open(this.certificate, this.link, {required this.hostname, required this.mobileAllowed});

  final PeerCertificate certificate;
  final Link link;

  /// The Windows hostname, for display only.
  final String hostname;
  final bool mobileAllowed;
}

/// Nobody is logged in and unlocked there.
class NoAccount extends Answer {
  const NoAccount();
}

class OtherBridgeVersion extends Answer {
  const OtherBridgeVersion(this.version);

  final int version;
}

/// Opens a link on [socket], all of it within [time]: the certificate must verify with [serverKey] and be unexpired at
/// [now] (unix seconds), and the computer must prove its key. The socket is closed unless the answer is [Open].
Future<Answer> connect(Socket socket, {required List<int> serverKey, required int now, required Duration time}) async {
  final frames = FrameSocket(socket);
  Answer? answer;
  try {
    return answer = await _handshake(frames, serverKey, now, Stopwatch()..start(), time);
  } finally {
    if (answer is! Open) frames.destroy();
  }
}

Future<Answer> _handshake(FrameSocket frames, List<int> serverKey, int now, Stopwatch started, Duration time) async {
  final ephemeral = await KeyPair.generate();
  frames.write(
    concat([
      _magic,
      const [bridgeVersion],
      ephemeral.public,
    ]),
  );
  final reply = await frames.read(maxHandshakeFrame, time - started.elapsed);
  final status = _magic.length + 1;
  if (reply.length < status + 1 || !_startsWith(reply, _magic)) throw const LinkRefused('not a computer');
  final version = reply[_magic.length];
  if (version != bridgeVersion) return OtherBridgeVersion(version);
  switch (reply[status]) {
    case _ready:
      break;
    case _noAccount:
      return const NoAccount();
    default:
      throw const LinkRefused('unknown answer');
  }
  const start = 6, end = start + keyLength;
  if (reply.length < end) throw const LinkRefused('short reply');
  final computerEphemeral = Uint8List.sublistView(reply, start, end);

  final ee = await ephemeral.agree(computerEphemeral);
  final handshake = await channelKeys(ee, concat([ephemeral.public, computerEphemeral]), _handshakeInfo);
  final opening = ChannelCipher(handshake.toPhone);
  final signed = opening.open(Uint8List.sublistView(reply, end));
  opening.close();
  wipe(handshake.toComputer);
  final certificate = await openCertificate(serverKey, signed);
  if (certificate.expiresAt <= now) throw const LinkRefused('certificate expired');

  final es = await ephemeral.agree(certificate.publicKey);
  final keys = await linkKeys(ee, es, ephemeral.public, computerEphemeral, signed);
  wipe(ee);
  wipe(es);
  final link = Link(frames, seal: keys.toComputer, open: keys.toPhone);
  final welcome = await link.receive(time - started.elapsed);
  if (welcome case {'type': 'welcome', 'computer': final String hostname, 'mobileAllowed': final bool mobileAllowed}) {
    return Open(certificate, link, hostname: hostname, mobileAllowed: mobileAllowed);
  }
  throw const LinkRefused('no welcome');
}

/// The keys of a channel, bound to both ephemeral keys and the certificate.
Future<ChannelKeys> linkKeys(
  List<int> ee,
  List<int> es,
  List<int> phoneEphemeral,
  List<int> computerEphemeral,
  List<int> signed,
) async {
  final shared = concat([ee, es]);
  final transcript = sha256(
    concat([
      _magic,
      const [bridgeVersion],
      phoneEphemeral,
      computerEphemeral,
      signed,
    ]),
  );
  try {
    return await channelKeys(shared, transcript, _channelInfo);
  } finally {
    wipe(shared);
  }
}

bool _startsWith(List<int> bytes, List<int> start) {
  for (var i = 0; i < start.length; i++) {
    if (bytes[i] != start[i]) return false;
  }
  return true;
}

/// What a connected computer sends.
sealed class Incoming {
  const Incoming();
}

class IncomingFrame extends Incoming {
  const IncomingFrame(this.json);

  final Json json;
}

/// A piece of the file that the computer offered with number [file].
class IncomingPiece extends Incoming {
  const IncomingPiece(this.file, this.bytes);

  final int file;
  final Uint8List bytes;
}

/// An open channel. One reader at a time; everything it sends goes out in the order of the calls.
class Link {
  /// Takes over the two keys.
  Link(this._frames, {required Uint8List seal, required Uint8List open})
    : _sealing = ChannelCipher(seal),
      _opening = ChannelCipher(open);

  final FrameSocket _frames;
  final ChannelCipher _sealing;
  final ChannelCipher _opening;

  bool get isClosed => _frames.isClosed;

  /// Sends a frame. A link that broke takes it silently: its reader notices.
  void send(Json frame) {
    final plain = utf8.encode(jsonEncode(frame));
    _sendPlain(plain);
    wipe(plain);
  }

  /// Sends a piece of the attachment or file that request [request] announced:
  /// `0x00 || request (8 bytes, big-endian) || bytes`. A JSON frame never starts with 0x00.
  void sendPiece(int request, Uint8List bytes) => _sendPlain(pieceFrame(request, bytes));

  void _sendPlain(Uint8List plain) {
    if (!_frames.isClosed) _frames.write(_sealing.seal(plain));
  }

  /// Whether a frame started to arrive within [time]; reads nothing of it.
  Future<bool> wait(Duration time) => _frames.wait(time);

  /// Completes when a frame started to arrive or the link closed.
  Future<void> get arrival => _frames.arrival;

  /// The next frame, all of it within [time]. One too large, not opening or not parsing is refused.
  Future<Json> receive(Duration time) async => _parse(await _open(time));

  /// The next frame or piece, as [receive].
  Future<Incoming> receiveAny(Duration time) async {
    final plain = await _open(time);
    if (plain.isEmpty || plain.first != 0) return IncomingFrame(_parse(plain));
    if (plain.length <= _pieceHead || plain.length > _pieceHead + pieceBytes) throw const LinkRefused('invalid piece');
    return IncomingPiece(ByteData.sublistView(plain).getUint64(1), Uint8List.sublistView(plain, _pieceHead));
  }

  Future<Uint8List> _open(Duration time) async => _opening.open(await _frames.read(maxFrame, time));

  static Json _parse(Uint8List plain) {
    try {
      if (jsonDecode(utf8.decode(plain)) case final Json frame) return frame;
    } on FormatException {
      // Its message would quote the frame.
    } finally {
      wipe(plain);
    }
    throw const LinkRefused('invalid frame');
  }

  /// Ends the link at once; whoever reads it gets a [LinkBroken].
  void destroy() {
    _frames.destroy();
    _sealing.close();
    _opening.close();
  }

  /// Ends the link after [last] arrived.
  Future<void> closeAfter(Json last) async {
    send(last);
    await _frames.closeWhenSent();
    destroy();
  }
}

const _pieceHead = 9;

Uint8List pieceFrame(int number, Uint8List bytes) {
  final head = ByteData(_pieceHead)..setUint64(1, number);
  return concat([Uint8List.sublistView(head), bytes]);
}

/// The frames of a socket: a 4-byte big-endian length, then so many bytes. Holds back a sender that is faster than its
/// reader, so that no more than about one frame waits in memory.
class FrameSocket {
  FrameSocket(this._socket) {
    // A write that fails also ends the reading side.
    _socket.done.then((_) {}, onError: (Object _) => _close());
    _incoming = _socket.listen(_onData, onError: (Object _) => _close(), onDone: _close, cancelOnError: true);
  }

  static const _lengthBytes = 4;

  final Socket _socket;
  late final StreamSubscription<Uint8List> _incoming;
  final Queue<Uint8List> _chunks = Queue();
  int _buffered = 0;

  /// The incoming side ended; what arrived before can still be read.
  bool _ended = false;
  bool _destroyed = false;
  Completer<void> _change = Completer();

  bool get isClosed => _ended || _destroyed;

  void _onData(Uint8List data) {
    if (data.isEmpty) return;
    _chunks.add(data);
    _buffered += data.length;
    if (_buffered > maxFrame + _lengthBytes && !_incoming.isPaused) _incoming.pause();
    _changed();
  }

  void _close() {
    _ended = true;
    _changed();
  }

  void _changed() {
    final change = _change;
    _change = Completer();
    change.complete();
  }

  void write(Uint8List payload) {
    final length = Uint8List(_lengthBytes);
    ByteData.sublistView(length).setUint32(0, payload.length);
    try {
      _socket.add(concat([length, payload]));
    } catch (_) {
      _close();
    }
  }

  Future<void> get arrival async {
    while (_buffered == 0 && !_ended) {
      await _change.future;
    }
  }

  Future<bool> wait(Duration time) async {
    if (_buffered == 0 && !_ended) await arrival.timeout(time, onTimeout: () {});
    if (_buffered > 0) return true;
    if (_ended) throw const LinkBroken('closed');
    return false;
  }

  /// The next frame, of at most [max] bytes, all of it within [time]: a sender trickling bytes cannot hold the link.
  Future<Uint8List> read(int max, Duration time) async {
    final started = Stopwatch()..start();
    Future<Uint8List> take(int length) async {
      while (_buffered < length) {
        if (_ended) throw const LinkBroken('closed');
        final left = time - started.elapsed;
        if (left <= Duration.zero) throw const LinkBroken('too slow');
        await _change.future.timeout(left, onTimeout: () {});
      }
      return _take(length);
    }

    final length = ByteData.sublistView(await take(_lengthBytes)).getUint32(0);
    if (length > max) throw const LinkRefused('frame too large');
    return take(length);
  }

  Uint8List _take(int length) {
    final taken = Uint8List(length);
    var at = 0;
    while (at < length) {
      final chunk = _chunks.removeFirst();
      final used = chunk.length <= length - at ? chunk.length : length - at;
      taken.setRange(at, at + used, chunk);
      if (used < chunk.length) _chunks.addFirst(Uint8List.sublistView(chunk, used));
      at += used;
    }
    _buffered -= length;
    if (_incoming.isPaused && _buffered <= maxFrame) _incoming.resume();
    return taken;
  }

  void destroy() {
    if (_destroyed) return;
    _destroyed = true;
    _socket.destroy();
    unawaited(_incoming.cancel());
    _chunks.clear();
    _buffered = 0;
    _close();
  }

  /// Sends what is still waiting and says that nothing more follows; returns when the computer closed too, or soon.
  Future<void> closeWhenSent() async {
    if (isClosed) return;
    try {
      await _socket.close().timeout(_goodbye);
      while (!_ended) {
        _chunks.clear();
        _buffered = 0;
        if (_incoming.isPaused) _incoming.resume();
        await _change.future.timeout(_goodbye);
      }
    } catch (_) {
      // Gone or silent: it is destroyed anyway.
    }
  }

  static const _goodbye = Duration(seconds: 2);
}
