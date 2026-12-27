import 'dart:convert';

import 'package:drift/drift.dart';
import 'package:uuid/uuid.dart';

import '../../../core/firebase/firebase_sync_log.dart';
import '../../../core/account/account_scope.dart';
import '../../../core/db/local_database.dart';
import '../../../core/sync/progress_policy.dart';
import '../../../core/sync/sync_contracts.dart';
import '../../sync/domain/progress_snapshot.dart';
import '../../sync/domain/sync_v3.dart';
import '../domain/progress_models.dart';
import '../domain/progress_repository.dart';
import 'progress_payload_codec.dart';
import 'sqlite_progress_positions.dart';
import 'sqlite_playback_resume_state.dart';
import 'sqlite_progress_queue.dart';

final class SqliteProgressRepository
    implements ProgressRepository, SparseProgressSnapshotImporter {
  SqliteProgressRepository({required this._scope, required this._db});

  final AccountScope _scope;
  final LocalDatabase _db;
  static const _uuid = Uuid();
  late final _positions = SqliteProgressPositions(_scope, _db);
  late final _resume = SqlitePlaybackResumeState(_scope, _db);

  @override
  Future<String> deviceId() async {
    await _db.customStatement(
      'INSERT OR IGNORE INTO progress_device_identity (owner_id, device_id) VALUES (?, ?)',
      [_scope.ownerId, _uuid.v4()],
    );
    final rows = await _db
        .customSelect(
          'SELECT device_id FROM progress_device_identity WHERE owner_id = ?',
          variables: [Variable.withString(_scope.ownerId)],
        )
        .get();
    return rows.single.read<String>('device_id');
  }

  @override
  Future<ProgressCheckpoint> recordCheckpoint({
    required ProgressStream stream,
    required int positionMs,
    required CheckpointState state,
    required int nowMs,
    String reason = 'checkpoint',
  }) async {
    _checkOwner(stream.ownerId);
    final provisional = ProgressCheckpoint(
      stream: stream,
      positionMs: positionMs,
      state: state,
      sequence: 1,
      baseRevision: 0,
    );
    return _db.transaction(() async {
      final previousLocal = await _db
          .customSelect(
            '''SELECT position_ms, state, sequence, base_revision
               FROM playback_resume_state
               WHERE owner_id = ? AND material_id = ?''',
            variables: [
              Variable.withString(stream.ownerId),
              Variable.withString(stream.materialId),
            ],
          )
          .getSingleOrNull();
      final hasDifferentPending = await _hasDifferentPendingProgress(
        stream,
        positionMs,
        state,
      );
      if (previousLocal != null &&
          !hasDifferentPending &&
          previousLocal.read<int>('position_ms') == positionMs &&
          previousLocal.read<String>('state') == state.name) {
        FirebaseSyncLog.progressEvent(
          'checkpoint_unchanged',
          reason: reason,
          positionMs: positionMs,
        );
        return ProgressCheckpoint(
          stream: stream,
          positionMs: positionMs,
          state: state,
          sequence: previousLocal.read<int>('sequence'),
          baseRevision: previousLocal.read<int>('base_revision'),
        );
      }
      final canonicalRows = await _db
          .customSelect(
            'SELECT revision FROM playback_progress WHERE owner_id = ? AND material_id = ?',
            variables: [
              Variable.withString(stream.ownerId),
              Variable.withString(stream.materialId),
            ],
          )
          .get();
      final canonicalRevision = canonicalRows.isEmpty
          ? 0
          : canonicalRows.single.read<int>('revision');
      await _db.customStatement(
        '''
        INSERT OR IGNORE INTO progress_stream_state
          (owner_id, material_id, device_id, session_id, next_sequence, confirmed_revision)
        VALUES (?, ?, ?, ?, 1, ?)
      ''',
        [
          stream.ownerId,
          stream.materialId,
          stream.deviceId,
          stream.sessionId,
          canonicalRevision,
        ],
      );
      final streamRows = await _db
          .customSelect(
            '''
        SELECT next_sequence, confirmed_revision FROM progress_stream_state
        WHERE owner_id = ? AND material_id = ? AND device_id = ? AND session_id = ?
      ''',
            variables: [
              Variable.withString(stream.ownerId),
              Variable.withString(stream.materialId),
              Variable.withString(stream.deviceId),
              Variable.withString(stream.sessionId),
            ],
          )
          .get();
      final sequence = streamRows.single.read<int>('next_sequence');
      final baseRevision = streamRows.single.read<int>('confirmed_revision');
      final checkpoint = ProgressCheckpoint(
        stream: provisional.stream,
        positionMs: provisional.positionMs,
        state: provisional.state,
        sequence: sequence,
        baseRevision: baseRevision,
      );
      final payload = encodeProgressCheckpoint(checkpoint);
      final canonical = await _positions.canonical(stream.materialId);
      final alreadyCanonical =
          canonical != null &&
          canonical.checkpoint.positionMs == checkpoint.positionMs &&
          canonical.checkpoint.state == checkpoint.state;
      if (alreadyCanonical) {
        await _removeUnsentProgressForStream(stream);
        if (await _hasDispatchedPendingProgress(stream)) {
          await _insertOutbox(
            stream,
            payload,
            nowMs,
            operation: 'writeProgress',
          );
        }
      } else {
        await _insertOutbox(stream, payload, nowMs, operation: 'writeProgress');
      }
      await _resume.recordLocal(checkpoint, nowMs);
      await _db.customStatement(
        '''
        UPDATE progress_stream_state SET next_sequence = ?
        WHERE owner_id = ? AND material_id = ? AND device_id = ? AND session_id = ?
      ''',
        [
          sequence + 1,
          stream.ownerId,
          stream.materialId,
          stream.deviceId,
          stream.sessionId,
        ],
      );
      FirebaseSyncLog.progressEvent(
        'local_checkpoint',
        reason: reason,
        positionMs: positionMs,
      );
      return checkpoint;
    });
  }

  @override
  Future<CanonicalProgress?> canonical(String materialId) =>
      _positions.canonical(materialId);

  @override
  Future<int?> resumePosition(String materialId) async =>
      await _resume.position(materialId) ??
      (await canonical(materialId))?.checkpoint.positionMs;

  @override
  Future<LocalPlaybackPosition?> mostRecentlyPlayed() =>
      _resume.mostRecentlyPlayed();

  @override
  Future<List<LocalPlaybackPosition>> recentlyPlayed({int limit = 100}) =>
      _resume.recentlyPlayed(limit: limit);

  @override
  Future<void> removeLocalPlaybackHistory(Set<String> materialIds) =>
      _resume.removeFromHistory(materialIds);

  @override
  Future<void> mergeRemoteCanonical({
    required ProgressCheckpoint checkpoint,
    required int revision,
    required int nowMs,
  }) async {
    _checkOwner(checkpoint.stream.ownerId);
    if (revision < 1) throw ArgumentError.value(revision, 'revision');
    await _db.transaction(() async {
      final current = await canonical(checkpoint.stream.materialId);
      if (current != null && current.revision >= revision) return;
      await _positions.upsertCanonical(checkpoint, revision, nowMs);
      await _resume.applyRemoteCanonical(checkpoint, revision, nowMs);
    });
  }

  @override
  Future<void> applySparseProgressSnapshot({
    required String projectId,
    required int epoch,
    required SparseProgressSnapshot snapshot,
    required int nowMs,
    bool recordV2Cursor = true,
  }) async {
    if (projectId.isEmpty || epoch != snapshot.epoch || nowMs <= 0) {
      throw ArgumentError('Invalid sparse progress snapshot scope.');
    }
    await _db.transaction(() async {
      var localRevision = 0;
      if (recordV2Cursor) {
        final state = await _db
            .customSelect(
              '''
        SELECT epoch, progress_revision FROM sync_v2_account_state
        WHERE project_id = ? AND local_uid = ? AND cloud_owner_uid = ?
        ''',
              variables: [
                Variable.withString(projectId),
                Variable.withString(_scope.ownerId),
                Variable.withString(_scope.cloudUid),
              ],
            )
            .getSingleOrNull();
        if (state == null || state.read<int>('epoch') != epoch) {
          throw const SyncFailure(
            SyncFailureKind.transient,
            'sync_v2_epoch_changed',
          );
        }
        localRevision = state.read<int>('progress_revision');
        if (snapshot.revision < localRevision) {
          throw const SyncFailure(
            SyncFailureKind.transient,
            'progress_snapshot_stale',
          );
        }
      }
      final present = <String>{};
      for (final entry in snapshot.entries) {
        final source = entry.checkpoint;
        if (source.stream.ownerId != _scope.cloudUid) {
          throw const SyncFailure(
            SyncFailureKind.invalidData,
            'invalid_progress_snapshot',
          );
        }
        present.add(source.stream.materialId);
        final checkpoint = ProgressCheckpoint(
          stream: (
            ownerId: _scope.ownerId,
            materialId: source.stream.materialId,
            deviceId: source.stream.deviceId,
            sessionId: source.stream.sessionId,
          ),
          positionMs: source.positionMs,
          state: source.state,
          sequence: source.sequence,
          baseRevision: source.baseRevision,
        );
        final current = await canonical(source.stream.materialId);
        if (current != null && current.revision >= entry.revision) continue;
        await _positions.upsertCanonical(checkpoint, entry.revision, nowMs);
        await _resume.applyRemoteCanonical(checkpoint, entry.revision, nowMs);
      }
      final existing = await _db
          .customSelect(
            'SELECT material_id FROM playback_progress WHERE owner_id = ?',
            variables: [Variable.withString(_scope.ownerId)],
          )
          .get();
      for (final row in existing) {
        final materialId = row.read<String>('material_id');
        if (present.contains(materialId)) continue;
        await _db.customStatement(
          'DELETE FROM playback_progress WHERE owner_id = ? AND material_id = ?',
          [_scope.ownerId, materialId],
        );
        await _db.customStatement(
          '''DELETE FROM playback_resume_state
             WHERE owner_id = ? AND material_id = ? AND sync_state = 'synced' ''',
          [_scope.ownerId, materialId],
        );
      }
      if (recordV2Cursor) {
        await _db.customStatement(
          '''
        UPDATE sync_v2_account_state SET progress_revision = ?
        WHERE project_id = ? AND local_uid = ? AND cloud_owner_uid = ?
          AND epoch = ? AND progress_revision = ?
        ''',
          [
            snapshot.revision,
            projectId,
            _scope.ownerId,
            _scope.cloudUid,
            epoch,
            localRevision,
          ],
        );
      }
    });
  }

  List<String> _v3Key(String projectId) => [
    projectId,
    _scope.ownerId,
    _scope.cloudUid,
  ];
  Future<bool> _hasV3Material(String id) async =>
      await _db
          .customSelect(
            'SELECT 1 FROM materials WHERE owner_id=? AND id=?',
            variables: [
              Variable.withString(_scope.ownerId),
              Variable.withString(id),
            ],
          )
          .getSingleOrNull() !=
      null;
  Map<String, Object?> _v3Entry(CanonicalProgress entry) {
    final p = entry.checkpoint;
    return {
      'materialId': p.stream.materialId,
      'revision': entry.revision,
      'checkpoint': {
        'ownerId': p.stream.ownerId,
        'materialId': p.stream.materialId,
        'deviceId': p.stream.deviceId,
        'sessionId': p.stream.sessionId,
        'positionMs': p.positionMs,
        'state': p.state.name,
        'sequence': p.sequence,
        'baseRevision': p.baseRevision,
      },
    };
  }

  Future<void> _stageV3Progress(String projectId, CanonicalProgress entry) =>
      _db.customStatement(
        '''
    INSERT INTO sync_v3_deferred_progress(project_id,local_uid,cloud_owner_uid,material_id,payload_json)
    VALUES(?,?,?,?,?) ON CONFLICT(project_id,local_uid,cloud_owner_uid,material_id)
    DO UPDATE SET payload_json=excluded.payload_json
  ''',
        [
          ..._v3Key(projectId),
          entry.checkpoint.stream.materialId,
          jsonEncode(_v3Entry(entry)),
        ],
      );
  Future<void> _removeV3Deferred(String projectId, String id) =>
      _db.customStatement(
        'DELETE FROM sync_v3_deferred_progress WHERE project_id=? AND local_uid=? AND cloud_owner_uid=? AND material_id=?',
        [..._v3Key(projectId), id],
      );
  Future<void> _mergeV3Entry(CanonicalProgress entry, int nowMs) async {
    final p = entry.checkpoint;
    if (p.stream.ownerId != _scope.cloudUid) {
      invalidV3();
    }
    await mergeRemoteCanonical(
      checkpoint: ProgressCheckpoint(
        stream: (
          ownerId: _scope.ownerId,
          materialId: p.stream.materialId,
          deviceId: p.stream.deviceId,
          sessionId: p.stream.sessionId,
        ),
        positionMs: p.positionMs,
        state: p.state,
        sequence: p.sequence,
        baseRevision: p.baseRevision,
      ),
      revision: entry.revision,
      nowMs: nowMs,
    );
  }

  CanonicalProgress _decodeV3Entry(
    Map<String, Object?> payload,
    int generation,
    int revision,
  ) => SparseProgressSnapshot.fromDocument({
    'schemaVersion': 1,
    'epoch': generation,
    'revision': revision,
    'highWater': revision,
    'entries': [payload],
  }).entries.single;
  Future<void> applyV3ProgressBaseline({
    required String projectId,
    required SparseProgressSnapshot snapshot,
    required int nowMs,
  }) => _db.transaction(() async {
    await _db.customStatement(
      'DELETE FROM sync_v3_deferred_progress WHERE project_id=? AND local_uid=? AND cloud_owner_uid=?',
      _v3Key(projectId),
    );
    final present = <CanonicalProgress>[];
    for (final e in snapshot.entries) {
      if (e.checkpoint.stream.ownerId != _scope.cloudUid) {
        invalidV3();
      }
      if (await _hasV3Material(e.checkpoint.stream.materialId)) {
        present.add(e);
      } else {
        await _stageV3Progress(projectId, e);
      }
    }
    await applySparseProgressSnapshot(
      projectId: projectId,
      epoch: snapshot.epoch,
      snapshot: SparseProgressSnapshot(
        epoch: snapshot.epoch,
        revision: snapshot.revision,
        entries: present,
      ),
      nowMs: nowMs,
      recordV2Cursor: false,
    );
  });
  Future<void> applyV3ProgressEvent(
    SyncV3Event e, {
    required String projectId,
    required int nowMs,
  }) => _db.transaction(() async {
    if (e.domain != SyncV3Domain.progress ||
        e.scope != 'progress' ||
        e.payload['materialId'] != e.id) {
      invalidV3();
    }
    if (e.operation == 'delete') {
      await _removeV3Deferred(projectId, e.id);
      await _db.customStatement(
        'DELETE FROM playback_progress WHERE owner_id=? AND material_id=?',
        [_scope.ownerId, e.id],
      );
      await _db.customStatement(
        "DELETE FROM playback_resume_state WHERE owner_id=? AND material_id=? AND sync_state='synced'",
        [_scope.ownerId, e.id],
      );
      return;
    }
    if (e.operation != 'upsert') {
      invalidV3();
    }
    final entry = _decodeV3Entry(e.payload, e.generation, e.sequence);
    if (entry.checkpoint.stream.ownerId != _scope.cloudUid) {
      invalidV3();
    }
    if (!await _hasV3Material(e.id)) {
      await _stageV3Progress(projectId, entry);
      return;
    }
    await _mergeV3Entry(entry, nowMs);
    await _removeV3Deferred(projectId, e.id);
  });
  Future<void> drainV3DeferredProgress({
    required String projectId,
    required int nowMs,
  }) => _db.transaction(() async {
    final rows = await _db.customSelect('''
      SELECT d.material_id,d.payload_json FROM sync_v3_deferred_progress d
      JOIN materials m ON m.owner_id=d.local_uid AND m.id=d.material_id
      WHERE d.project_id=? AND d.local_uid=? AND d.cloud_owner_uid=?
      ORDER BY d.material_id LIMIT 200
    ''', variables: _v3Key(projectId).map(Variable.withString).toList()).get();
    for (final row in rows) {
      final e = _decodeV3Entry(
        jsonDecode(row.read<String>('payload_json')) as Map<String, Object?>,
        1,
        0,
      );
      await _mergeV3Entry(e, nowMs);
      await _removeV3Deferred(projectId, row.read<String>('material_id'));
    }
  });

  @override
  Future<List<ProgressCandidate>> unresolvedCandidates(String materialId) =>
      _positions.unresolvedCandidates(materialId);

  SqliteProgressQueue get _queue => SqliteProgressQueue(_scope, _db);

  @override
  Future<PendingProgressOperation?> claimNext(DateTime now) =>
      _queue.claimNext(now);

  @override
  Future<void> defer({
    required String opId,
    required String code,
    required bool retryable,
    required DateTime now,
    required DateTime retryAt,
  }) => _queue.defer(
    opId: opId,
    code: code,
    retryable: retryable,
    now: now,
    retryAt: retryAt,
  );

  @override
  Future<void> waitForAuthentication(String opId, DateTime now) =>
      _queue.waitForAuthentication(opId, now);

  @override
  Future<void> resumeAuthenticated(DateTime now) =>
      _queue.resumeAuthenticated(now);

  @override
  Future<void> retryNeedsAttention(String opId, DateTime now) =>
      _queue.retryNeedsAttention(opId, now);

  @override
  Future<void> applyCommitResult({
    required String opId,
    required String payloadHash,
    required ProgressCommitResult result,
    required int nowMs,
  }) async {
    await _db.transaction(() async {
      final rows = await _db
          .customSelect(
            '''
        SELECT payload_json, entity_id FROM sync_outbox
        WHERE owner_id = ? AND op_id = ? AND entity_type = 'progress'
      ''',
            variables: [
              Variable.withString(_scope.ownerId),
              Variable.withString(opId),
            ],
          )
          .get();
      if (rows.isEmpty) throw StateError('Progress operation does not exist.');
      final row = rows.single;
      final payload = row.read<String>('payload_json');
      if (hashProgressPayload(payload) != payloadHash) {
        throw StateError('Progress operation payload hash mismatch.');
      }
      final checkpoint = decodeProgressCheckpoint(payload);
      final snapshot = result.canonicalCheckpoint;
      if (checkpoint.stream.ownerId != _scope.ownerId ||
          checkpoint.stream.materialId != row.read<String>('entity_id') ||
          result.canonicalRevision < 0 ||
          (result.status == ProgressCommitStatus.accepted &&
              result.canonicalRevision == 0) ||
          (snapshot != null &&
              (snapshot.stream.ownerId != _scope.ownerId ||
                  snapshot.stream.materialId !=
                      checkpoint.stream.materialId))) {
        throw const SyncFailure(
          SyncFailureKind.invalidData,
          'invalid_progress_receipt',
        );
      }
      switch (result.status) {
        case ProgressCommitStatus.accepted:
          await _positions.upsertCanonical(
            checkpoint,
            result.canonicalRevision,
            nowMs,
          );
          final resolutionPayload = jsonDecode(payload) as Map<String, dynamic>;
          final resolvedCandidateId = resolutionPayload['resolveCandidateId'];
          if (resolvedCandidateId is String) {
            await _positions.markResolved(resolvedCandidateId, nowMs);
            await _resume.applyResolution(
              checkpoint,
              result.canonicalRevision,
              nowMs,
            );
          } else {
            await _resume.applyCommit(checkpoint, result.canonicalRevision);
          }
          await _db.customStatement(
            '''
            UPDATE progress_stream_state SET confirmed_revision = MAX(confirmed_revision, ?)
            WHERE owner_id = ? AND material_id = ? AND device_id = ? AND session_id = ?
          ''',
            [
              result.canonicalRevision,
              _scope.ownerId,
              checkpoint.stream.materialId,
              checkpoint.stream.deviceId,
              checkpoint.stream.sessionId,
            ],
          );
        case ProgressCommitStatus.ignoredStale:
          await _resume.markConflict(checkpoint);
          final canonical = result.canonicalCheckpoint;
          if (canonical != null) {
            await _positions.upsertCanonical(
              canonical,
              result.canonicalRevision,
              nowMs,
            );
          }
          break;
        case ProgressCommitStatus.conflict:
          await _resume.markConflict(checkpoint);
          final candidateId = result.candidateId;
          final isResolution =
              (jsonDecode(payload)
                      as Map<String, dynamic>)['resolveCandidateId']
                  is String;
          if (candidateId == null && !isResolution) {
            throw StateError('Conflict result needs candidate ID.');
          }
          final canonical = result.canonicalCheckpoint;
          if (canonical != null) {
            await _positions.upsertCanonical(
              canonical,
              result.canonicalRevision,
              nowMs,
            );
          }
          if (!isResolution) {
            await _positions.saveConflict(candidateId!, checkpoint, nowMs);
          }
      }
      await _db.customStatement(
        '''
        UPDATE sync_outbox SET state = 'completed', lease_until_ms = NULL,
          last_error = NULL, updated_at_ms = ? WHERE owner_id = ? AND op_id = ?
      ''',
        [nowMs, _scope.ownerId, opId],
      );
      if (result.status == ProgressCommitStatus.accepted) {
        await _rebaseUnsentProgress(
          checkpoint.stream,
          result.canonicalRevision,
          nowMs,
        );
      }
    });
  }

  @override
  Future<void> resolveCandidate({
    required String candidateId,
    required int observedCanonicalRevision,
    required bool useCandidatePosition,
    required ProgressStream resolutionStream,
    required int nowMs,
  }) async {
    _checkOwner(resolutionStream.ownerId);
    await _db.transaction(() async {
      final canonical = await _positions.canonical(resolutionStream.materialId);
      final currentRevision = canonical?.revision ?? 0;
      if (currentRevision != observedCanonicalRevision) {
        throw StateError(
          'Canonical progress changed; refresh before resolving.',
        );
      }
      final candidate = await _positions.unresolvedCandidate(
        candidateId,
        resolutionStream,
      );
      if (candidate == null) {
        throw StateError('Progress candidate is no longer available.');
      }
      final chosen = useCandidatePosition ? candidate : canonical?.checkpoint;
      if (chosen == null) {
        throw StateError('No canonical position exists to retain.');
      }
      final payload = encodeProgressCheckpoint(
        ProgressCheckpoint(
          stream: resolutionStream,
          positionMs: chosen.positionMs,
          state: chosen.state,
          sequence: (await _nextSequence(resolutionStream)),
          baseRevision: currentRevision,
        ),
      );
      final resolutionPayload = jsonEncode({
        ...jsonDecode(payload) as Map<String, dynamic>,
        'resolveCandidateId': candidateId,
        'observedCanonicalRevision': observedCanonicalRevision,
        'useCandidatePosition': useCandidatePosition,
      });
      await _insertOutbox(
        resolutionStream,
        resolutionPayload,
        nowMs,
        operation: 'resolveProgress',
      );
    });
  }

  Future<int> _nextSequence(ProgressStream stream) async {
    await _db.customStatement(
      '''
      INSERT OR IGNORE INTO progress_stream_state
        (owner_id, material_id, device_id, session_id, next_sequence, confirmed_revision)
      VALUES (?, ?, ?, ?, 1, 0)
    ''',
      [stream.ownerId, stream.materialId, stream.deviceId, stream.sessionId],
    );
    final rows = await _db
        .customSelect(
          '''SELECT next_sequence FROM progress_stream_state
      WHERE owner_id = ? AND material_id = ? AND device_id = ? AND session_id = ?''',
          variables: [
            Variable.withString(stream.ownerId),
            Variable.withString(stream.materialId),
            Variable.withString(stream.deviceId),
            Variable.withString(stream.sessionId),
          ],
        )
        .get();
    final sequence = rows.single.read<int>('next_sequence');
    await _db.customStatement(
      '''UPDATE progress_stream_state SET next_sequence = ?
      WHERE owner_id = ? AND material_id = ? AND device_id = ? AND session_id = ?''',
      [
        sequence + 1,
        stream.ownerId,
        stream.materialId,
        stream.deviceId,
        stream.sessionId,
      ],
    );
    return sequence;
  }

  Future<void> _insertOutbox(
    ProgressStream stream,
    String payload,
    int nowMs, {
    required String operation,
  }) async {
    if (operation == 'writeProgress') {
      final queued = await _db
          .customSelect(
            '''SELECT op_id, payload_json FROM sync_outbox
        WHERE owner_id = ? AND entity_type = 'progress' AND entity_id = ?
          AND operation = 'writeProgress' AND state = 'queued'
          AND first_dispatched_at_ms IS NULL
        ORDER BY created_at_ms, op_id''',
            variables: [
              Variable.withString(stream.ownerId),
              Variable.withString(stream.materialId),
            ],
          )
          .get();
      final sameStream = queued
          .where((row) {
            final previous = jsonDecode(
              row.read<String>('payload_json'),
            ) as Map<String, dynamic>;
            return previous['deviceId'] == stream.deviceId &&
                previous['sessionId'] == stream.sessionId;
          })
          .toList(growable: false);
      if (sameStream.isNotEmpty) {
        final coalescedCount = sameStream.length;
        final opId = sameStream.first.read<String>('op_id');
        await _db.customStatement(
          '''UPDATE sync_outbox SET payload_json = ?, payload_hash = ?, attempts = 0,
            next_retry_at_ms = ?, state = 'queued', lease_until_ms = NULL,
            last_error = NULL, updated_at_ms = ?
            WHERE owner_id = ? AND op_id = ?''',
          [
            payload,
            hashProgressPayload(payload),
            nowMs,
            nowMs,
            stream.ownerId,
            opId,
          ],
        );
        for (final duplicate in sameStream.skip(1)) {
          await _db.customStatement(
            'DELETE FROM sync_outbox WHERE owner_id = ? AND op_id = ? AND state = \'queued\'',
            [stream.ownerId, duplicate.read<String>('op_id')],
          );
        }
        final latest = decodeProgressCheckpoint(payload);
        FirebaseSyncLog.progressEvent(
          'coalesced_progress',
          reason: 'same_stream_pending',
          positionMs: latest.positionMs,
          count: coalescedCount,
        );
        return;
      }
    }
    await _db.customStatement(
      '''INSERT INTO sync_outbox
      (owner_id, op_id, entity_type, entity_id, operation, payload_version,
       payload_json, payload_hash, attempts, next_retry_at_ms, state, created_at_ms, updated_at_ms)
      VALUES (?, ?, 'progress', ?, ?, 1, ?, ?, 0, ?, 'queued', ?, ?)''',
      [
        stream.ownerId,
        _uuid.v4(),
        stream.materialId,
        operation,
        payload,
        hashProgressPayload(payload),
        nowMs,
        nowMs,
        nowMs,
      ],
    );
  }

  Future<void> _rebaseUnsentProgress(
    ProgressStream stream,
    int canonicalRevision,
    int nowMs,
  ) async {
    final rows = await _db
        .customSelect(
          '''SELECT op_id, payload_json FROM sync_outbox
             WHERE owner_id = ? AND entity_type = 'progress'
               AND entity_id = ? AND operation = 'writeProgress'
               AND state = 'queued' AND first_dispatched_at_ms IS NULL''',
          variables: [
            Variable.withString(stream.ownerId),
            Variable.withString(stream.materialId),
          ],
        )
        .get();
    var rebased = 0;
    for (final row in rows) {
      final payload =
          jsonDecode(row.read<String>('payload_json')) as Map<String, dynamic>;
      if (payload['deviceId'] != stream.deviceId ||
          payload['sessionId'] != stream.sessionId) {
        continue;
      }
      payload['baseRevision'] = canonicalRevision;
      final encoded = jsonEncode(payload);
      await _db.customStatement(
        '''UPDATE sync_outbox SET payload_json = ?, payload_hash = ?, updated_at_ms = ?
           WHERE owner_id = ? AND op_id = ? AND state = 'queued'
             AND first_dispatched_at_ms IS NULL''',
        [
          encoded,
          hashProgressPayload(encoded),
          nowMs,
          stream.ownerId,
          row.read<String>('op_id'),
        ],
      );
      rebased++;
    }
    if (rebased > 0) {
      FirebaseSyncLog.progressEvent(
        'progress_rebase',
        reason: 'accepted_same_stream',
        count: rebased,
        revision: canonicalRevision,
      );
    }
  }

  Future<bool> _hasDifferentPendingProgress(
    ProgressStream stream,
    int positionMs,
    CheckpointState state,
  ) async {
    final rows = await _db
        .customSelect(
          '''SELECT payload_json FROM sync_outbox
      WHERE owner_id = ? AND entity_type = 'progress' AND entity_id = ?
        AND operation = 'writeProgress' AND state IN ('queued', 'leased', 'waitingForAuth', 'needsAttention')
      ORDER BY created_at_ms DESC''',
          variables: [
            Variable.withString(stream.ownerId),
            Variable.withString(stream.materialId),
          ],
        )
        .get();
    if (rows.isEmpty) return false;
    return rows.any((row) {
      final previous =
          jsonDecode(row.read<String>('payload_json')) as Map<String, dynamic>;
      return previous['deviceId'] == stream.deviceId &&
          previous['sessionId'] == stream.sessionId &&
          (previous['positionMs'] != positionMs ||
              previous['state'] != state.name);
    });
  }

  Future<void> _removeUnsentProgressForStream(ProgressStream stream) async {
    final rows = await _db
        .customSelect(
          '''SELECT op_id, payload_json FROM sync_outbox
         WHERE owner_id = ? AND entity_type = 'progress' AND entity_id = ?
           AND operation = 'writeProgress' AND state = 'queued'
           AND first_dispatched_at_ms IS NULL''',
          variables: [
            Variable.withString(stream.ownerId),
            Variable.withString(stream.materialId),
          ],
        )
        .get();
    for (final row in rows) {
      final payload =
          jsonDecode(row.read<String>('payload_json')) as Map<String, dynamic>;
      if (payload['deviceId'] == stream.deviceId &&
          payload['sessionId'] == stream.sessionId) {
        await _db.customStatement(
          '''DELETE FROM sync_outbox WHERE owner_id = ? AND op_id = ?
             AND state = 'queued' AND first_dispatched_at_ms IS NULL''',
          [stream.ownerId, row.read<String>('op_id')],
        );
      }
    }
  }

  Future<bool> _hasDispatchedPendingProgress(ProgressStream stream) async {
    final rows = await _db
        .customSelect(
          '''SELECT payload_json FROM sync_outbox
         WHERE owner_id = ? AND entity_type = 'progress' AND entity_id = ?
           AND operation = 'writeProgress' AND state IN ('queued', 'leased', 'waitingForAuth', 'needsAttention')
           AND first_dispatched_at_ms IS NOT NULL''',
          variables: [
            Variable.withString(stream.ownerId),
            Variable.withString(stream.materialId),
          ],
        )
        .get();
    return rows.any((row) {
      final payload =
          jsonDecode(row.read<String>('payload_json')) as Map<String, dynamic>;
      return payload['deviceId'] == stream.deviceId &&
          payload['sessionId'] == stream.sessionId;
    });
  }

  void _checkOwner(String ownerId) {
    if (ownerId != _scope.ownerId) {
      throw ArgumentError('Progress owner does not match database scope.');
    }
  }
}
