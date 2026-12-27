import '../../../core/sync/progress_policy.dart';
import '../../../core/sync/progress_sync_policy.dart';
import '../domain/progress_repository.dart';

/// Converts playback events into durable local checkpoints. Remote sync is
/// deliberately outside this recorder so remote data can never seek a player.
final class PlaybackProgressRecorder {
  PlaybackProgressRecorder({
    required this._repository,
    required this._stream,
    required this._clock,
    this.interval = ProgressSyncPolicy.localCheckpointInterval,
  });

  final ProgressRepository _repository;
  final ProgressStream _stream;
  final DateTime Function() _clock;
  final Duration interval;
  DateTime? _lastCheckpointAt;
  int? _lastPositionMs;
  CheckpointState? _lastState;
  bool _wasPlaying = false;
  Future<void> _writes = Future<void>.value();
  bool _disposed = false;

  Future<bool> onPlaybackSnapshot({
    required int positionMs,
    required bool playing,
    bool completed = false,
  }) async {
    _ensureActive();
    final now = _clock().toUtc();
    final startedPlaying = playing && !_wasPlaying;
    final stoppedPlaying = !playing && _wasPlaying;
    _wasPlaying = playing;
    final shouldWrite =
        _lastCheckpointAt == null ||
        completed ||
        startedPlaying ||
        stoppedPlaying ||
        ProgressSyncPolicy.localCheckpointDue(
          _lastCheckpointAt,
          now,
          interval: interval,
        );
    if (shouldWrite) {
      await _write(
        positionMs,
        completed
            ? CheckpointState.completed
            : playing
            ? CheckpointState.playing
            : CheckpointState.paused,
        now,
        reason: completed
            ? 'playback_completed'
            : startedPlaying
            ? 'playback_started'
            : stoppedPlaying
            ? 'pause'
            : 'periodic',
      );
    }
    _lastPositionMs = positionMs;
    return shouldWrite;
  }

  Future<void> onPauseCompleted() =>
      _writeLatest(CheckpointState.paused, reason: 'pause');
  Future<void> onSeekCompleted(
    int positionMs, {
    required bool playing,
    String reason = 'seek',
  }) => _write(
    positionMs,
    playing ? CheckpointState.playing : CheckpointState.paused,
    _clock().toUtc(),
    reason: reason,
  );
  Future<void> onMaterialChanged() =>
      _writeLatest(CheckpointState.stopped, reason: 'material_switch');
  Future<void> onLifecycleExit({int? positionMs}) async {
    _ensureActive();
    final position = positionMs ?? _lastPositionMs;
    if (position == null) return;
    await _write(
      position,
      CheckpointState.paused,
      _clock().toUtc(),
      reason: 'lifecycle_exit',
    );
  }

  Future<void> dispose({
    CheckpointState finalState = CheckpointState.paused,
  }) async {
    if (_disposed) return;
    final position = _lastPositionMs;
    if (position != null) {
      await _write(
        position,
        _lastState == CheckpointState.completed
            ? CheckpointState.completed
            : finalState,
        _clock().toUtc(),
        reason: 'session_close',
      );
    }
    _disposed = true;
  }

  Future<void> _writeLatest(
    CheckpointState state, {
    String reason = 'state_change',
  }) async {
    _ensureActive();
    final position = _lastPositionMs;
    if (position == null) return;
    await _write(position, state, _clock().toUtc(), reason: reason);
  }

  Future<void> _write(
    int positionMs,
    CheckpointState state,
    DateTime now, {
    String reason = 'periodic',
  }) async {
    _ensureActive();
    final previousCheckpointAt = _lastCheckpointAt;
    _lastPositionMs = positionMs;
    _lastState = state;
    _lastCheckpointAt = now;
    final write = _writes.then((_) async {
      _ensureActive();
      await _repository.recordCheckpoint(
        stream: _stream,
        positionMs: positionMs,
        state: state,
        nowMs: now.millisecondsSinceEpoch,
        reason: reason,
      );
    });
    _writes = write.then<void>((_) {}, onError: (Object _, StackTrace _) {});
    try {
      await write;
    } catch (_) {
      if (_lastCheckpointAt == now) _lastCheckpointAt = previousCheckpointAt;
      rethrow;
    }
  }

  void _ensureActive() {
    if (_disposed) throw StateError('Progress recorder has been disposed.');
  }
}
