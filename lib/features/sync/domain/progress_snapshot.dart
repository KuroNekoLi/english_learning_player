import '../../../core/sync/progress_policy.dart';
import '../../../core/sync/sync_contracts.dart';
import '../../progress/domain/progress_models.dart';

final class SparseProgressSnapshot {
  const SparseProgressSnapshot({
    required this.epoch,
    required this.revision,
    required this.entries,
  });

  final int epoch;
  final int revision;
  final List<CanonicalProgress> entries;

  factory SparseProgressSnapshot.fromDocument(Map<String, Object?> document) {
    final schemaVersion = document['schemaVersion'];
    final epoch = document['epoch'];
    final revision = document['revision'];
    if (schemaVersion != 1 ||
        epoch is! int ||
        epoch < 1 ||
        revision is! int ||
        revision < 0 ||
        document['highWater'] != revision ||
        document['entries'] is! List) {
      _invalid();
    }
    final seen = <String>{};
    final entries = <CanonicalProgress>[];
    for (final raw in document['entries'] as List) {
      if (raw is! Map<String, Object?>) _invalid();
      final materialId = raw['materialId'];
      final entryRevision = raw['revision'];
      final rawCheckpoint = raw['checkpoint'];
      if (materialId is! String ||
          materialId.isEmpty ||
          !seen.add(materialId) ||
          entryRevision is! int ||
          entryRevision < 1 ||
          rawCheckpoint is! Map<String, Object?>) {
        _invalid();
      }
      final checkpoint = _checkpoint(rawCheckpoint);
      if (checkpoint.stream.materialId != materialId) _invalid();
      entries.add(
        CanonicalProgress(checkpoint: checkpoint, revision: entryRevision),
      );
    }
    return SparseProgressSnapshot(
      epoch: epoch,
      revision: revision,
      entries: List.unmodifiable(entries),
    );
  }

  static ProgressCheckpoint _checkpoint(Map<String, Object?> data) {
    final owner = data['ownerId'];
    final material = data['materialId'];
    final device = data['deviceId'];
    final session = data['sessionId'];
    final position = data['positionMs'];
    final state = data['state'];
    final sequence = data['sequence'];
    final base = data['baseRevision'];
    if (owner is! String ||
        owner.isEmpty ||
        material is! String ||
        device is! String ||
        session is! String ||
        position is! int ||
        state is! String ||
        sequence is! int ||
        base is! int) {
      _invalid();
    }
    try {
      return ProgressCheckpoint(
        stream: (
          ownerId: owner,
          materialId: material,
          deviceId: device,
          sessionId: session,
        ),
        positionMs: position,
        state: CheckpointState.values.byName(state),
        sequence: sequence,
        baseRevision: base,
      );
    } on ArgumentError {
      _invalid();
    }
  }

  static Never _invalid() => throw const SyncFailure(
    SyncFailureKind.invalidData,
    'invalid_progress_snapshot',
  );
}
