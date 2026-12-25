import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:dental_mobile/bridge/assistant_models.dart';
import 'package:dental_mobile/bridge/bridge_client.dart';
import 'package:dental_mobile/bridge/link/computers.dart';
import 'package:dental_mobile/bridge/link/known_computers.dart';
import 'package:dental_mobile/bridge/link/phone_session.dart';
import 'package:dental_mobile/platform/elapsed_clock.dart';
import 'package:flutter_test/flutter_test.dart';

import 'test_computer.dart';

// The desktop's real bridge, assistant and database, with invented people (dental-desktop src-tauri/src/phone_test_host.rs).
// README.md says how to start it; without its control port the tests of test/end_to_end are skipped.

final _control = int.tryParse(Platform.environment['DENTAL_PHONE_TEST_CONTROL'] ?? '');

final Object skipWithoutHost = _control == null ? "needs the desktop's phone_test_host (README.md)" : false;

/// `phone_bridge::tests::PASSWORD` of the desktop.
const password = 'Passw0rd-user10';

/// The network of the host: its server key is the tests' own, and it listens on loopback only.
Future<Computers> hostComputers({List<int>? key, MemoryKeys? phone}) async => Computers(
  key: key ?? await testServerKey(),
  mayOpen: (address) => address.isLoopback,
  known: KnownComputers(phone ?? MemoryKeys()),
);

Future<String> _tell(String command) async {
  final link = await Socket.connect('127.0.0.1', _control!);
  link.writeln(command);
  final answer = await link.cast<List<int>>().transform(utf8.decoder).transform(const LineSplitter()).first;
  link.destroy();
  return answer.trimRight();
}

/// A computer of its own for a test: each limits how often codes are asked for. The host plays the colleague at it.
class HostComputer {
  HostComputer._(this.port, this.id);

  static Future<HostComputer> start() async {
    final port = int.parse(await _tell('new'));
    final found = await (await hostComputers()).askAll([(host: '127.0.0.1', port: port)]);
    final id = found.computers.single.certificate.fingerprint;
    found.close();
    return HostComputer._(port, id);
  }

  final int port;
  final String id;

  Address get at => (host: '127.0.0.1', port: port);

  Future<String> tell(String command, [int? value]) => _tell('$command $port${value == null ? '' : ' $value'}');

  /// As [tell], with the rest of the line as text.
  Future<String> tellText(String command, String text) => _tell('$command $port $text');

  Future<String> get code => tell('code');

  /// The computer notices a closed link within a second or so.
  Future<void> screenCloses() async {
    final started = Stopwatch()..start();
    while ((await code).isNotEmpty) {
      if (started.elapsed > const Duration(seconds: 5)) throw StateError('the code still shows');
      await Future<void>.delayed(const Duration(milliseconds: 100));
    }
  }
}

/// The network between the phone and a computer: it can be cut, and mended.
class Network {
  Network._(this._server, this._to) {
    _server.listen((phone) => unawaited(_pass(phone)));
  }

  static Future<Network> to(HostComputer computer) async {
    final network = Network._(await ServerSocket.bind(InternetAddress.loopbackIPv4, 0), computer.at);
    addTearDown(network._server.close);
    addTearDown(network.cut);
    return network;
  }

  final ServerSocket _server;
  final Address _to;
  final _links = <Socket>[];
  bool _down = false;

  Address get at => (host: '127.0.0.1', port: _server.port);

  Future<void> _pass(Socket phone) async {
    if (_down) return phone.destroy();
    final computer = await Socket.connect(_to.host, _to.port);
    _links.addAll([phone, computer]);
    for (final (from, to) in [(phone, computer), (computer, phone)]) {
      to.done.ignore();
      from.listen(to.add, onError: (Object _) => to.destroy(), onDone: () => unawaited(to.close().catchError((_) {})));
    }
  }

  void cut() {
    _down = true;
    for (final link in _links) {
      link.destroy();
    }
    _links.clear();
  }

  void mend() => _down = false;
}

/// A session in the app's way, with what its screens would get.
class HostSession {
  HostSession._(this.session);

  static Future<HostSession> login(Address at, {ElapsedClock? clock, String username = 'user10'}) async {
    final (:loggedIn, :refused) = await (await hostComputers()).login([at], username, password);
    if (loggedIn == null) throw StateError('refused: ${refused!.reason}');
    return start(loggedIn, clock: clock);
  }

  static Future<HostSession> start(LoggedIn loggedIn, {ElapsedClock? clock}) async {
    final computers = await hostComputers();
    final fingerprint = loggedIn.computer.certificate.fingerprint;
    final session = PhoneSession(
      loggedIn,
      clock: clock ?? elapsedClock(),
      reach: (addresses) => computers.reach(addresses, fingerprint),
      onLink: (_) {},
      onEnd: (_) {},
    );
    addTearDown(session.disconnect);
    final host = HostSession._(session);
    session.session.events.listen(host.events.add);
    return host;
  }

  final PhoneSession session;
  final events = <SessionEvent>[];

  /// The assistant's events since the conversation was opened.
  List<AssistantEvent> get shown {
    final opened = events.lastIndexWhere((event) => event is ConversationOpened);
    final live = opened < 0 ? null : (events[opened] as ConversationOpened).conversation?.live;
    return [...?live, for (final event in events.skip(opened + 1).whereType<AssistantUpdate>()) event.event];
  }

  Iterable<AssistantCard> get cards => shown.whereType<CardEvent>().map((event) => event.card);

  /// The button of the last booking card.
  String get bookingToken => cards.whereType<ConfirmCard>().lastWhere((card) => card.action == CardAction.create).token;

  Future<Object?> send(String text) => session.request({'type': 'send', 'text': text, 'timeZone': ''});

  Future<Object?> decide(String token, {required bool confirm}) =>
      session.request({'type': 'decide', 'token': token, 'confirm': confirm});

  /// Waits for an event [test] accepts among those from [from] on.
  Future<T> until<T extends SessionEvent>({int from = 0, bool Function(T event)? test, int seconds = 15}) async {
    final started = Stopwatch()..start();
    while (true) {
      final found = events.skip(from).whereType<T>().where(test ?? (_) => true).firstOrNull;
      if (found != null) return found;
      if (started.elapsed.inSeconds >= seconds) throw TimeoutException('no $T among ${events.length} events');
      await Future<void>.delayed(const Duration(milliseconds: 20));
    }
  }

  Future<void> link({required bool down, int from = 0}) =>
      until<LinkChanged>(from: from, test: (event) => event.reconnecting == down);
}
