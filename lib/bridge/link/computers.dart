// The computers on the clinic network: which addresses may be opened (MC-12), what each one answers, and logging in with
// the password (FR-2..FR-9). A computer counts only after the whole handshake (MC-6).
import 'dart:async';
import 'dart:io';

import '../bridge_client.dart' show OtherVersion, Refused, RefusalReason;
import 'certificate.dart';
import 'known_computers.dart';
import 'link.dart';
import 'link_error.dart';
import 'server_key.dart';

const _maxComputers = 32;

/// Handshakes at the same time, at most.
const _atOnce = 4;
const _connectTime = Duration(seconds: 3);
const _handshakeTime = Duration(seconds: 5);

/// The computer checks one password at a time and holds back wrong answers for a second each.
const _loginTime = Duration(seconds: 30);

/// Where a computer listens.
typedef Address = ({String host, int port});

/// A verified computer with a colleague logged in and unlocked, on an open link.
class OpenComputer {
  OpenComputer(this.address, Open answer)
    : certificate = answer.certificate,
      link = answer.link,
      hostname = answer.hostname,
      mobileAllowed = answer.mobileAllowed;

  final Address address;
  final PeerCertificate certificate;
  final Link link;
  final String hostname;

  /// Whether the colleague's role may use the phone.
  final bool mobileAllowed;
}

/// What the network answered. Whoever asked closes the links.
class Found {
  final List<OpenComputer> computers = [];
  bool noAccount = false;
  OtherVersion? otherVersion;

  void close() {
    for (final computer in computers) {
      computer.link.destroy();
    }
  }
}

/// What became of the computer a phone knows by its key.
sealed class Reached {
  const Reached();
}

class ReachedOpen extends Reached {
  const ReachedOpen(this.computer);

  final OpenComputer computer;
}

/// The first address answers, but its account there is closed, or it is another computer or version by now.
class ReachedOther extends Reached {
  const ReachedOther();
}

class ReachedNobody extends Reached {
  const ReachedNobody();
}

/// A logged-in link, and the computer's `connected` frame.
typedef LoggedIn = ({OpenComputer computer, Json connected});

/// Exactly one of them.
typedef LoginAnswer = ({LoggedIn? loggedIn, Refused? refused});

class Computers {
  /// The arguments are for the tests, whose computers have their own server key and listen on loopback.
  Computers({List<int>? key, this.mayOpen = isLocal, int Function()? now, KnownComputers? known})
    : _key = key ?? serverKey(),
      known = known ?? KnownComputers(),
      _now = now ?? _unixNow;

  final List<int> _key;
  final bool Function(InternetAddress address) mayOpen;

  /// Those that may be asked for a QR code.
  final KnownComputers known;

  /// Unix seconds, for the certificate's expiry.
  final int Function() _now;

  static int _unixNow() => DateTime.now().millisecondsSinceEpoch ~/ 1000;

  /// IPv4 of a private or link-local network, which is all the desktop listens on.
  static bool isLocal(InternetAddress address) => switch (address.rawAddress) {
    [10, _, _, _] || [192, 168, _, _] || [169, 254, _, _] => true,
    [172, final second, _, _] => second >= 16 && second < 32,
    _ => false,
  };

  /// The usable addresses of [found] ("192.168.1.5:47616"), once each. Anything else is dropped.
  List<Address> usable(List<String> found) {
    final addresses = <Address>{};
    for (final text in found) {
      final [host, ...rest] = text.split(':');
      if (rest.length != 1 || !RegExp(r'^\d{1,5}$').hasMatch(rest.single)) continue;
      final port = int.parse(rest.single);
      final address = InternetAddress.tryParse(host);
      if (address == null || address.type != InternetAddressType.IPv4 || port == 0 || port > 0xffff) continue;
      if (mayOpen(address)) addresses.add((host: address.address, port: port));
    }
    return addresses.take(_maxComputers).toList();
  }

  /// One that does not answer, or cannot prove its key, gives null.
  Future<Answer?> _ask(Address address) async {
    try {
      final socket = await Socket.connect(address.host, address.port, timeout: _connectTime);
      try {
        socket.setOption(SocketOption.tcpNoDelay, true);
      } catch (_) {
        // Slower, but it works.
      }
      return await connect(socket, serverKey: _key, now: _now(), time: _handshakeTime);
    } catch (_) {
      return null;
    }
  }

  static Iterable<List<Address>> _groups(List<Address> addresses) sync* {
    for (var start = 0; start < addresses.length; start += _atOnce) {
      yield addresses.skip(start).take(_atOnce).toList();
    }
  }

  /// Asks every computer.
  Future<Found> askAll(List<Address> addresses) async {
    final found = Found();
    for (final group in _groups(addresses)) {
      final answers = await Future.wait(group.map(_ask));
      for (final (index, answer) in answers.indexed) {
        switch (answer) {
          case null:
            break;
          case Open():
            found.computers.add(OpenComputer(group[index], answer));
          case NoAccount():
            found.noAccount = true;
          case OtherBridgeVersion(:final version):
            final side = version < bridgeVersion ? OtherVersion.computerOlder : OtherVersion.phoneOlder;
            final earlier = found.otherVersion;
            found.otherVersion = earlier == null || earlier == side ? side : OtherVersion.unclear;
        }
      }
    }
    return found;
  }

  /// Looks for the computer whose certificate key has [fingerprint], on a new link (MC-3); the first address is where it
  /// was last. It does not wait for the others.
  Future<Reached> reach(List<Address> addresses, String fingerprint) async {
    Reached reached = const ReachedNobody();
    for (final group in _groups(addresses)) {
      final match = Completer<OpenComputer?>();
      final asked = group.map((address) async {
        final answer = await _ask(address);
        if (answer is Open) {
          if (!match.isCompleted && answer.certificate.fingerprint == fingerprint) {
            return match.complete(OpenComputer(address, answer));
          }
          answer.link.destroy();
        }
        if (answer != null && address == addresses.first) reached = const ReachedOther();
      });
      unawaited(Future.wait(asked).then((_) => match.isCompleted ? null : match.complete(null)));
      if (await match.future case final computer?) return ReachedOpen(computer);
    }
    return reached;
  }

  /// Method a: the password goes only to the computer whose certificate names this account; with two, to the one that
  /// logged in last (FR-5). It answers with the key this phone asks for a QR code with from now on, in place of the one it has.
  Future<LoginAnswer> login(List<Address> addresses, String username, String password) async {
    final found = await askAll(addresses);
    OpenComputer? chosen;
    for (final computer in found.computers) {
      if (!computer.certificate.mayGetPasswordOf(username, _now())) continue;
      if (computer.certificate.isDemo && password != demoPassword) continue;
      if (chosen == null || computer.certificate.issuedAt >= chosen.certificate.issuedAt) chosen = computer;
    }
    // The other links close before the password is sent.
    for (final computer in found.computers) {
      if (computer != chosen) computer.link.destroy();
    }
    if (chosen == null) return (loggedIn: null, refused: _nobody(found));
    try {
      final phone = await known.phone();
      chosen.link.send({
        'type': 'login',
        // Exactly the username the server signed.
        'username': chosen.certificate.username,
        'password': password,
        'device': phone['model'],
        'phone': phone,
        'key': await known.keyFor(chosen.certificate),
      });
      final answer = await chosen.link.receive(_loginTime);
      if (answer['type'] == 'connected') {
        if (answer.remove('phoneKey') case final String key when isPhoneKey(key)) {
          unawaited(known.remember(chosen.certificate, key));
        }
        final loggedIn = (computer: chosen, connected: answer);
        chosen = null;
        return (loggedIn: loggedIn, refused: null);
      }
      return (loggedIn: null, refused: _refusal(answer));
    } on LinkError {
      return (loggedIn: null, refused: const Refused(RefusalReason.failed));
    } finally {
      chosen?.link.destroy();
    }
  }

  static Refused _nobody(Found found) {
    final reason = switch (found) {
      Found(computers: [_, ...]) =>
        found.computers.any((computer) => computer.certificate.username.isEmpty)
            ? RefusalReason.noSignedUsername
            : RefusalReason.notOpen,
      Found(otherVersion: _?) => RefusalReason.otherVersion,
      Found(noAccount: true) => RefusalReason.noAccount,
      _ => RefusalReason.noComputer,
    };
    final namesVersion = reason == RefusalReason.otherVersion || reason == RefusalReason.notOpen;
    return Refused(reason, otherVersion: namesVersion ? found.otherVersion : null);
  }

  static Refused _refusal(Json answer) => switch (answer) {
    {'type': 'refused', 'message': {'key': final String key} && final Json message} => switch (key) {
      'mobile.errors.notOpen' => const Refused(RefusalReason.notOpen),
      'mobile.errors.wrongPassword' => const Refused(RefusalReason.wrongPassword),
      'mobile.errors.roleNotAllowed' => const Refused(RefusalReason.roleNotAllowed),
      'mobile.errors.tooManyAttempts' => Refused(
        RefusalReason.locked,
        lockMinutes: switch (message['params']) {
          {'minutes': final int minutes} when minutes >= 0 => minutes,
          _ => 1,
        },
      ),
      _ => const Refused(RefusalReason.failed),
    },
    _ => const Refused(RefusalReason.failed),
  };
}
