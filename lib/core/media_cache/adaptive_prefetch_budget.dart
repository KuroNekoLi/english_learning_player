import 'dart:async';
import 'dart:math';

/// A conservative shared byte budget, not a time-to-byte seek map.
/// Only actual origin fetches consume it, after single-flight and cache lookup.
/// Native clients cannot reset it by opening new HTTP ranges.
final class AdaptivePrefetchBudget {
  AdaptivePrefetchBudget({
    this.burstBytes = 3 * 1024 * 1024,
    this.initialBytesPerSecond = 96 * 1024,
    this.minBytesPerSecond = 32 * 1024,
    this.maxBytesPerSecond = 512 * 1024,
    Duration Function()? elapsed,
    Future<void> Function(Duration)? sleep,
  }) : _elapsed = elapsed ?? (Stopwatch()..start()).elapsedGetter,
       _sleep = sleep ?? Future<void>.delayed,
       _available = burstBytes.toDouble() {
    if (burstBytes <= 0 ||
        minBytesPerSecond <= 0 ||
        maxBytesPerSecond < minBytesPerSecond ||
        initialBytesPerSecond < minBytesPerSecond ||
        initialBytesPerSecond > maxBytesPerSecond) {
      throw ArgumentError('Invalid prefetch budget');
    }
    _last = _elapsed();
  }

  final int burstBytes,
      initialBytesPerSecond,
      minBytesPerSecond,
      maxBytesPerSecond;
  final Duration Function() _elapsed;
  final Future<void> Function(Duration) _sleep;
  late Duration _last;
  double _available;
  double? _average;
  double _speed = 1;
  bool _playing = false;
  bool _activeClip = false;
  int? _positionMs;
  int? _bufferedMs;
  Duration? _lastGrant;
  double get availableBytes {
    _refill();
    return _available;
  }

  Duration _interactiveUntil = const Duration(seconds: 20);

  int get rate =>
      ((_average == null ? initialBytesPerSecond : _average! * 3 * _speed)
              .round())
          .clamp(minBytesPerSecond, maxBytesPerSecond);

  void _refill() {
    final now = _elapsed();
    final ahead = (_bufferedMs ?? 0) - (_positionMs ?? 0);
    final refillPlaying = _playing && ahead < 60000 && !_activeClip;
    final until = refillPlaying ? now : minDuration(now, _interactiveUntil);
    final micros = (until - _last).inMicroseconds;
    if (micros > 0) {
      _available = min(
        burstBytes.toDouble(),
        _available + micros * rate / 1000000,
      );
    }
    _last = now;
  }

  void configure({required int bytes, required Duration? duration}) {
    _refill();
    if (duration != null && duration.inMilliseconds > 0) {
      _average = bytes * 1000 / duration.inMilliseconds;
    }
  }

  void setPlaying(bool value) {
    _refill();
    _playing = value;
    if (!value) _interactiveUntil = _elapsed();
  }

  void setSpeed(double value) {
    if (!value.isFinite || value <= 0) return;
    _refill();
    _speed = value;
  }

  void progress(int positionMs, int bufferedMs) {
    _refill();
    _positionMs = positionMs;
    _bufferedMs = bufferedMs;
  }

  void clip(bool active) {
    _refill();
    _activeClip = active;
    // Rebuilding the decoder is allowed a bounded recovery window, not
    // a fresh full burst. Actual cache hits remain unlimited.
    _interactiveUntil = _elapsed() + const Duration(seconds: 20);
  }

  void seek(int fromMs, int toMs, int bufferedMs) {
    _refill();
    _positionMs = toMs;
    _bufferedMs = toMs;
    // A backward/in-buffer seek must not refill the initial startup burst.
    // Allow forward discontinuities a small, rate-limited rescue grant.
    if (toMs > bufferedMs && toMs - fromMs > 30000) {
      final now = _elapsed();
      if (_lastGrant == null ||
          now - _lastGrant! >= const Duration(seconds: 10)) {
        _available = max(
          _available,
          min(burstBytes, 2 * 1024 * 1024).toDouble(),
        );
        _lastGrant = now;
      }
    }
    _interactiveUntil = _elapsed() + const Duration(seconds: 20);
  }

  /// Start or reopen without refilling existing credits.
  void interactive() {
    _refill();
    _positionMs = null;
    _bufferedMs = null;
    _activeClip = false;
    _interactiveUntil = _elapsed() + const Duration(seconds: 20);
  }

  Future<void> acquire(
    int bytes,
    Future<void> cancelled,
    bool Function() isCancelled,
  ) async {
    if (bytes <= 0 || bytes > burstBytes) {
      throw ArgumentError('Invalid budget charge');
    }
    while (!isCancelled()) {
      _refill();
      if (_available >= bytes) {
        _available -= bytes;
        return;
      }
      final wait = ((bytes - _available) / rate * 1000).ceil().clamp(10, 200);
      await Future.any([_sleep(Duration(milliseconds: wait)), cancelled]);
    }
    throw StateError('Prefetch cancelled');
  }
}

Duration minDuration(Duration a, Duration b) => a < b ? a : b;

extension on Stopwatch {
  Duration Function() get elapsedGetter =>
      () => elapsed;
}
