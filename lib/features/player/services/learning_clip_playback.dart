import 'dart:async';

import 'package:flutter/foundation.dart' show kDebugMode;

import '../../../core/diagnostics/playback_diagnostics.dart';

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
    PlaybackTrace? diagnostics,
  }) async {
    if (_active != null || !isCurrent()) {
      if (kDebugMode) {
        diagnostics?.event('rejected', {'reason': 'clip_busy_or_stale'});
      }
      return false;
    }
    final before = audio.snapshot;
    final duration = before.durationMs;
    final end = duration == null
        ? requested.endMs
        : requested.endMs.clamp(0, duration);
    final start = requested.startMs;
    if (before.materialId == null || start >= end) {
      if (kDebugMode) {
        diagnostics?.event('rejected', {'reason': 'invalid_range'});
      }
      return false;
    }
    if (kDebugMode) {
      diagnostics?.snapshot('clip_before', before);
      diagnostics?.event('clip_range', {'startMs': start, 'endMs': end});
    }
    final run = _ClipRun(diagnostics: kDebugMode ? diagnostics : null);
    _active = run;
    bool owned() =>
        isCurrent() && audio.snapshot.materialId == before.materialId;
    bool ready() => owned() && !run.cancelled && (mayStart?.call() ?? true);
    StreamSubscription<PlaybackSnapshot>? subscription;
    var completed = false, interrupted = false;
    var stopReason = 'guard_revoked';
    int? finalPosition;
    void stopAt(String reason, PlaybackSnapshot snapshot) {
      if (kDebugMode && !run.completion.isCompleted) {
        stopReason = reason;
        finalPosition = snapshot.positionMs;
        diagnostics?.snapshot('stop_snapshot', snapshot);
        diagnostics?.event('stop_detected', {'reason': reason});
      }
    }

    suspend(true);
    try {
      await audio.pause();
      if (kDebugMode) diagnostics?.snapshot('after_pause', audio.snapshot);
      if (!ready()) return false;
      await audio.setSentenceLoop(null);
      if (kDebugMode) diagnostics?.snapshot('after_clear_loop', audio.snapshot);
      if (!ready()) return false;
      await audio.seekTo(Duration(milliseconds: start));
      if (kDebugMode) diagnostics?.snapshot('after_seek', audio.snapshot);
      if (!ready()) return false;
      var began = false;
      subscription = audio.snapshots.listen(
        (snapshot) {
          if (kDebugMode) {
            diagnostics?.snapshot('snapshot', snapshot, sample: true);
          }
          if (!owned() ||
              snapshot.processingState == AudioProcessingState.error ||
              snapshot.error != null) {
            if (kDebugMode) {
              stopAt(!owned() ? 'ownership_lost' : 'audio_error', snapshot);
            }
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
            if (kDebugMode) stopAt('range_end', snapshot);
            completed = true;
            run.finish();
          } else if (snapshot.processingState ==
                  AudioProcessingState.completed ||
              !snapshot.playing ||
              snapshot.positionMs < start) {
            if (kDebugMode) {
              stopAt(
                snapshot.processingState == AudioProcessingState.completed
                    ? 'backend_completed'
                    : !snapshot.playing
                    ? 'playing_false'
                    : 'position_before_range',
                snapshot,
              );
            }
            interrupted = true;
            run.finish();
          }
        },
        onError: (Object error, StackTrace _) {
          if (kDebugMode) {
            stopReason = 'snapshot_stream_error';
            diagnostics?.event('stream_error', {
              'type': error.runtimeType.toString(),
            });
          }
          interrupted = true;
          run.finish();
        },
        onDone: () {
          if (kDebugMode) stopReason = 'snapshot_stream_closed';
          interrupted = true;
          run.finish();
        },
      );
      if (!ready()) return false;
      if (kDebugMode) diagnostics?.event('play_command');
      await audio.play();
      if (kDebugMode) diagnostics?.snapshot('after_play', audio.snapshot);
      final started = audio.snapshot;
      if (!began && !run.completion.isCompleted) {
        if (started.playing &&
            started.positionMs >= start &&
            started.positionMs < end &&
            started.processingState != AudioProcessingState.completed) {
          began = true;
        } else {
          if (kDebugMode) stopAt('play_not_started', started);
          interrupted = true;
          run.finish();
        }
      }
      await run.completion.future;
      return completed && !run.cancelled && !interrupted;
    } catch (error) {
      if (kDebugMode) {
        stopReason = 'clip_exception';
        diagnostics?.event('clip_error', {
          'type': error.runtimeType.toString(),
        });
      }
      interrupted = true;
      return false;
    } finally {
      if (kDebugMode) {
        diagnostics?.event('clip_result', {
          'reason': run.cancelled ? 'cancelled' : stopReason,
          'success': completed && !run.cancelled && !interrupted,
          'lastPositionMs': finalPosition ?? audio.snapshot.positionMs,
          'expectedEndMs': end,
        });
      }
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
        if (kDebugMode) diagnostics?.snapshot('after_restore', audio.snapshot);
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
    if (kDebugMode) {
      run.diagnostics?.event('stop_command', {'resumePlaying': resumePlaying});
    }
    run.cancelled = true;
    if (!resumePlaying) run.resumePlaying = false;
    run.finish();
    await run.done.future;
  }
}

final class _ClipRun {
  _ClipRun({this.diagnostics});
  final PlaybackTrace? diagnostics;
  final completion = Completer<void>();
  final done = Completer<void>();
  bool cancelled = false;
  bool resumePlaying = true;
  void finish() {
    if (!completion.isCompleted) completion.complete();
  }
}
