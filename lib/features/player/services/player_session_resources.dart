import 'dart:async';

import 'package:uuid/uuid.dart';

import '../../../core/audio/audio_engine.dart';
import '../../../core/sync/progress_policy.dart';
import '../../../core/sync/progress_sync_policy.dart';
import '../../learning/domain/learning_session.dart';
import '../../library/domain/material_repository.dart';
import '../../progress/domain/progress_repository.dart';
import '../../progress/services/playback_progress_recorder.dart';

/// Owns the subscriptions and progress recorder for an open material.
final class PlayerSessionResources {
  LearningSession? learning;
  bool previewSuspended = false;
  Future<void> _closeTail = Future.value();
  PlaybackProgressRecorder? _progress;
  StreamSubscription<PlaybackSnapshot>? _playbackSubscription;
  StreamSubscription<LearningSessionState>? _learningSubscription;
  Future<void> Function()? _onPriorityCheckpoint;
  Future<void> Function()? _onPeriodicProgressSync;
  DateTime Function() _clock = DateTime.now;
  bool _periodicProgressSyncInFlight = false;
  Timer? _prioritySeekTimer;

  void attachLearning(
    LearningSession session,
    void Function(LearningSessionState) onState,
  ) {
    learning = session;
    _learningSubscription = session.states.listen(onState);
  }

  Future<void> startProgress({
    required AudioEngine audio,
    required ProgressRepository repository,
    required LearningMaterial material,
    required bool Function() isCurrent,
    required void Function(PlaybackSnapshot) onPlayback,
    Future<void> Function()? onPriorityCheckpoint,
    Future<void> Function()? onPeriodicProgressSync,
    DateTime Function()? clock,
    bool recordProgress = true,
  }) async {
    if (!recordProgress) {
      _onPriorityCheckpoint = null;
      _onPeriodicProgressSync = null;
      _playbackSubscription = audio.snapshots.listen((snapshot) {
        if (isCurrent() && !previewSuspended) onPlayback(snapshot);
      });
      return;
    }
    final deviceId = await repository.deviceId();
    if (!isCurrent()) return;
    _clock = clock ?? DateTime.now;
    final recorder = _progress = PlaybackProgressRecorder(
      repository: repository,
      stream: (
        ownerId: material.ownerId,
        materialId: material.id,
        deviceId: deviceId,
        sessionId: const Uuid().v4(),
      ),
      clock: _clock,
    );
    _onPriorityCheckpoint = onPriorityCheckpoint;
    _onPeriodicProgressSync = onPeriodicProgressSync;
    _playbackSubscription = audio.snapshots.listen((snapshot) {
      if (!isCurrent() || previewSuspended) return;
      unawaited(_recordSnapshot(recorder, snapshot));
      onPlayback(snapshot);
    });
  }

  Future<void> _recordSnapshot(
    PlaybackProgressRecorder recorder,
    PlaybackSnapshot snapshot,
  ) async {
    var checkpointed = false;
    try {
      checkpointed = await recorder.onPlaybackSnapshot(
        positionMs: snapshot.positionMs,
        playing: snapshot.playing,
        completed: snapshot.processingState == AudioProcessingState.completed,
      );
    } catch (_) {
      return;
    }
    if (previewSuspended) return;
    if (snapshot.processingState == AudioProcessingState.completed) {
      _flushPriorityCheckpoint();
      return;
    }
    if (!snapshot.playing || !checkpointed) return;
    _flushPeriodicProgressSync();
  }

  Future<void> savePosition(
    PlaybackSnapshot snapshot, {
    String reason = 'seek',
  }) async {
    if (previewSuspended) return;
    await _progress?.onSeekCompleted(
      snapshot.positionMs,
      playing: snapshot.playing,
      reason: reason,
    );
    if (reason == 'seek' && snapshot.playing) {
      _flushPeriodicProgressSync();
    } else {
      _flushPriorityCheckpoint(debounce: reason == 'seek');
    }
  }

  Future<void> onLifecycleExit(PlaybackSnapshot snapshot) async {
    if (previewSuspended) return;
    await _progress?.onLifecycleExit(positionMs: snapshot.positionMs);
    _flushPriorityCheckpoint();
  }

  Future<void> close(CheckpointState finalState) {
    final recorder = _progress;
    final snapshots = _playbackSubscription;
    _progress = null;
    _playbackSubscription = null;
    _prioritySeekTimer?.cancel();
    _prioritySeekTimer = null;
    final releaseLearning = closeLearning();
    final previous = _closeTail;
    final current = Future.wait<void>([
      previous,
      releaseLearning,
      () async {
        await snapshots?.cancel();
        await recorder?.dispose(finalState: finalState);
        _onPeriodicProgressSync = null;
        await _onPriorityCheckpoint?.call();
      }(),
    ]).then<void>((_) {});

    _closeTail = current;
    // A later close must wait for this close, but a completed failure
    // should not poison future retries.
    unawaited(
      current.then<void>(
        (_) {
          if (identical(_closeTail, current)) _closeTail = Future.value();
        },
        onError: (Object _, StackTrace _) {
          if (identical(_closeTail, current)) _closeTail = Future.value();
        },
      ),
    );
    return current;
  }

  Future<void> closeLearning() async {
    final subscription = _learningSubscription;
    final session = learning;
    _learningSubscription = null;
    learning = null;
    await subscription?.cancel();
    await session?.dispose();
  }

  void _flushPriorityCheckpoint({bool debounce = false}) {
    final callback = _onPriorityCheckpoint;
    if (callback == null) return;
    if (debounce) {
      _prioritySeekTimer?.cancel();
      _prioritySeekTimer = Timer(ProgressSyncPolicy.prioritySeekDebounce, () {
        _prioritySeekTimer = null;
        unawaited(callback().catchError((Object _) {}));
      });
      return;
    }
    _prioritySeekTimer?.cancel();
    _prioritySeekTimer = null;
    unawaited(callback().catchError((Object _) {}));
  }

  void _flushPeriodicProgressSync() {
    final callback = _onPeriodicProgressSync;
    if (callback == null || _periodicProgressSyncInFlight) return;
    _periodicProgressSyncInFlight = true;
    unawaited(
      callback()
          .catchError((Object _) {})
          .whenComplete(() => _periodicProgressSyncInFlight = false),
    );
  }
}
