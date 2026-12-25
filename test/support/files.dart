import 'dart:math';
import 'dart:typed_data';

import 'package:dental_mobile/bridge/bridge_client.dart';

/// A file in memory.
class MemoryFile implements FileReader {
  MemoryFile(this.content);

  final Uint8List content;
  int _at = 0;

  @override
  Future<Uint8List> read(int length) async {
    final start = _at;
    _at = min(start + length, content.length);
    return Uint8List.sublistView(content, start, _at);
  }
}

/// A new file in memory.
class MemoryTarget implements FileWriter {
  final _written = BytesBuilder();

  /// Nothing more can be written, as on a full phone.
  bool full = false;
  bool finished = false;
  bool discarded = false;

  Uint8List get content => _written.toBytes();

  @override
  Future<void> write(Uint8List bytes) async {
    if (full) throw StateError('full');
    _written.add(bytes);
  }

  @override
  Future<void> finish() async => finished = true;

  @override
  Future<void> discard() async => discarded = true;
}

Uint8List someBytes(int length) => Uint8List.fromList([for (var i = 0; i < length; i++) i * 7 & 0xff]);
