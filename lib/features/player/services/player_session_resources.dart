import 'dart:async';

import 'package:uuid/uuid.dart';

import '../../../core/audio/audio_engine.dart';
import '../../../core/sync/progress_policy.dart';
import '../../learning/domain/learning_session.dart';
import '../../library/material_repository.dart';
import '../../progress/data/progress_repository.dart';
import '../../progress/services/playback_progress_recorder.dart';

/// Owns the subscriptions and progress recorder for an open material.
final class PlayerSessionResources {
  LearningSession? learning;
  bool previewSuspended = false;
  Future<void> _closeTail = Future.value();
  PlaybackProgressRecorder? _progress;
  StreamSubscription<PlaybackSnapshot>? _playbackSubscription;
  StreamSubscription<LearningSessionState>? _learningSubscription;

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
  }) async {
    final deviceId = await repository.deviceId();
    if (!isCurrent()) return;
    final recorder = _progress = PlaybackProgressRecorder(
      repository: repository,
      stream: (
        ownerId: material.ownerId,
        materialId: material.id,
        deviceId: deviceId,
        sessionId: const Uuid().v4(),
      ),
      clock: DateTime.now,
    );
    _onPriorityCheckpoint = onPriorityCheckpoint;
    _playbackSubscription = audio.snapshots.listen((snapshot) {
      if (!isCurrent() || previewSuspended) return;
      unawaited(
        recorder
            .onPlaybackSnapshot(
              positionMs: snapshot.positionMs,
              playing: snapshot.playing,
            )
            .catchError((Object _) {}),
      );
      onPlayback(snapshot);
    });
  }

  Future<void> savePosition(PlaybackSnapshot snapshot) async {
    if (previewSuspended) return;
    await _progress?.onSeekCompleted(
      snapshot.positionMs,
      playing: snapshot.playing,
    );
    _flushPriorityCheckpoint();
  }

  Future<void> onLifecycleExit(PlaybackSnapshot snapshot) async {
    if (previewSuspended) return;
    await _progress?.onLifecycleExit(positionMs: snapshot.positionMs);
  }

  Future<void> close(CheckpointState finalState) {
    final recorder = _progress;
    final snapshots = _playbackSubscription;
    _progress = null;
    _playbackSubscription = null;
    final releaseLearning = closeLearning();
    final previous = _closeTail;
    final current = Future.wait<void>([
      previous,
      releaseLearning,
      () async {
        await snapshots?.cancel();
        await recorder?.dispose(finalState: finalState);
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

  Future<void> Function()? _onPriorityCheckpoint;

  void _flushPriorityCheckpoint() {
    final callback = _onPriorityCheckpoint;
    if (callback == null) return;
    unawaited(callback().catchError((Object _) {}));
  }
}
