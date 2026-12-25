// Connecting with the code on the computer's screen (FR-10..FR-13, MC-3, MC-8). Only a phone that logged in there with the
// password before gets one: it shows the key it was given then (known_computers.dart). The code belongs to the link that asked for
// it: closing the link closes the code on the computer, which also may close it at any time. The scanned text is kept
// nowhere and never printed.
import 'dart:async';

import '../bridge_client.dart' show QrCloseReason;
import 'certificate.dart';
import 'computers.dart';
import 'link.dart';
import 'link_error.dart';

/// The computer answers at once; reading the conversation may take it a moment.
const _answerTime = Duration(seconds: 15);

/// Why no code shows on the computer.
enum NoCode implements Exception {
  /// Gone, locked, with another certificate key, or its colleague may not use the phone.
  unavailable,

  /// It does not know this phone: the colleague logs in with the password first.
  unknownPhone,

  /// It shows a code already, was asked too often, or «انصراف» was pressed there just now.
  busy,
  failed,
}

/// What came of a scanned text.
sealed class Scanned {
  const Scanned();
}

class ScannedConnected extends Scanned {
  const ScannedConnected(this.loggedIn);

  final LoggedIn loggedIn;
}

/// Not the code of the asked computer: nothing was sent, and its code still shows.
class ScannedForeign extends Scanned {
  const ScannedForeign();
}

/// The code is closed. [reason] is null for a fault or a broken link.
class ScannedClosed extends Scanned {
  const ScannedClosed(this.reason);

  final QrCloseReason? reason;
}

class _Shown {
  _Shown(this.computer);

  final OpenComputer computer;

  /// The scanned code is with the computer.
  bool submitted = false;
}

/// The app's one code, from the request until it is used or closed.
class QrScanner {
  QrScanner(this._computers, {required this.onClosed});

  final Computers _computers;

  /// The computer closed the code, or its link broke (null), before anything was scanned or this phone closed it.
  final void Function(QrCloseReason? reason) onClosed;

  _Shown? _shown;

  /// Counts the requests and closings, so that a request that was closed meanwhile shows nothing.
  int _turn = 0;

  bool get isShown => _shown != null;

  /// Asks the computer with the certificate key [id] stands for to show a code, on a new link; an earlier code closes
  /// first. Throws [NoCode].
  Future<void> request(List<Address> addresses, String id) async {
    close();
    final turn = _turn;
    final reached = await _computers.reach(addresses, id);
    if (reached is! ReachedOpen) throw NoCode.unavailable;
    final computer = reached.computer;
    var shows = false;
    try {
      if (!computer.mobileAllowed) throw NoCode.unavailable;
      final key = await _computers.known.keyFor(computer.certificate);
      final phone = await _computers.known.phone();
      if (turn != _turn) throw NoCode.failed;
      if (key == null) throw NoCode.unknownPhone;
      computer.link.send({'type': 'qrRequest', 'key': key, 'phone': phone});
      final Json answer;
      try {
        answer = await computer.link.receive(_answerTime);
      } on LinkError {
        throw NoCode.unavailable;
      }
      if (answer['type'] != 'qrShown') {
        final reason = _noCode(_refusedKey(answer));
        if (reason == NoCode.unknownPhone) await _computers.known.forget(computer.certificate, key);
        throw reason;
      }
      if (turn != _turn) throw NoCode.failed;
      shows = true;
    } finally {
      if (!shows) computer.link.destroy();
    }
    unawaited(_watch(_shown = _Shown(computer)));
  }

  static NoCode _noCode(String? key) => switch (key) {
    'mobile.errors.qrBusy' => NoCode.busy,
    'mobile.errors.phoneUnknown' => NoCode.unknownPhone,
    // The last two: it locked, or «انصراف» came, before the code was on its screen.
    'mobile.errors.notOpen' ||
    'mobile.errors.roleNotAllowed' ||
    'mobile.errors.qrInvalid' ||
    'mobile.errors.qrCancelled' => NoCode.unavailable,
    _ => NoCode.failed,
  };

  /// The computer is silent while the code shows.
  Future<void> _watch(_Shown shown) async {
    final link = shown.computer.link;
    await link.arrival;
    if (_shown != shown || shown.submitted) return;
    _shown = null;
    QrCloseReason? reason;
    try {
      reason = _why(await link.receive(_answerTime));
    } on LinkError {
      // It broke.
    }
    link.destroy();
    onClosed(reason);
  }

  /// A scanned text. Only its secret is sent, once, and only after its fingerprint proved to be the one of the computer
  /// that shows the code.
  Future<Scanned> submit(String scanned) async {
    const expired = ScannedClosed(QrCloseReason.expired);
    final shown = _shown;
    if (shown == null || shown.submitted) return expired;
    final OpenComputer(:link, :certificate) = shown.computer;
    final secret = secretOf(scanned, certificate.publicKey);
    if (secret == null) return const ScannedForeign();
    shown.submitted = true;
    var connects = false;
    try {
      // Closed there a moment ago: its reason is read below, and nothing is sent any more.
      if (!await _arrived(link)) link.send({'type': 'qrSubmit', 'code': secret});
      final answer = await link.receive(_answerTime);
      if (answer['type'] != 'connected') return ScannedClosed(_why(answer));
      connects = true;
      // The colleague left the scanner meanwhile.
      if (_shown != shown) {
        unawaited(link.closeAfter({'id': 0, 'type': 'disconnect'}));
        return expired;
      }
      return ScannedConnected((computer: shown.computer, connected: answer));
    } on LinkError {
      return const ScannedClosed(null);
    } finally {
      if (_shown == shown) _shown = null;
      if (!connects) link.destroy();
    }
  }

  static Future<bool> _arrived(Link link) async {
    try {
      return await link.wait(Duration.zero);
    } on LinkBroken {
      return true;
    }
  }

  /// The colleague left the scanner: the code closes on the computer.
  void close() {
    _turn++;
    final shown = _shown;
    _shown = null;
    if (shown != null && !shown.submitted) shown.computer.link.destroy();
  }

  static String? _refusedKey(Json answer) => switch (answer) {
    {'type': 'refused', 'message': {'key': final String key}} => key,
    _ => null,
  };

  static QrCloseReason? _why(Json lastWord) => switch (_refusedKey(lastWord)) {
    'mobile.errors.qrInvalid' => QrCloseReason.expired,
    'mobile.errors.qrCancelled' => QrCloseReason.cancelledOnComputer,
    _ => null,
  };
}

/// The secret in a scanned text, if that is exactly a code of the computer with [publicKey]:
/// `DQR1.<secret>.<fingerprint>`, 16 bytes each, in lower-case hex.
String? secretOf(String scanned, List<int> publicKey) => switch (scanned.split('.')) {
  ['DQR1', final secret, final fingerprint]
      when RegExp(r'^[0-9a-f]{32}$').hasMatch(secret) && fingerprint == keyFingerprint(publicKey) =>
    secret,
  _ => null,
};
