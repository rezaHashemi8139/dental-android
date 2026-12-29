import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:cryptography/cryptography.dart' show SimpleKeyPair;
import 'package:cryptography/dart.dart';
import 'package:dental_mobile/bridge/link/computers.dart';
import 'package:dental_mobile/bridge/link/crypto.dart';
import 'package:dental_mobile/bridge/link/known_computers.dart';
import 'package:dental_mobile/bridge/link/link.dart';
import 'package:dental_mobile/platform/phone_keys.dart';

/// Who is logged in on a [TestComputer], with invented keys and people.
class TestCertificate {
  const TestCertificate({
    this.username = 'user10',
    this.fullName = 'Test User',
    this.expires = 2000,
    this.issued = 0,
    this.secret = 5,
    this.signer = 42,
    this.user = 10,
    this.demo = false,
  });

  final String username;
  final String fullName;
  final int expires;
  final int issued;

  /// Each byte of the colleague's key, and of the server's.
  final int secret;
  final int signer;

  /// Each byte of the colleague's id.
  final int user;

  /// Signed as a computer in demo mode does, not by the server.
  final bool demo;
}

Uint8List _field(int number, List<int> value) {
  if (value.length >= 0x80) throw ArgumentError('too long for a test');
  return concat([
    [number << 3 | 2, value.length],
    value,
  ]);
}

List<int> _time(int seconds) {
  final bytes = <int>[0x08];
  for (; seconds >= 0x80; seconds >>= 7) {
    bytes.add(seconds & 0x7f | 0x80);
  }
  return bytes..add(seconds);
}

/// A serialized SignedPeerCertificate.
Future<Uint8List> signedCertificate(TestCertificate of) async {
  final certificate = concat([
    _field(1, List.filled(16, 7)),
    _field(2, List.filled(16, 1)),
    _field(3, List.filled(16, of.user)),
    _field(4, utf8.encode(of.fullName)),
    _field(5, (await KeyPair.fromSecret(List.filled(32, of.secret))).public),
    if (of.issued != 0) _field(6, _time(of.issued)),
    _field(7, _time(of.expires)),
    if (of.username.isNotEmpty) _field(8, utf8.encode(of.username)),
  ]);
  final signature = await DartEd25519().sign(
    concat([ascii.encode('dental/peer-certificate/v1'), certificate]),
    keyPair: of.demo
        ? await DartEd25519().newKeyPairFromSeed(ascii.encode('dental/demo-mode/signing-key/v1!'))
        : await _signingKey(of.signer),
  );
  return concat([_field(1, certificate), _field(2, signature.bytes)]);
}

Future<SimpleKeyPair> _signingKey(int signer) => DartEd25519().newKeyPairFromSeed(List.filled(32, signer));

/// The public key of the tests' server.
Future<List<int>> testServerKey() async => (await (await _signingKey(42)).extractPublicKey()).bytes;

/// What a phone keeps, in memory.
class MemoryKeys implements PhoneKeys {
  MemoryKeys([this.androidId = '1f2e3d4c5b6a7988']);

  final String androidId;
  Uint8List? kept;

  /// The phone's keystore fails.
  bool broken = false;

  @override
  Future<Uint8List?> read() async => broken ? throw StateError('broken') : kept;

  @override
  Future<void> write(Uint8List bytes) async => broken ? throw StateError('broken') : kept = bytes;

  @override
  Future<Map<String, String?>> device() async =>
      broken ? throw StateError('broken') : {'id': androidId, 'name': 'My Phone', 'model': 'Test Phone'};
}

/// What a phone with [MemoryKeys] says of itself: the id is SHA-256 of "dental/phone/v1/id:1f2e3d4c5b6a7988".
const testPhone = {
  'id': 'd13e2fe3a5a4490bff1ba279d38b8bb84fe2d4ad7400991ec53d447fd9daac2c',
  'name': 'My Phone',
  'model': 'Test Phone',
};

/// The network of a test: it opens loopback, and its certificates are valid at 1000.
Future<Computers> testComputers([PhoneKeys? keys]) async => Computers(
  key: await testServerKey(),
  mayOpen: (address) => address.isLoopback,
  now: () => 1000,
  known: KnownComputers(keys ?? MemoryKeys()),
);

/// A clinic's computer on loopback: the other side of the handshake. crypto_test.dart checks the keys of both sides against
/// the desktop's own vectors.
class TestComputer {
  TestComputer._(this._server, this.certificate);

  static Future<TestComputer> start([TestCertificate? certificate = const TestCertificate()]) async {
    final computer = TestComputer._(await ServerSocket.bind(InternetAddress.loopbackIPv4, 0), certificate);
    computer._server.listen((socket) => unawaited(computer._accept(socket)));
    return computer;
  }

  final ServerSocket _server;

  /// Null: nobody is logged in.
  TestCertificate? certificate;
  bool mobileAllowed = true;
  int version = bridgeVersion;

  /// The key it derives the channel with, when it only copied the certificate.
  int? otherSecret;

  /// The links that phones opened and nobody took with [next] yet.
  final _links = StreamController<Desk>();
  late final StreamIterator<Desk> _taken = StreamIterator(_links.stream);

  /// How many links phones opened.
  int opened = 0;

  String get address => '127.0.0.1:${_server.port}';

  Address get at => (host: '127.0.0.1', port: _server.port);

  /// The computer's end of the next link.
  Future<Desk> next() async {
    if (!await _taken.moveNext().timeout(const Duration(seconds: 8))) throw StateError('stopped');
    return _taken.current;
  }

  Future<void> stop() async => await _server.close();

  Future<void> _accept(Socket socket) async {
    final frames = FrameSocket(socket);
    try {
      final hello = await frames.read(maxHandshakeFrame, const Duration(seconds: 5));
      final head = concat([
        ascii.encode('DMOB'),
        [version],
      ]);
      final me = certificate;
      if (hello[4] != version || me == null) {
        frames.write(
          concat([
            head,
            [me == null ? 1 : 2],
          ]),
        );
        return await frames.closeWhenSent();
      }
      final phone = Uint8List.sublistView(hello, 5);
      final ephemeral = await KeyPair.generate();
      final signed = await signedCertificate(me);
      final ee = await ephemeral.agree(phone);
      final handshake = await channelKeys(
        ee,
        concat([phone, ephemeral.public]),
        ascii.encode('dental/phone/v1/handshake'),
      );
      frames.write(
        concat([
          head,
          [0],
          ephemeral.public,
          ChannelCipher(handshake.toPhone).seal(signed),
        ]),
      );
      final own = await KeyPair.fromSecret(List.filled(32, otherSecret ?? me.secret));
      final keys = await linkKeys(ee, await own.agree(phone), phone, ephemeral.public, signed);
      final desk = Desk._(frames, ChannelCipher(keys.toPhone), ChannelCipher(keys.toComputer));
      desk.send({'type': 'welcome', 'computer': 'DESKTOP-TEST', 'mobileAllowed': mobileAllowed});
      opened++;
      _links.add(desk);
    } catch (_) {
      frames.destroy();
    }
  }
}

/// The computer's end of a link.
class Desk {
  Desk._(this._frames, this._sealing, this._opening);

  final FrameSocket _frames;
  final ChannelCipher _sealing;
  final ChannelCipher _opening;

  void send(Json frame) => sendText(jsonEncode(frame));

  void sendText(String text) => _frames.write(_sealing.seal(utf8.encode(text)));

  void sendPiece(int file, List<int> bytes) =>
      _frames.write(_sealing.seal(pieceFrame(file, Uint8List.fromList(bytes))));

  Future<Uint8List> _next() async => _opening.open(await _frames.read(maxFrame, const Duration(seconds: 5)));

  /// The phone's next frame.
  Future<Json> receive() async => jsonDecode(utf8.decode(await _next()));

  /// The bytes of the phone's next frame, a piece of the attachment of request [request].
  Future<Uint8List> receivePiece(int request) async {
    final plain = await _next();
    if (plain[0] != 0) throw StateError('no piece');
    if (ByteData.sublistView(plain).getUint64(1) != request) throw StateError('a piece of another one');
    return Uint8List.sublistView(plain, 9);
  }

  /// Whether the phone is silent for [time].
  Future<bool> isQuiet([Duration time = const Duration(milliseconds: 700)]) async => !await _frames.wait(time);

  /// Whether the phone closed the link.
  Future<bool> isLeft() async {
    try {
      await _frames.wait(const Duration(seconds: 5));
      return false;
    } catch (_) {
      return true;
    }
  }

  void dropLink() => _frames.destroy();
}
