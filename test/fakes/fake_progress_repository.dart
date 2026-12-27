import 'package:english_learning_player/core/sync/progress_policy.dart';
import 'package:english_learning_player/features/progress/domain/progress_repository.dart';
import 'package:english_learning_player/features/progress/domain/progress_models.dart';

final class FakeProgressRepository implements ProgressRepository {
  String device = 'test-device';
  final List<ProgressCheckpoint> checkpoints = [];
  CanonicalProgress? savedCanonical;
  final Map<String, LocalPlaybackPosition> localPositions = {};
  final Set<String> _hiddenHistory = {};

  @override
  Future<String> deviceId() async => device;

  @override
  Future<ProgressCheckpoint> recordCheckpoint({
    required ProgressStream stream,
    required int positionMs,
    required CheckpointState state,
    required int nowMs,
    String reason = 'checkpoint',
  }) async {
    final checkpoint = ProgressCheckpoint(
      stream: stream,
      positionMs: positionMs,
      state: state,
      sequence: checkpoints.length + 1,
      baseRevision: savedCanonical?.revision ?? 0,
    );
    checkpoints.add(checkpoint);
    if (state == CheckpointState.playing) {
      _hiddenHistory.remove(stream.materialId);
    }
    localPositions[stream.materialId] = LocalPlaybackPosition(
      materialId: stream.materialId,
      positionMs: positionMs,
      lastPlayedAtMs: nowMs,
    );
    return checkpoint;
  }

  @override
  Future<CanonicalProgress?> canonical(String materialId) async =>
      savedCanonical;

  @override
  Future<int?> resumePosition(String materialId) async =>
      localPositions[materialId]?.positionMs ??
      (savedCanonical?.checkpoint.stream.materialId == materialId
          ? savedCanonical?.checkpoint.positionMs
          : null);

  @override
  Future<LocalPlaybackPosition?> mostRecentlyPlayed() async =>
      (await recentlyPlayed(limit: 1)).firstOrNull;

  @override
  Future<List<LocalPlaybackPosition>> recentlyPlayed({int limit = 100}) async {
    final positions =
        localPositions.values
            .where((position) => !_hiddenHistory.contains(position.materialId))
            .toList()
          ..sort((a, b) => b.lastPlayedAtMs.compareTo(a.lastPlayedAtMs));
    return positions.take(limit).toList(growable: false);
  }

  @override
  Future<void> removeLocalPlaybackHistory(Set<String> materialIds) async {
    _hiddenHistory.addAll(materialIds.where(localPositions.containsKey));
  }

  @override
  Future<void> mergeRemoteCanonical({
    required ProgressCheckpoint checkpoint,
    required int revision,
    required int nowMs,
  }) async {
    savedCanonical = CanonicalProgress(
      checkpoint: checkpoint,
      revision: revision,
    );
  }

  @override
  Future<List<ProgressCandidate>> unresolvedCandidates(
    String materialId,
  ) async => const [];

  @override
  Future<void> applyCommitResult({
    required String opId,
    required String payloadHash,
    required ProgressCommitResult result,
    required int nowMs,
  }) async {}

  @override
  Future<void> resolveCandidate({
    required String candidateId,
    required int observedCanonicalRevision,
    required bool useCandidatePosition,
    required ProgressStream resolutionStream,
    required int nowMs,
  }) async {}

  @override
  Future<PendingProgressOperation?> claimNext(DateTime now) async => null;

  @override
  Future<void> defer({
    required String opId,
    required String code,
    required bool retryable,
    required DateTime now,
    required DateTime retryAt,
  }) async {}

  @override
  Future<void> waitForAuthentication(String opId, DateTime now) async {}

  @override
  Future<void> resumeAuthenticated(DateTime now) async {}

  @override
  Future<void> retryNeedsAttention(String opId, DateTime now) async {}
}
