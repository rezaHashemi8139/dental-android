import 'package:flutter/services.dart';

import '../bridge/bridge_client.dart' show FileReader, FileWriter;

/// The phone has no app to pick or save a file with, or the file cannot be opened.
class PhoneFileFailure implements Exception {
  const PhoneFileFailure();
}

/// A file the colleague picked, open for reading until [close].
class PickedFile implements FileReader {
  const PickedFile._(this._id, this.name, this.size);

  final int _id;
  final String name;
  final int size;

  @override
  Future<Uint8List> read(int length) async => (await PhoneFiles._call<Uint8List>('read', [_id, length]))!;

  Future<void> close() => PhoneFiles._call<void>('close', _id);
}

/// A new file where the colleague wants it.
class SavedFile implements FileWriter {
  const SavedFile._(this._id);

  final int _id;

  @override
  Future<void> write(Uint8List bytes) => PhoneFiles._call<void>('write', [_id, bytes]);

  @override
  Future<void> finish() => PhoneFiles._call<void>('finish', _id);

  @override
  Future<void> discard() => PhoneFiles._call<void>('discard', _id);
}

/// Files of this phone, picked and saved with Android's own screens: the app needs no permission and reaches only what the
/// colleague chose. The phone's side is PhoneFiles.kt.
class PhoneFiles {
  const PhoneFiles();

  static const _channel = MethodChannel('ir.dental.mobile/files');

  /// Null: nothing was picked.
  Future<PickedFile?> pick() async {
    final picked = await _call<Map<Object?, Object?>>('pick');
    if (picked == null) return null;
    return PickedFile._(picked['id']! as int, picked['name']! as String, picked['size']! as int);
  }

  /// Asks where to save a file, with [name] proposed. Null: the colleague did not choose.
  Future<FileWriter?> create(String name) async {
    final id = await _call<int>('create', name);
    return id == null ? null : SavedFile._(id);
  }

  /// The screen stays on while a file is on its way: a sleeping phone cuts the network.
  Future<void> keepAwake({required bool on}) => _call<void>('keepAwake', on);

  /// Closes every file and deletes the unfinished ones.
  Future<void> reset() => _call<void>('reset');

  static Future<T?> _call<T>(String method, [Object? argument]) async {
    try {
      return await _channel.invokeMethod<T>(method, argument);
    } on PlatformException {
      throw const PhoneFileFailure();
    }
  }
}
