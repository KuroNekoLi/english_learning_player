import 'dart:async';

import '../../../core/audio/audio_engine.dart';

/// In-place specialization of original-context preview: the open source is
/// borrowed rather than reloaded, preserving remote/cache resource ownership.
final class LearningClipPlayback {
  LearningClipPlayback(this.audio);
  final AudioEngine audio;
  _ClipRun? _active;
  bool get active => _active != null;

  Future<bool> play(
    TimeRange requested, {
    required bool Function() isCurrent,
    required void Function(bool) suspend,
    bool Function()? mayStart,
  }) async {
    if (_active != null || !isCurrent()) return false;
    final before = audio.snapshot;
    final duration = before.durationMs;
    final end = duration == null
        ? requested.endMs
        : requested.endMs.clamp(0, duration);
    final start = requested.startMs;
    if (before.materialId == null || start >= end) return false;
    final run = _ClipRun();
    _active = run;
    bool owned() =>
        isCurrent() && audio.snapshot.materialId == before.materialId;
    bool ready() => owned() && !run.cancelled && (mayStart?.call() ?? true);
    StreamSubscription<PlaybackSnapshot>? subscription;
    var completed = false, interrupted = false;
    suspend(true);
    try {
      await audio.pause();
      if (!ready()) return false;
      await audio.setSentenceLoop(null);
      if (!ready()) return false;
      await audio.seekTo(Duration(milliseconds: start));
      if (!ready()) return false;
      var began = false;
      subscription = audio.snapshots.listen(
        (snapshot) {
          if (!owned() ||
              snapshot.processingState == AudioProcessingState.error ||
              snapshot.error != null) {
            interrupted = true;
            run.finish();
            return;
          }
          // Subscription may replay the paused post-seek state, or a
          // backend's terminal state from the previous playback. Neither
          // can certify that this new sentence actually played.
          if (!began) {
            if (!snapshot.playing) return;
            if (snapshot.positionMs < start ||
                snapshot.positionMs >= end ||
                snapshot.processingState == AudioProcessingState.completed) {
              return;
            }
            began = true;
          }
          if (snapshot.positionMs >= end) {
            completed = true;
            run.finish();
          } else if (snapshot.processingState ==
                  AudioProcessingState.completed ||
              !snapshot.playing ||
              snapshot.positionMs < start) {
            interrupted = true;
            run.finish();
          }
        },
        onError: (Object _, StackTrace _) {
          interrupted = true;
          run.finish();
        },
        onDone: () {
          interrupted = true;
          run.finish();
        },
      );
      if (!ready()) return false;
      await audio.play();
      final started = audio.snapshot;
      if (!began && !run.completion.isCompleted) {
        if (started.playing &&
            started.positionMs >= start &&
            started.positionMs < end &&
            started.processingState != AudioProcessingState.completed) {
          began = true;
        } else {
          interrupted = true;
          run.finish();
        }
      }
      await run.completion.future;
      return completed && !run.cancelled && !interrupted;
    } catch (_) {
      interrupted = true;
      return false;
    } finally {
      try {
        await subscription?.cancel();
        if (owned()) {
          await audio.pause();
          if (owned()) await audio.setSentenceLoop(before.currentLoop);
          if (owned()) {
            await audio.seekTo(Duration(milliseconds: before.positionMs));
          }
          if (owned() && before.playing && run.resumePlaying && !interrupted) {
            await audio.play();
          }
        }
      } finally {
        if (identical(_active, run)) {
          _active = null;
          suspend(false);
        }
        run.done.complete();
      }
    }
  }

  Future<void> stop({bool resumePlaying = true}) async {
    final run = _active;
    if (run == null) return;
    run.cancelled = true;
    if (!resumePlaying) run.resumePlaying = false;
    run.finish();
    await run.done.future;
  }
}

final class _ClipRun {
  final completion = Completer<void>();
  final done = Completer<void>();
  bool cancelled = false;
  bool resumePlaying = true;
  void finish() {
    if (!completion.isCompleted) completion.complete();
  }
}
