import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/widgets.dart' show TextEditingController;

import '../bridge/bridge_client.dart';
import '../platform/phone_media.dart';

/// What stands in the place of the message box while a sound is made, checked and turned into text.
sealed class VoiceStep {
  const VoiceStep();
}

class Recording extends VoiceStep {
  const Recording(this.length, this.level);

  final Duration length;

  /// 0 to 1.
  final double level;
}

/// The picker is open, or the picked file is being read.
class PreparingSound extends VoiceStep {
  const PreparingSound();
}

/// A recording or file to listen to, then to send or drop.
class SoundReady extends VoiceStep {
  const SoundReady(this.sound, this.kind, {this.position});

  final Uint8List sound;
  final AttachmentKind kind;

  /// Where the playing is; null when it does not play.
  final Duration? position;

  /// The phone's one WAV form: 16 kHz, mono, 16 bit.
  Duration get length => Duration(milliseconds: (sound.length - _wavHeader) * 1000 ~/ _wavBytesPerSecond);

  static const _wavHeader = 44;
  static const _wavBytesPerSecond = 32000;
}

/// On its way to the computer, or being turned into text there.
class Transcribing extends VoiceStep {
  const Transcribing(this.kind, this.sent);

  final AttachmentKind kind;

  /// How much arrived, 0 to 1.
  final double sent;
}

/// The text to check: [Attachments.transcript].
class TranscriptReady extends VoiceStep {
  const TranscriptReady();
}

/// Photos and sound of the next message, in memory only and dropped with the connection (FR-25 to FR-27, FR-36).
class Attachments extends ChangeNotifier {
  Attachments(this._bridge, this._media) {
    _events = _media.events.listen(_onMedia);
  }

  final BridgeClient _bridge;
  final PhoneMedia _media;
  late final StreamSubscription<MediaEvent> _events;

  /// What the computer takes now.
  MediaAccess access = const MediaAccess();
  final photos = <Uint8List>[];
  bool readingPhotos = false;
  VoiceStep? voice;

  /// What was said, for the colleague to correct.
  final transcript = TextEditingController();

  BridgeFailure? failure;

  /// [failure] is a refused permission that only the phone's settings can give.
  bool offersSettings = false;

  /// How much of the photos of the message on its way arrived, 0 to 1; null when none are.
  double? sentPhotos;

  /// Count up when an answer still awaited is no longer wanted.
  int _photoRound = 0;
  int _voiceRound = 0;

  /// Android's question is open.
  bool _askingForMicrophone = false;

  bool get transcribing => voice is Transcribing;

  void allow(MediaAccess value) {
    final wasOn = access.voice;
    access = value;
    if (photos.length > value.photos) photos.removeRange(value.photos, photos.length);
    // A text that is already there can still be sent.
    if (wasOn && !value.voice && voice is! TranscriptReady) return drop();
    notifyListeners();
  }

  /// [settings]: only the phone's settings help.
  void tell(BridgeFailure? value, {bool settings = false}) {
    failure = value;
    offersSettings = settings;
    notifyListeners();
  }

  void closeMessage() => tell(null);

  // Photos.

  bool get _full => photos.length >= access.photos;

  /// Says so when no other photo fits.
  bool hasRoom() {
    tell(_full ? _tooMany : null);
    return !_full;
  }

  BridgeFailure get _tooMany => BridgeFailure('mobile.photos.max', {'number': '${access.photos}'});

  Future<void> pickPhotos() async {
    if (readingPhotos || !hasRoom()) return;
    final round = _photoRound;
    readingPhotos = true;
    notifyListeners();
    PickedPhotos? picked;
    BridgeFailure? failed;
    try {
      picked = await _media.pickPhotos(access.photos - photos.length);
    } on MediaFailure {
      failed = const BridgeFailure('mobile.photos.unreadable', {'number': '1'});
    }
    if (round != _photoRound) return;
    readingPhotos = false;
    if (picked != null) {
      photos.addAll(picked.photos.take(access.photos - photos.length));
      if (picked.unreadable > 0) {
        failed = BridgeFailure('mobile.photos.unreadable', {'number': '${picked.unreadable}'});
      } else if (picked.tooMany > 0) {
        failed = _tooMany;
      }
    }
    tell(failed);
  }

  void addPhoto(Uint8List photo) {
    if (hasRoom()) photos.add(photo);
    notifyListeners();
  }

  void removePhoto(int index) {
    photos.removeAt(index);
    tell(null);
  }

  void photosOnTheirWay(double? sent) {
    sentPhotos = sent;
    notifyListeners();
  }

  /// The computer took the message with [number] photos: they leave the message box, and are returned for the
  /// conversation.
  List<Uint8List> photosTaken(int number) {
    final taken = number > 0 ? [...photos] : const <Uint8List>[];
    if (number > 0) photos.clear();
    sentPhotos = null;
    notifyListeners();
    return taken;
  }

  // Sound.

  Future<void> record() async {
    if (voice != null || _askingForMicrophone) return;
    tell(null);
    final round = _voiceRound;
    final MicrophoneAccess answer;
    _askingForMicrophone = true;
    try {
      answer = await _media.startRecording();
    } on MediaFailure {
      if (round == _voiceRound) tell(const BridgeFailure('assistant.voice.errors.microphone'));
      return;
    } finally {
      _askingForMicrophone = false;
    }
    if (round != _voiceRound || voice != null) {
      if (answer == MicrophoneAccess.granted) await _quietly(_media.stopRecording);
      return;
    }
    switch (answer) {
      case MicrophoneAccess.granted:
        _step(const Recording(Duration.zero, 0));
      case MicrophoneAccess.refused:
        tell(const BridgeFailure('mobile.voice.askAgain'));
      case MicrophoneAccess.refusedForGood:
        tell(const BridgeFailure('mobile.voice.denied'), settings: true);
    }
  }

  Future<void> finishRecording() async {
    if (voice is! Recording) return;
    final round = ++_voiceRound;
    // Locks the button; the answer comes at once.
    _step(const PreparingSound());
    Uint8List? sound;
    try {
      sound = await _media.stopRecording();
    } on MediaFailure {
      sound = null;
    }
    if (round != _voiceRound) return;
    if (sound == null) {
      voice = null;
      tell(const BridgeFailure('assistant.voice.errors.empty'));
    } else {
      _step(SoundReady(sound, AttachmentKind.recording));
    }
  }

  Future<void> pickSound() async {
    if (voice != null) return;
    final round = ++_voiceRound;
    voice = const PreparingSound();
    tell(null);
    Uint8List? sound;
    BridgeFailure? failed;
    try {
      sound = await _media.pickAudio();
    } on MediaFailure catch (failure) {
      failed = BridgeFailure(switch (failure.reason) {
        MediaRefusal.tooLarge => 'mobile.audio.tooLarge',
        MediaRefusal.tooLong => 'mobile.audio.tooLong',
        MediaRefusal.unreadable || MediaRefusal.unavailable => 'mobile.audio.unreadable',
      });
    }
    if (round != _voiceRound) return;
    voice = sound == null ? null : SoundReady(sound, AttachmentKind.audioFile);
    tell(failed);
  }

  Future<void> togglePlaying() async {
    final ready = voice;
    if (ready is! SoundReady) return;
    if (ready.position != null) {
      _step(SoundReady(ready.sound, ready.kind));
      return _quietly(_media.stopPlaying);
    }
    _step(SoundReady(ready.sound, ready.kind, position: Duration.zero));
    try {
      await _media.play(ready.sound);
    } on MediaFailure {
      if (voice is SoundReady) _step(SoundReady(ready.sound, ready.kind));
    }
  }

  /// The computer turns the sound into text; the colleague checks it before anything is asked (FR-27).
  Future<void> transcribe() async {
    final ready = voice;
    if (ready is! SoundReady) return;
    final round = ++_voiceRound;
    if (ready.position != null) unawaited(_quietly(_media.stopPlaying));
    voice = Transcribing(ready.kind, 0);
    tell(null);
    String? text;
    BridgeFailure? failed;
    try {
      text = await _bridge.transcribe(
        ready.kind,
        ready.sound,
        onProgress: (sent) {
          if (round == _voiceRound) _step(Transcribing(ready.kind, sent));
        },
      );
    } catch (error) {
      failed = error is BridgeFailure ? error : BridgeFailure.unexpected;
    }
    if (round != _voiceRound) return;
    if (text != null) {
      transcript.text = text;
      return _step(const TranscriptReady());
    }
    // It can be sent again: nothing of it was used.
    voice = SoundReady(ready.sound, ready.kind);
    tell(failed?.key == BridgeFailure.stopped.key ? null : failed);
  }

  /// The bin, the × and «انصراف». A sound at the computer is stopped with «توقف» instead.
  void drop() {
    final dropped = voice;
    _voiceRound++;
    voice = null;
    tell(null);
    unawaited(
      _quietly(() async {
        switch (dropped) {
          case Recording():
            await _media.stopRecording();
          case PreparingSound():
            await _media.stopReading();
          case SoundReady(:final position):
            if (position != null) await _media.stopPlaying();
          case Transcribing():
            await _bridge.stopTurn();
          case TranscriptReady():
            transcript.clear();
            await _bridge.discardTranscript();
          case null:
        }
      }),
    );
  }

  /// The computer took the text of the sound as a message.
  void transcriptTaken() {
    if (voice is! TranscriptReady) return;
    transcript.clear();
    _step(null);
  }

  /// Everything goes with the connection (FR-20).
  void clear() {
    _photoRound++;
    _voiceRound++;
    access = const MediaAccess();
    photos.clear();
    readingPhotos = false;
    sentPhotos = null;
    voice = null;
    transcript.clear();
    tell(null);
    unawaited(_quietly(_media.reset));
  }

  void _step(VoiceStep? value) {
    voice = value;
    notifyListeners();
  }

  void _onMedia(MediaEvent event) {
    switch ((event, voice)) {
      case (Heard(:final length, :final level, :final isFull), Recording()):
        _step(Recording(length, level));
        if (isFull) unawaited(finishRecording());
      case (RecordingDiscarded(), Recording()):
        _voiceRound++;
        _step(null);
      case (Played(:final position, :final isOver), SoundReady(:final sound, :final kind, position: _?)):
        _step(SoundReady(sound, kind, position: isOver ? null : position));
      default:
    }
  }

  static Future<void> _quietly(Future<void> Function() work) async {
    try {
      await work();
    } catch (_) {}
  }

  /// For the demo list only: steps that need a camera, microphone or file otherwise.
  void show({VoiceStep? step, Uint8List? photo}) {
    assert(!kReleaseMode, 'the demo list is not in a release');
    if (photo != null) photos.add(photo);
    if (step != null) voice = step;
    notifyListeners();
  }

  @override
  void dispose() {
    _events.cancel();
    transcript.dispose();
    super.dispose();
  }
}
