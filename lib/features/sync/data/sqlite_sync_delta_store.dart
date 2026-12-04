import 'package:drift/drift.dart';

import '../../../core/db/local_database.dart';
import '../../../core/sync/sync_delta_event.dart';

/// Persists scoped change-feed events and advances a cursor only alongside the
/// caller's successful local apply transaction.
final class SqliteSyncDeltaStore {
  const SqliteSyncDeltaStore(this._database);

  final LocalDatabase _database;

  Future<SyncDeltaPosition?> readCursor(SyncDeltaScope scope) async {
    scope.validate();
    final row = await _database.customSelect('''
          SELECT created_at, document_name FROM sync_delta_cursor
          WHERE project_id = ? AND local_uid = ? AND cloud_owner_uid = ?
            AND entity_scope = ? AND protocol_version = ?
          ''', variables: _scopeVariables(scope)).getSingleOrNull();
    if (row == null) return null;
    return SyncDeltaPosition(
      createdAt: row.read<String>('created_at'),
      documentName: row.read<String>('document_name'),
    );
  }

  Future<bool> isInitialized(SyncDeltaScope scope) async {
    scope.validate();
    final row = await _database.customSelect('''
          SELECT 1 AS initialized FROM sync_delta_state
          WHERE project_id = ? AND local_uid = ? AND cloud_owner_uid = ?
            AND entity_scope = ? AND protocol_version = ?
          ''', variables: _scopeVariables(scope)).getSingleOrNull();
    return row != null;
  }

  Future<bool> reconciliationDue(
    Iterable<SyncDeltaScope> scopes, {
    required int nowMs,
    required int intervalMs,
  }) async {
    if (nowMs <= 0 || intervalMs <= 0) {
      throw ArgumentError('Reconciliation time and interval must be positive.');
    }
    final batch = scopes.toList(growable: false);
    if (batch.isEmpty) throw ArgumentError('At least one scope is required.');
    for (final scope in batch) {
      scope.validate();
      final row = await _database.customSelect('''
            SELECT last_reconciled_at_ms FROM sync_delta_state
            WHERE project_id = ? AND local_uid = ? AND cloud_owner_uid = ?
              AND entity_scope = ? AND protocol_version = ?
            ''', variables: _scopeVariables(scope)).getSingleOrNull();
      if (row == null) return true;
      final lastReconciledAt = row.readNullable<int>('last_reconciled_at_ms');
      if (lastReconciledAt == null ||
          (nowMs >= lastReconciledAt &&
              nowMs - lastReconciledAt >= intervalMs)) {
        return true;
      }
    }
    return false;
  }

  Future<void> markReconciled(
    Iterable<SyncDeltaScope> scopes, {
    required int reconciledAtMs,
  }) async {
    if (reconciledAtMs <= 0) throw ArgumentError.value(reconciledAtMs);
    final batch = scopes.toList(growable: false);
    if (batch.isEmpty) throw ArgumentError('At least one scope is required.');
    for (final scope in batch) {
      scope.validate();
    }
    await _database.transaction(() async {
      for (final scope in batch) {
        final updated = await _database.customUpdate(
          '''
          UPDATE sync_delta_state SET last_reconciled_at_ms = ?
          WHERE project_id = ? AND local_uid = ? AND cloud_owner_uid = ?
            AND entity_scope = ? AND protocol_version = ?
          ''',
          variables: [
            Variable.withInt(reconciledAtMs),
            ..._scopeVariables(scope),
          ],
        );
        if (updated != 1) {
          throw StateError(
            'Cannot mark an uninitialized delta scope reconciled.',
          );
        }
      }
    });
  }

  /// Marks the scope initialized after a successful reconciliation. The
  /// supplied high-water position was read before that reconciliation.
  Future<void> initializeScope(
    SyncDeltaScope scope, {
    required SyncDeltaPosition? highWater,
    required int initializedAtMs,
  }) async {
    scope.validate();
    if (initializedAtMs <= 0) throw ArgumentError.value(initializedAtMs);
    final parts = highWater == null
        ? null
        : _timestampParts(highWater.createdAt);
    await _database.transaction(() async {
      if (highWater != null) {
        await _database.customStatement(
          '''
          INSERT OR IGNORE INTO sync_delta_cursor (
            project_id, local_uid, cloud_owner_uid, entity_scope,
            protocol_version, created_at, created_at_seconds,
            created_at_nanos, document_name, updated_at_ms
          ) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
          ''',
          [
            ..._scopeParams(scope),
            highWater.createdAt,
            parts!.$1,
            parts.$2,
            highWater.documentName,
            initializedAtMs,
          ],
        );
      }
      await _database.customStatement(
        '''
        INSERT OR IGNORE INTO sync_delta_state (
          project_id, local_uid, cloud_owner_uid, entity_scope,
          protocol_version, initialized_at_ms, last_reconciled_at_ms
        ) VALUES (?, ?, ?, ?, ?, ?, ?)
        ''',
        [..._scopeParams(scope), initializedAtMs, initializedAtMs],
      );
    });
  }

  /// Save a fetched page for replay. This does not advance the applied cursor.
  /// Duplicate trigger deliveries are ignored by the scoped primary key.
  Future<void> stageEvents(
    SyncDeltaScope scope,
    Iterable<SyncDeltaEvent> events,
  ) async {
    scope.validate();
    final batch = events.toList(growable: false);
    for (final event in batch) {
      if (event.entityScope != scope.entityScope) {
        throw ArgumentError('Event scope does not match cursor scope.');
      }
      if (!const {'create', 'update', 'delete'}.contains(event.operation)) {
        throw ArgumentError.value(event.operation, 'operation');
      }
      _timestampParts(event.position.createdAt);
    }
    await _database.transaction(() async {
      for (final event in batch) {
        await _database.customStatement(
          '''
          INSERT OR IGNORE INTO sync_delta_inbox (
            project_id, local_uid, cloud_owner_uid, entity_scope,
            protocol_version, event_id, created_at, created_at_seconds,
            created_at_nanos, document_name,
            entity_id, operation, event_json, state
          ) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, 'queued')
          ''',
          [
            scope.projectId,
            scope.localUid,
            scope.cloudOwnerUid,
            scope.entityScope,
            scope.protocolVersion,
            event.eventId,
            event.position.createdAt,
            _timestampParts(event.position.createdAt).$1,
            _timestampParts(event.position.createdAt).$2,
            event.documentName,
            event.entityId,
            event.operation,
            event.encode(),
          ],
        );
      }
    });
  }

  Future<List<SyncDeltaEvent>> pendingEvents(
    SyncDeltaScope scope, {
    int limit = 100,
  }) async {
    scope.validate();
    if (limit < 1 || limit > 1000) throw ArgumentError.value(limit, 'limit');
    final rows = await _database
        .customSelect(
          '''
          SELECT event_json FROM sync_delta_inbox
          WHERE project_id = ? AND local_uid = ? AND cloud_owner_uid = ?
            AND entity_scope = ? AND protocol_version = ? AND state = 'queued'
          ORDER BY created_at_seconds ASC, created_at_nanos ASC,
            document_name ASC LIMIT ?
          ''',
          variables: [..._scopeVariables(scope), Variable.withInt(limit)],
        )
        .get();
    return List.unmodifiable(
      rows.map((row) => SyncDeltaEvent.decode(row.read<String>('event_json'))),
    );
  }

  /// The callback must perform only local writes. Network hydration should
  /// happen before entry so a timeout cannot hold a SQLite transaction open.
  Future<void> applyAndAdvance(
    SyncDeltaScope scope,
    SyncDeltaEvent event, {
    required Future<void> Function() applyLocal,
    required int appliedAtMs,
  }) async {
    scope.validate();
    if (event.entityScope != scope.entityScope || appliedAtMs <= 0) {
      throw ArgumentError('Invalid event apply scope or timestamp.');
    }
    await _database.transaction(() async {
      final staged = await _database
          .customSelect(
            '''
            SELECT state FROM sync_delta_inbox
            WHERE project_id = ? AND local_uid = ? AND cloud_owner_uid = ?
              AND entity_scope = ? AND protocol_version = ? AND event_id = ?
            ''',
            variables: [
              ..._scopeVariables(scope),
              Variable.withString(event.eventId),
            ],
          )
          .getSingleOrNull();
      if (staged == null) {
        throw StateError('Cannot apply an event that was not staged.');
      }
      if (staged.read<String>('state') == 'applied') return;

      final time = _timestampParts(event.position.createdAt);
      final cursor = await _database.customSelect('''
            SELECT created_at_seconds, created_at_nanos, document_name
            FROM sync_delta_cursor
            WHERE project_id = ? AND local_uid = ? AND cloud_owner_uid = ?
              AND entity_scope = ? AND protocol_version = ?
            ''', variables: _scopeVariables(scope)).getSingleOrNull();
      if (cursor != null) {
        final seconds = cursor.read<int>('created_at_seconds');
        final nanos = cursor.read<int>('created_at_nanos');
        final name = cursor.read<String>('document_name');
        final before =
            time.$1 < seconds ||
            (time.$1 == seconds && time.$2 < nanos) ||
            (time.$1 == seconds &&
                time.$2 == nanos &&
                event.documentName.compareTo(name) <= 0);
        if (before) throw StateError('Cannot move a delta cursor backwards.');
      }

      await applyLocal();
      await _database.customStatement(
        '''
        INSERT INTO sync_delta_cursor (
          project_id, local_uid, cloud_owner_uid, entity_scope,
          protocol_version, created_at, created_at_seconds, created_at_nanos,
          document_name, updated_at_ms
        ) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
        ON CONFLICT(project_id, local_uid, cloud_owner_uid, entity_scope, protocol_version)
        DO UPDATE SET created_at = excluded.created_at,
          created_at_seconds = excluded.created_at_seconds,
          created_at_nanos = excluded.created_at_nanos,
          document_name = excluded.document_name,
          updated_at_ms = excluded.updated_at_ms
        ''',
        [
          ..._scopeParams(scope),
          event.position.createdAt,
          time.$1,
          time.$2,
          event.documentName,
          appliedAtMs,
        ],
      );
      await _database.customStatement(
        '''
        UPDATE sync_delta_inbox SET state = 'applied', applied_at_ms = ?
        WHERE project_id = ? AND local_uid = ? AND cloud_owner_uid = ?
          AND entity_scope = ? AND protocol_version = ? AND event_id = ?
        ''',
        [appliedAtMs, ..._scopeParams(scope), event.eventId],
      );
    });
  }

  static List<Variable<Object>> _scopeVariables(SyncDeltaScope scope) => [
    Variable.withString(scope.projectId),
    Variable.withString(scope.localUid),
    Variable.withString(scope.cloudOwnerUid),
    Variable.withString(scope.entityScope),
    Variable.withInt(scope.protocolVersion),
  ];

  static List<Object> _scopeParams(SyncDeltaScope scope) => [
    scope.projectId,
    scope.localUid,
    scope.cloudOwnerUid,
    scope.entityScope,
    scope.protocolVersion,
  ];

  static (int, int) _timestampParts(String value) {
    final match = RegExp(
      r'^(\d{4}-\d\d-\d\dT\d\d:\d\d:\d\d)(?:\.(\d+))?(Z|[+-]\d\d:\d\d)$',
    ).firstMatch(value);
    final parsed = DateTime.tryParse(value)?.toUtc();
    if (match == null || parsed == null) {
      throw FormatException('Invalid Firestore timestamp: $value');
    }
    final fraction = (match.group(2) ?? '').padRight(9, '0');
    return (
      parsed.millisecondsSinceEpoch ~/ 1000,
      int.parse(fraction.substring(0, 9)),
    );
  }
}
