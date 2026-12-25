import 'dart:convert';
import 'dart:io';

import 'package:dental_mobile/bridge/bridge_client.dart';
import 'package:dental_mobile/bridge/link/link.dart';
import 'package:flutter_test/flutter_test.dart';

import '../support/files.dart';
import '../support/test_host.dart';

/// Files between the app's own session and the desktop's real bridge.
void main() {
  late HostComputer computer;
  late Directory folder;

  setUp(() async {
    computer = await HostComputer.start();
    folder = await Directory.systemTemp.createTemp('dental files ');
    addTearDown(() => folder.delete(recursive: true));
  });

  File at(String name) => File('${folder.path}${Platform.pathSeparator}$name');

  /// How the newest file in [direction] stands at the computer, once [test] accepts it.
  Future<Json> stands(String direction, bool Function(Json file) test) async {
    final started = Stopwatch()..start();
    while (true) {
      final file = jsonDecode(await computer.tellText('file', direction)) as Json?;
      if (file != null && test(file)) return file;
      if (started.elapsed > const Duration(seconds: 15)) throw StateError('it stands at $file');
      await Future<void>.delayed(const Duration(milliseconds: 20));
    }
  }

  Future<String?> failure(Future<void> work) async {
    try {
      await work;
      return null;
    } on BridgeFailure catch (failure) {
      return failure.key;
    }
  }

  test('a file goes to the computer, where the colleague wants it', () async {
    final host = await HostSession.login(computer.at);
    final content = someBytes(5 * pieceBytes + 123);
    var saved = 0;
    final sent = failure(
      host.session.sendFile('عکس ۱.jpg', content.length, MemoryFile(content), onProgress: (bytes) => saved = bytes),
    );
    final asking = await stands('fromPhone', (file) => file['state'] == 'asking');
    expect((asking['name'], asking['size']), ('عکس ۱.jpg', content.length));
    expect(folder.listSync(), isEmpty);
    expect(await computer.tellText('save', at('from phone.jpg').path), '');
    expect(await sent, isNull);
    expect(saved, content.length);
    expect(await at('from phone.jpg').readAsBytes(), content);
    expect(folder.listSync().length, 1, reason: 'no unfinished file beside it');

    // Declined there, and an empty one.
    final declined = failure(host.session.sendFile('b', 5, MemoryFile(someBytes(5))));
    await stands('fromPhone', (file) => file['state'] == 'asking' && file['name'] == 'b');
    await computer.tellText('end', 'fromPhone');
    expect(await declined, 'mobile.files.declined');
    final empty = failure(host.session.sendFile('c', 0, MemoryFile(someBytes(0))));
    await stands('fromPhone', (file) => file['state'] == 'asking' && file['name'] == 'c');
    await computer.tellText('save', at('empty').path);
    expect(await empty, isNull);
    expect(await at('empty').length(), 0);
    expect(await failure(host.session.sendFile('a.exe', 1, MemoryFile(someBytes(1)))), 'mobile.files.program');
  }, skip: skipWithoutHost);

  test('a file comes from the computer', () async {
    final host = await HostSession.login(computer.at);
    final content = someBytes(5 * pieceBytes + 123);
    await at('از کامپیوتر.pdf').writeAsBytes(content);
    expect(await computer.tellText('offer', at('از کامپیوتر.pdf').path), '');
    final offer = await host.until<FileOffered>();
    expect((offer.name, offer.size), ('از کامپیوتر.pdf', content.length));
    final target = MemoryTarget();
    await host.session.takeFile(offer.file, target);
    expect(target.content, content);
    expect(target.finished, isTrue);
    await stands('toPhone', (file) => file['state'] == 'saved');

    // Declined on the phone, then taken back on the computer.
    var from = host.events.length;
    await computer.tellText('offer', at('از کامپیوتر.pdf').path);
    host.session.declineFile((await host.until<FileOffered>(from: from)).file);
    await stands('toPhone', (file) => file['state'] == 'failed');
    from = host.events.length;
    await computer.tellText('offer', at('از کامپیوتر.pdf').path);
    await host.until<FileOffered>(from: from);
    await computer.tellText('end', 'toPhone');
    await host.until<FileOfferEnded>(from: from);
  }, skip: skipWithoutHost);

  /// Android cuts the network while its own screen asks where to save the file.
  test('an offer without an answer outlives its link', () async {
    final network = await Network.to(computer);
    final host = await HostSession.login(network.at);
    final content = someBytes(3 * pieceBytes);
    await at('a.pdf').writeAsBytes(content);
    Future<int> offered() async {
      final from = host.events.length;
      expect(await computer.tellText('offer', at('a.pdf').path), '');
      return (await host.until<FileOffered>(from: from)).file;
    }

    Future<void> cut() async {
      final from = host.events.length;
      network.cut();
      await host.link(down: true, from: from);
    }

    var file = await offered();
    await cut();
    final target = MemoryTarget();
    final taken = failure(host.session.takeFile(file, target));
    network.mend();
    expect(await taken, isNull);
    expect(target.content, content);
    await stands('toPhone', (file) => file['state'] == 'saved');

    // Taken back on the computer meanwhile, then declined on the phone meanwhile.
    file = await offered();
    await cut();
    await computer.tellText('end', 'toPhone');
    final from = host.events.length;
    network.mend();
    expect((await host.until<FileOfferEnded>(from: from)).file, file);

    file = await offered();
    await cut();
    host.session.declineFile(file);
    network.mend();
    await stands('toPhone', (file) => file['state'] == 'failed');
  }, skip: skipWithoutHost);

  test(
    'a stopped or cut file leaves nothing behind',
    () async {
      final network = await Network.to(computer);
      final host = await HostSession.login(network.at);
      final content = someBytes(400 * pieceBytes);
      Future<Future<String?>> start(String name) async {
        final sent = failure(host.session.sendFile(name, content.length, MemoryFile(content)));
        await stands('fromPhone', (file) => file['state'] == 'asking' && file['name'] == name);
        await computer.tellText('save', at(name).path);
        await stands('fromPhone', (file) => (file['done'] as int) > 0 && file['name'] == name);
        return sent;
      }

      Future<void> nothingLeft() async {
        await stands('fromPhone', (file) => file['state'] == 'failed');
        final started = Stopwatch()..start();
        while (folder.listSync().isNotEmpty) {
          if (started.elapsed > const Duration(seconds: 5)) throw StateError('left: ${folder.listSync()}');
          await Future<void>.delayed(const Duration(milliseconds: 50));
        }
      }

      final stopped = await start('stopped');
      host.session.stopSending();
      expect(await stopped, BridgeFailure.stopped.key);
      await nothingLeft();

      final cut = await start('cut');
      network.cut();
      expect(await cut, 'mobile.files.broken');
      await nothingLeft();
      network.mend();
      await host.link(down: false);

      // The session goes on, and so do files.
      final again = failure(host.session.sendFile('again', 3, MemoryFile(someBytes(3))));
      await stands('fromPhone', (file) => file['state'] == 'asking' && file['name'] == 'again');
      await computer.tellText('save', at('again').path);
      expect(await again, isNull);
    },
    skip: skipWithoutHost,
    timeout: const Timeout(Duration(minutes: 1)),
  );
}
