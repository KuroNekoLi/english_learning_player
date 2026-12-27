import '../../../core/audio/audio_engine.dart';

typedef ListeningDelta = ({int seconds, bool finished});

/// Only advancing audio earns time. Count wall seconds at the selected speed,
/// and distinct ranges for completion (a loop cannot fill missing coverage).
final class ListeningMeter {
  PlaybackSnapshot? _last;
  int _at = 0;
  double _pendingMs = 0;
  final _ranges = <(int, int)>[];
  bool _credited = false;

  ListeningDelta? sample(PlaybackSnapshot current, int nowMs) {
    final previous = _last;
    final elapsed = nowMs - _at;
    _last = current;
    _at = nowMs;
    final changed = previous?.materialId != current.materialId;
    if (changed) {
      _ranges.clear();
      _credited = false;
    } else if (previous != null &&
        previous.materialId != null &&
        previous.playing &&
        previous.processingState == AudioProcessingState.ready &&
        previous.speed > 0 &&
        elapsed >= 0) {
      final step = current.positionMs - previous.positionMs;
      final wall = step / previous.speed;
      if (step > 0 && wall <= elapsed + 250) {
        _pendingMs += wall;
        _include(previous.positionMs, current.positionMs);
      }
    }
    final end = current.processingState == AudioProcessingState.completed;
    final length = current.durationMs ?? previous?.durationMs ?? 0;
    final finished =
        end &&
        !_credited &&
        !changed &&
        length > 0 &&
        current.currentLoop == null &&
        !(current.materialId ?? '').startsWith('story-') &&
        _ranges.fold<int>(0, (n, r) => n + r.$2 - r.$1) >= length * .95;
    if (finished) _credited = true;
    if (!changed && !end && current.playing && _pendingMs < 15000) return null;
    final seconds = _pendingMs ~/ 1000;
    if (seconds == 0 && !finished) return null;
    _pendingMs -= seconds * 1000;
    return (seconds: seconds, finished: finished);
  }

  void _include(int start, int end) {
    for (var i = _ranges.length - 1; i >= 0; i--) {
      final r = _ranges[i];
      if (r.$2 < start || r.$1 > end) continue;
      if (r.$1 < start) start = r.$1;
      if (r.$2 > end) end = r.$2;
      _ranges.removeAt(i);
    }
    _ranges.add((start, end));
  }
}
