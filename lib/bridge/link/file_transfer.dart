// Files between the phone and the computer (files.rs of the desktop's crate `phone-protocol`): the receiver first says where
// the file goes, then it follows in pieces, at most [piecesAhead] more than the receiver has written. Never in memory as a
// whole, so its size has no limit. A file on its way ends with its link, and what was written of it is deleted. An offer that
// waits for an answer outlives its link: Android cuts the network while its own screen asks for the place.
import 'dart:async';
import 'dart:math';
import 'dart:typed_data';

import '../bridge_client.dart';
import 'link.dart';
import 'link_error.dart';

const fileBroken = BridgeFailure('mobile.files.broken');
const fileUnreadable = BridgeFailure('mobile.files.unreadable');
const _notSaved = BridgeFailure('mobile.files.failed');

/// The file on its way to the computer. Its request is the session's: this only sends the pieces.
class OutgoingFile {
  _Sending? _file;

  bool get isBusy => _file != null;

  /// Its pieces go over; before that the colleague may still choose a place.
  bool get isMoving => _file?.accepted ?? false;

  int? get request => _file?.request;

  /// [onUnreadable]: the file cannot be read any more, or got shorter meanwhile.
  void start(
    int request,
    int size,
    FileReader content,
    Link link, {
    required void Function()? onAccepted,
    required void Function() onUnreadable,
  }) => _file = _Sending(request, size, content, link, onAccepted, onUnreadable);

  void accepted() {
    final file = _file!;
    if (file.accepted) return;
    file.accepted = true;
    file.onAccepted?.call();
    unawaited(_send(file));
  }

  /// The computer has written [bytes] of it.
  void received(int bytes) {
    final file = _file!;
    file.received = min(bytes, file.sent);
    unawaited(_send(file));
  }

  /// It is over; a piece being read is not sent any more.
  void clear() => _file = null;

  Future<void> _send(_Sending file) async {
    if (file.reading || !file.accepted) return;
    file.reading = true;
    try {
      while (_file == file && file.sent < file.size && file.sent - file.received < piecesAhead * pieceBytes) {
        final length = min(pieceBytes, file.size - file.sent);
        final piece = await file.content.read(length);
        if (_file != file) return;
        if (piece.length != length) throw fileUnreadable;
        file.link.sendPiece(file.request, piece);
        file.sent += length;
      }
    } catch (_) {
      if (_file == file) file.onUnreadable();
    } finally {
      file.reading = false;
    }
  }
}

class _Sending {
  _Sending(this.request, this.size, this.content, this.link, this.onAccepted, this.onUnreadable);

  final int request;
  final int size;
  final FileReader content;
  final Link link;
  final void Function()? onAccepted;
  final void Function() onUnreadable;
  bool accepted = false;
  bool reading = false;
  int sent = 0;
  int received = 0;
}

/// The file on its way from the computer.
class IncomingFile {
  /// [_tell] gets what happens to an offer before it is taken.
  IncomingFile(this._tell);

  final void Function(SessionEvent event) _tell;

  /// The number and size of the file waiting for an answer.
  ({int file, int size})? _offer;
  _Taking? _taking;

  /// An offer declined while there was no link to say it on.
  int? _declined;

  bool get isMoving => _taking != null;

  void offered(int file, String name, int size) {
    if (_offer != null || _taking != null || size < 0) throw const LinkRefused('unexpected file');
    _offer = (file: file, size: size);
    _tell(FileOffered(file, name: name, size: size));
  }

  /// [open]: the offer that still waits for an answer at the computer, on the session's new [link].
  void resumed(FileOffered? open, Link link) {
    final declined = _declined;
    _declined = null;
    if (open != null && open.file == declined) return _ended(link, open.file, 'declined');
    if (_offer case final known? when known.file != open?.file) {
      _offer = null;
      _tell(FileOfferEnded(known.file, fileBroken));
    }
    if (open != null && _offer == null) offered(open.file, open.name, open.size);
  }

  /// See [BridgeClient.takeFile]. [link] is null when it did not come back.
  Future<void> take(int file, FileWriter target, Link? link, void Function(int bytes)? onProgress) async {
    final offer = _offer;
    if (offer == null || offer.file != file || link == null) {
      // It ended while the colleague chose the place. Without a link it is asked again on the next one.
      if (offer?.file == file) _offer = null;
      await discard(target);
      throw fileBroken;
    }
    _offer = null;
    final taking = _taking = _Taking(file, offer.size, target, link, onProgress);
    link.send({'type': 'takeFile', 'file': file});
    if (offer.size == 0) _write(taking, null);
    return taking.end.future;
  }

  void decline(int file, Link? link) {
    if (_offer?.file != file) return;
    _offer = null;
    if (link == null) {
      _declined = file;
    } else {
      _ended(link, file, 'declined');
    }
  }

  void stop() {
    if (_taking case final taking? when _fail(taking, BridgeFailure.stopped)) {
      _ended(taking.link, taking.file, 'cancelled');
    }
  }

  /// The next bytes of [file]; those of one that is over are still on their way when it ends.
  void piece(int file, Uint8List bytes) {
    final taking = _taking;
    if (taking == null || taking.file != file) return;
    taking.arrived += bytes.length;
    if (taking.arrived > taking.size) return _refuse(taking);
    _write(taking, bytes);
  }

  void withdrawn(int file, BridgeFailure reason) {
    if (_offer?.file == file) {
      _offer = null;
      _tell(FileOfferEnded(file, reason));
    } else if (_taking case final taking? when taking.file == file) {
      _fail(taking, reason);
    }
  }

  void linkDropped() {
    if (_taking case final taking?) _fail(taking, fileBroken);
  }

  /// The session is over: nothing is told any more.
  void end() {
    _offer = null;
    linkDropped();
  }

  /// Writes [bytes] (null: an empty file) after what came before, and finishes the file with its last ones.
  void _write(_Taking taking, Uint8List? bytes) {
    taking.work = taking.work.then((_) async {
      if (_taking != taking) return;
      try {
        if (bytes != null) {
          await taking.target.write(bytes);
          if (_taking != taking) return;
          taking.written += bytes.length;
          taking.link.send({'type': 'fileReceived', 'file': taking.file, 'bytes': taking.written});
          taking.onProgress?.call(taking.written);
        }
        if (taking.written < taking.size) return;
        taking.finishing = true;
        await taking.target.finish();
        _taking = null;
        _ended(taking.link, taking.file, 'saved');
        taking.end.complete();
      } catch (_) {
        taking.finishing = false;
        if (_taking == taking) _refuse(taking);
      }
    });
  }

  void _refuse(_Taking taking) {
    if (_fail(taking, _notSaved)) _ended(taking.link, taking.file, 'failed');
  }

  /// Ends [taking] and deletes what it wrote; false when all of it is written already and only has to be closed.
  bool _fail(_Taking taking, BridgeFailure why) {
    if (taking.finishing) return false;
    _taking = null;
    // Not while a piece is written.
    unawaited(taking.work.then((_) => discard(taking.target)).whenComplete(() => taking.end.completeError(why)));
    return true;
  }

  static Future<void> discard(FileWriter target) async {
    try {
      await target.discard();
    } catch (_) {
      // Nothing more can be done about it.
    }
  }

  static void _ended(Link link, int file, String end) => link.send({'type': 'fileEnded', 'file': file, 'end': end});
}

class _Taking {
  _Taking(this.file, this.size, this.target, this.link, this.onProgress);

  final int file;
  final int size;
  final FileWriter target;
  final Link link;
  final void Function(int bytes)? onProgress;
  final Completer<void> end = Completer();

  /// Everything asked of [target] so far, in order.
  Future<void> work = Future.value();
  int arrived = 0;
  int written = 0;
  bool finishing = false;
}
