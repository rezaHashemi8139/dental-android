import 'dart:async';

import 'package:flutter/services.dart';
import 'package:permission_handler/permission_handler.dart';

/// Why no photo, sound or recording came.
enum MediaRefusal { tooLarge, tooLong, unreadable, unavailable }

class MediaFailure implements Exception {
  const MediaFailure(this.reason);

  final MediaRefusal reason;
}

class PickedPhotos {
  const PickedPhotos(this.photos, {this.tooMany = 0, this.unreadable = 0});

  /// JPEGs, ready to send: at most 1,600 pixels long and 2 MiB, without EXIF.
  final List<Uint8List> photos;

  /// Picked beyond the maximum, and left out.
  final int tooMany;
  final int unreadable;
}

/// Whether Android lets the app use the microphone. After [refusedForGood] it does not ask again: only the phone's
/// settings help.
enum MicrophoneAccess { granted, refused, refusedForGood }

sealed class MediaEvent {
  const MediaEvent();
}

/// The recording goes on; at [isFull] it ended by itself after two minutes and waits for [PhoneMedia.stopRecording].
class Heard extends MediaEvent {
  const Heard(this.length, {required this.level, required this.isFull});

  final Duration length;

  /// 0 to 1.
  final double level;
  final bool isFull;
}

/// The app left the screen while it recorded (AC-31).
class RecordingDiscarded extends MediaEvent {
  const RecordingDiscarded();
}

class Played extends MediaEvent {
  const Played(this.position, {required this.isOver});

  final Duration position;
  final bool isOver;
}

/// Photos and sound of this phone, in memory only (FR-25 to FR-27, FR-36). The phone's side is PhoneMedia.kt.
/// Sound is always the server's one WAV form, whatever was picked.
class PhoneMedia {
  PhoneMedia() {
    _channel.setMethodCallHandler(_onEvent);
  }

  static const _channel = MethodChannel('ir.dental.mobile/media');

  final _events = StreamController<MediaEvent>.broadcast(sync: true);

  Stream<MediaEvent> get events => _events.stream;

  /// Android's own picker for at most [max] photos. Null: nothing was picked, or [reset] came first.
  Future<PickedPhotos?> pickPhotos(int max) async {
    final picked = await _call<Map<Object?, Object?>>('pickPhotos', max);
    if (picked == null) return null;
    return PickedPhotos(
      (picked['photos']! as List).cast<Uint8List>(),
      tooMany: picked['tooMany']! as int,
      unreadable: picked['unreadable']! as int,
    );
  }

  /// A photo as in [pickPhotos] from one NV21 frame of the live picture, turned clockwise by [degrees]. Null as there.
  Future<Uint8List?> photoFromFrame(Uint8List nv21, {required int width, required int height, required int degrees}) =>
      _call('photoFromFrame', {'nv21': nv21, 'width': width, 'height': height, 'degrees': degrees});

  /// Android's own picker for one sound file of at most 10 MiB and three minutes. Null as in [pickPhotos], or after
  /// [stopReading].
  Future<Uint8List?> pickAudio() => _call('pickAudio');

  /// The colleague no longer waits for a picked file.
  Future<void> stopReading() => _call<void>('stopReading');

  /// Asks for the microphone if Android has not asked yet; records only when it may be used.
  Future<MicrophoneAccess> startRecording() async {
    final permission = await Permission.microphone.request();
    if (!permission.isGranted) {
      return permission.isPermanentlyDenied ? MicrophoneAccess.refusedForGood : MicrophoneAccess.refused;
    }
    await _call<void>('startRecording');
    return MicrophoneAccess.granted;
  }

  /// Null when nothing was recorded.
  Future<Uint8List?> stopRecording() => _call('stopRecording');

  Future<void> play(Uint8List sound) => _call<void>('play', sound);

  Future<void> stopPlaying() => _call<void>('stopPlaying');

  /// Ends and forgets everything above and empties the app's own cache folder (AC-39).
  Future<void> reset() => _call<void>('reset');

  Future<T?> _call<T>(String method, [Object? argument]) async {
    try {
      return await _channel.invokeMethod<T>(method, argument);
    } on PlatformException catch (failure) {
      switch (failure.code) {
        case 'STOPPED':
          return null;
        case 'TOO_LARGE':
          throw const MediaFailure(MediaRefusal.tooLarge);
        case 'TOO_LONG':
          throw const MediaFailure(MediaRefusal.tooLong);
        case 'UNREADABLE':
          throw const MediaFailure(MediaRefusal.unreadable);
      }
      throw const MediaFailure(MediaRefusal.unavailable);
    }
  }

  Future<void> _onEvent(MethodCall call) async {
    Duration millis(String name) => Duration(milliseconds: (call.arguments as Map)[name] as int);
    switch (call.method) {
      case 'heard':
        final values = call.arguments as Map;
        _events.add(Heard(millis('millis'), level: values['level'] as double, isFull: values['isFull'] as bool));
      case 'recordingDiscarded':
        _events.add(const RecordingDiscarded());
      case 'played':
        _events.add(Played(millis('millis'), isOver: (call.arguments as Map)['isOver'] as bool));
    }
  }
}
