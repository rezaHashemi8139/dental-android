import 'dart:async';

import 'package:flutter/foundation.dart';

import '../bridge/bridge_client.dart';
import '../platform/phone_files.dart';
import 'file_names.dart';

/// [waiting]: the colleague chooses the place on the computer.
enum TransferStep { waiting, moving, done, failed }

/// A file on its way, or how it ended, until the colleague closes it.
class Transfer {
  Transfer(this.name, this.size, this.step, [this.failure]);

  final String name;
  final int size;
  TransferStep step;
  int bytes = 0;
  BridgeFailure? failure;

  bool get isOver => step == TransferStep.done || step == TransferStep.failed;

  /// 0 to 1.
  double get share => size == 0 ? 1 : bytes / size;
}

/// Files between the phone and the computer, one in each direction. They go straight from and to the place the colleague
/// chose in Android's own screens; the app keeps nothing of them, and they never reach the assistant.
class FileTransfers extends ChangeNotifier {
  FileTransfers(this._bridge, this._files);

  final BridgeClient _bridge;
  final PhoneFiles _files;

  Transfer? outgoing;
  Transfer? incoming;

  /// The file the computer wants to send, until it is taken or declined.
  FileOffered? offer;

  /// Android asks where to save it.
  bool choosingPlace = false;
  bool _picking = false;

  /// Counts up when the session ends: whatever is still awaited belongs to the one before.
  int _round = 0;

  bool get isSending => _picking || _isMoving(outgoing);

  static bool _isMoving(Transfer? transfer) => transfer != null && !transfer.isOver;

  static const _program = BridgeFailure('mobile.files.program');
  static const _unreadable = BridgeFailure('mobile.files.unreadable');
  static const _notSaved = BridgeFailure('mobile.files.failed');

  /// «ارسال فایل به کامپیوتر».
  Future<void> send() async {
    if (isSending) return;
    final round = _round;
    _picking = true;
    outgoing = null;
    notifyListeners();
    PickedFile? picked;
    var failed = false;
    try {
      picked = await _files.pick();
    } catch (_) {
      failed = true;
    }
    if (round != _round) return _close(picked);
    _picking = false;
    if (picked == null) {
      if (failed) outgoing = Transfer('', 0, TransferStep.failed, _unreadable);
      notifyListeners();
      return;
    }
    final file = picked;
    final name = fileName(file.name);
    if (isProgram(name)) {
      outgoing = Transfer(name, file.size, TransferStep.failed, _program);
      notifyListeners();
      return _close(file);
    }
    final transfer = outgoing = Transfer(name, file.size, TransferStep.waiting);
    await _run(transfer, () async {
      try {
        await _bridge.sendFile(
          name,
          file.size,
          file,
          onAccepted: () => _moves(transfer),
          onProgress: (bytes) => _progress(transfer, bytes),
        );
      } finally {
        await _close(file);
      }
    });
  }

  void offered(FileOffered value) {
    if (isProgram(value.name)) {
      unawaited(_quietly(() => _bridge.declineFile(value.file)));
      incoming = Transfer(fileName(value.name), value.size, TransferStep.failed, _program);
    } else {
      offer = value;
      incoming = null;
    }
    notifyListeners();
  }

  void offerEnded(FileOfferEnded event) {
    final ended = offer;
    if (ended == null || ended.file != event.file) return;
    offer = null;
    choosingPlace = false;
    incoming = Transfer(fileName(ended.name), ended.size, TransferStep.failed, event.reason);
    notifyListeners();
  }

  /// «ذخیره در…»: nothing is taken before the colleague chose the place; without one the question stays.
  Future<void> save() async {
    final wanted = offer;
    if (wanted == null || choosingPlace) return;
    final name = fileName(wanted.name);
    choosingPlace = true;
    notifyListeners();
    FileWriter? target;
    var failed = false;
    try {
      target = await _files.create(name);
    } catch (_) {
      failed = true;
    }
    if (offer != wanted) {
      // It ended meanwhile; the new, empty file goes.
      if (target != null) await _quietly(target.discard);
      return;
    }
    choosingPlace = false;
    if (target == null) {
      if (failed) {
        offer = null;
        incoming = Transfer(name, wanted.size, TransferStep.failed, _notSaved);
        unawaited(_quietly(() => _bridge.declineFile(wanted.file)));
      }
      notifyListeners();
      return;
    }
    final place = target;
    offer = null;
    final transfer = incoming = Transfer(name, wanted.size, TransferStep.moving);
    await _run(transfer, () => _bridge.takeFile(wanted.file, place, onProgress: (bytes) => _progress(transfer, bytes)));
  }

  /// «نمی‌خواهم».
  void decline() {
    final unwanted = offer;
    if (unwanted == null || choosingPlace) return;
    offer = null;
    notifyListeners();
    unawaited(_quietly(() => _bridge.declineFile(unwanted.file)));
  }

  /// «لغو» while it goes on, «بستن» after that.
  void dismiss(Transfer transfer) {
    final sending = transfer == outgoing;
    if (!transfer.isOver) {
      unawaited(_quietly(sending ? _bridge.stopSending : _bridge.stopTaking));
      return;
    }
    if (sending) outgoing = null;
    if (transfer == incoming) incoming = null;
    notifyListeners();
  }

  /// The session is over: nothing goes on, and nothing of it stays.
  void clear() {
    final wasOpen = isSending || choosingPlace || _isMoving(incoming);
    _round++;
    offer = outgoing = incoming = null;
    _picking = choosingPlace = false;
    // An unfinished file is deleted, whatever the bridge still does.
    if (wasOpen) unawaited(_quietly(_files.reset));
    notifyListeners();
  }

  Future<void> _run(Transfer transfer, Future<void> Function() work) async {
    notifyListeners();
    unawaited(_keepAwake());
    BridgeFailure? failed;
    try {
      await work();
    } catch (error) {
      failed = error is BridgeFailure ? error : BridgeFailure.unexpected;
    }
    // Nobody looks at it any more after [clear].
    if (transfer != outgoing && transfer != incoming) return;
    if (failed?.key == BridgeFailure.stopped.key) {
      if (transfer == outgoing) outgoing = null;
      if (transfer == incoming) incoming = null;
    } else {
      transfer
        ..failure = failed
        ..step = failed == null ? TransferStep.done : TransferStep.failed;
    }
    unawaited(_keepAwake());
    notifyListeners();
  }

  Future<void> _keepAwake() => _quietly(() => _files.keepAwake(on: _isMoving(outgoing) || _isMoving(incoming)));

  void _moves(Transfer transfer) {
    transfer.step = TransferStep.moving;
    notifyListeners();
  }

  void _progress(Transfer transfer, int bytes) {
    transfer.bytes = bytes;
    notifyListeners();
  }

  static Future<void> _close(PickedFile? file) async {
    if (file != null) await _quietly(file.close);
  }

  /// The error's text is not printed: it could hold a file's name.
  static Future<void> _quietly(Future<void> Function() work) async {
    try {
      await work();
    } catch (_) {}
  }
}
