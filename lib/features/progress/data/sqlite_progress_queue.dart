import 'dart:convert';

import 'package:drift/drift.dart';

import '../../../core/account/account_scope.dart';
import '../../../core/db/local_database.dart';
import '../domain/progress_models.dart';
import 'progress_payload_codec.dart';
import '../domain/progress_repository.dart';

/// Owns lease, retry and auth transitions for progress outbox operations.
final class SqliteProgressQueue {
  const SqliteProgressQueue(this._scope, this._db);

  final AccountScope _scope;
  final LocalDatabase _db;

  Future<PendingProgressOperation?> claimNext(DateTime now) async {
    final nowMs = now.millisecondsSinceEpoch;
    return _db.transaction(() async {
      final rows = await _db
          .customSelect(
            '''
        SELECT op_id, operation, payload_json, payload_hash, attempts, created_at_ms
        FROM sync_outbox
        WHERE owner_id = ? AND entity_type = 'progress' AND next_retry_at_ms <= ?
          AND (state = 'queued' OR (state = 'leased' AND lease_until_ms <= ?))
        ORDER BY created_at_ms, op_id LIMIT 50
      ''',
            variables: [
              Variable.withString(_scope.ownerId),
              Variable.withInt(nowMs),
              Variable.withInt(nowMs),
            ],
          )
          .get();
      if (rows.isEmpty) return null;
      QueryRow? selected;
      for (final candidate in rows) {
        final payload = jsonDecode(
          candidate.read<String>('payload_json'),
        ) as Map<String, dynamic>;
        final pending = await _db
            .customSelect(
              '''SELECT op_id, payload_json, created_at_ms FROM sync_outbox
             WHERE owner_id = ? AND entity_type = 'progress' AND entity_id = ?
               AND first_dispatched_at_ms IS NOT NULL
               AND state IN ('queued', 'leased', 'waitingForAuth', 'needsAttention')''',
              variables: [
                Variable.withString(_scope.ownerId),
                Variable.withString(_readString(payload, 'materialId')),
              ],
            )
            .get();
        final hasOlderUnresolved = pending.any((row) {
          if (row.read<String>('op_id') == candidate.read<String>('op_id')) {
            return false;
          }
          final other = jsonDecode(
            row.read<String>('payload_json'),
          ) as Map<String, dynamic>;
          final otherCreatedAt = row.read<int>('created_at_ms');
          final candidateCreatedAt = candidate.read<int>('created_at_ms');
          final earlier =
              otherCreatedAt < candidateCreatedAt ||
              (otherCreatedAt == candidateCreatedAt &&
                  row
                          .read<String>('op_id')
                          .compareTo(candidate.read<String>('op_id')) <
                      0);
          return other['deviceId'] == payload['deviceId'] &&
              other['sessionId'] == payload['sessionId'] &&
              earlier;
        });
        if (!hasOlderUnresolved) {
          selected = candidate;
          break;
        }
      }
      if (selected == null) return null;
      final row = selected;
      await _db.customStatement(
        '''UPDATE sync_outbox SET state = 'leased', lease_until_ms = ?, updated_at_ms = ?,
          first_dispatched_at_ms = COALESCE(first_dispatched_at_ms, ?)
        WHERE owner_id = ? AND op_id = ?''',
        [
          nowMs + const Duration(minutes: 2).inMilliseconds,
          nowMs,
          nowMs,
          _scope.ownerId,
          row.read<String>('op_id'),
        ],
      );
      final payload =
          jsonDecode(row.read<String>('payload_json')) as Map<String, dynamic>;
      final resolution = row.read<String>('operation') == 'resolveProgress'
          ? ProgressResolution(
              candidateId: payload['resolveCandidateId'] as String,
              observedCanonicalRevision:
                  payload['observedCanonicalRevision'] as int,
              useCandidatePosition: payload['useCandidatePosition'] as bool,
            )
          : null;
      return PendingProgressOperation(
        opId: row.read<String>('op_id'),
        checkpoint: decodeProgressCheckpoint(row.read<String>('payload_json')),
        payloadHash: row.read<String>('payload_hash'),
        attempts: row.read<int>('attempts'),
        resolution: resolution,
      );
    });
  }

  String _readString(Map<String, dynamic> payload, String key) {
    final value = payload[key];
    if (value is! String || value.isEmpty) {
      throw const FormatException('Invalid progress operation payload.');
    }
    return value;
  }

  Future<void> defer({
    required String opId,
    required String code,
    required bool retryable,
    required DateTime now,
    required DateTime retryAt,
  }) async {
    final rows = await _db
        .customSelect(
          '''SELECT attempts FROM sync_outbox
      WHERE owner_id = ? AND op_id = ? AND entity_type = 'progress' AND state = 'leased' ''',
          variables: [
            Variable.withString(_scope.ownerId),
            Variable.withString(opId),
          ],
        )
        .get();
    if (rows.isEmpty) throw StateError('Progress operation is not leased.');
    final attempts = rows.single.read<int>('attempts') + (retryable ? 1 : 0);
    final state = retryable && attempts < 8 ? 'queued' : 'needsAttention';
    await _db.customStatement(
      '''UPDATE sync_outbox SET state = ?, attempts = ?, next_retry_at_ms = ?,
      lease_until_ms = NULL, last_error = ?, updated_at_ms = ? WHERE owner_id = ? AND op_id = ?''',
      [
        state,
        attempts,
        retryAt.millisecondsSinceEpoch,
        code,
        now.millisecondsSinceEpoch,
        _scope.ownerId,
        opId,
      ],
    );
  }

  Future<void> waitForAuthentication(String opId, DateTime now) async {
    await _db.customStatement(
      '''UPDATE sync_outbox SET state = 'waitingForAuth', lease_until_ms = NULL,
      last_error = 'unauthenticated', updated_at_ms = ?
      WHERE owner_id = ? AND op_id = ? AND entity_type = 'progress' ''',
      [now.millisecondsSinceEpoch, _scope.ownerId, opId],
    );
  }

  Future<void> resumeAuthenticated(DateTime now) async {
    await _db.customStatement(
      '''UPDATE sync_outbox SET state = 'queued', next_retry_at_ms = ?,
      last_error = NULL, updated_at_ms = ? WHERE owner_id = ? AND entity_type = 'progress'
      AND state = 'waitingForAuth' ''',
      [now.millisecondsSinceEpoch, now.millisecondsSinceEpoch, _scope.ownerId],
    );
  }

  Future<void> retryNeedsAttention(String opId, DateTime now) async {
    final nowMs = now.millisecondsSinceEpoch;
    final changed = await _db.customUpdate(
      '''UPDATE sync_outbox SET state = 'queued', attempts = 0, next_retry_at_ms = ?,
        lease_until_ms = NULL, last_error = NULL, updated_at_ms = ?
        WHERE owner_id = ? AND op_id = ? AND entity_type = 'progress' AND state = 'needsAttention' ''',
      variables: [
        Variable.withInt(nowMs),
        Variable.withInt(nowMs),
        Variable.withString(_scope.ownerId),
        Variable.withString(opId),
      ],
      updates: const {},
    );
    if (changed == 0) {
      throw StateError('Progress operation is not awaiting attention.');
    }
  }
}
