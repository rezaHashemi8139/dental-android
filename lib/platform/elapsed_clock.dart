import 'dart:ffi';
import 'dart:io';

/// Time since some fixed moment, never set back by the user or the network, and counting while the phone
/// sleeps. Dart's [Stopwatch] stops during deep sleep on Android, so it would let a conversation outlive the
/// resume window in a pocket.
typedef ElapsedClock = Duration Function();

ElapsedClock elapsedClock() => Platform.isAndroid ? _bootClock() : _stopwatchClock();

/// Opened at the first reading, so a clock that cannot be opened fails there, where it is handled.
ElapsedClock _bootClock() {
  late final clock = _BootClock();
  return () => clock.read();
}

ElapsedClock _stopwatchClock() {
  final watch = Stopwatch()..start();
  return () => watch.elapsed;
}

final class _Timespec extends Struct {
  @Long()
  external int seconds;

  @Long()
  external int nanoseconds;
}

/// `clock_gettime(CLOCK_BOOTTIME)`: read synchronously, so the check runs before the next frame.
class _BootClock {
  static const _clockBootTime = 7;
  static const _microsecond = 1000;

  static final _libc = DynamicLibrary.process();
  static final _malloc = _libc.lookupFunction<Pointer<Void> Function(Size), Pointer<Void> Function(int)>('malloc');
  static final _clockGetTime = _libc
      .lookupFunction<Int Function(Int, Pointer<_Timespec>), int Function(int, Pointer<_Timespec>)>('clock_gettime');

  /// Kept for the app's life.
  final Pointer<_Timespec> _time = _malloc(sizeOf<_Timespec>()).cast();

  Duration read() {
    if (_time == nullptr || _clockGetTime(_clockBootTime, _time) != 0) {
      throw StateError('CLOCK_BOOTTIME is not readable');
    }
    return Duration(seconds: _time.ref.seconds, microseconds: _time.ref.nanoseconds ~/ _microsecond);
  }
}
