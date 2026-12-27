import 'package:drift/drift.dart';

import '../../../core/account/account_scope.dart';
import '../../../core/db/local_database.dart';

enum SyncPhase {
  preflight('確認同步設定'),
  wordBank('同步單字庫'),
  media('檢查教材上傳佇列'),
  audio('上傳音檔'),
  subtitles('上傳配對字幕'),
  standaloneSubtitles('上傳獨立字幕'),
  learning('上傳學習教材'),
  library('同步教材分類'),
  progress('同步播放進度'),
  catalog('下載教材清單'),
  hydration('驗證字幕、教材與續播進度'),
  offline('接續離線下載');

  const SyncPhase(this.label);
  final String label;
}

// Only stable internal error codes, never server response bodies or payloads.
String safeSyncCode(String? code) {
  if (code == null) return 'unknown_sync_error';
  if (RegExp(r'^firebase_http_[1-5][0-9]{2}$').hasMatch(code)) return code;
  return const {
        'network_unavailable',
        'firestore_read_budget_exhausted',
        'word_context_id_collision',
        'word_bank_write_conflict',
        'invalid_word_bank_event_id',
        'invalid_word_bank_event_scope',
        'invalid_cloud_subtitle',
        'cloud_subtitle_changed_during_read',
        'sync_v2_sequence_gap',
        'sync_v2_snapshot_stale',
        'sync_v3_sequence_gap',
        'sync_v3_not_active',
        'sync_v3_domain_not_ready',
        'invalid_sync_v3_record',
        'platform_catalog_not_ready',
        'personal_sync_not_initialized',
        'personal_sync_bootstrap_failed',
        'invalid_playback_url',
        'learning_sync_unavailable',
        'invalid_sync_state',
        'invalid_account_snapshot',
        'invalid_catalog',
        'invalid_sync_v2_catalog_payload',
        'invalid_sync_v2_catalog_event',
        'network_timeout',
        'unauthenticated',
        'account_changed',
        'consent_required',
        'firebase_sign_in_required',
        'firebase_network_error',
        'firebase_transport_unavailable',
        'local_file_unavailable',
        'local_asset_missing',
        'local_metadata_mismatch',
        'material_identity_conflict',
        'material_identity_dangling',
        'material_identity_write_conflict',
        'material_import_in_progress',
        'local_asset_integrity_mismatch',
        'cloud_asset_integrity_mismatch',
        'storage_write_denied',
        'subtitle_write_denied',
        'library_write_conflict',
        'learning_material_not_published',
        'invalid_learning_payload',
        'invalid_outbox_payload',
        'outbox_payload_hash_mismatch',
        'invalid_progress_response',
        'invalid_firebase_response',
        'invalid_firebase_value',
        'invalid_progress_snapshot',
        'cloud_audio_updated',
        'invalid_upload_size',
      }.contains(code)
      ? code
      : 'other_sync_error';
}

String syncEntityLabel(String kind) => switch (kind) {
  'material' => '音檔',
  'subtitle' => '配對字幕',
  'standaloneSubtitle' => '獨立字幕',
  'learning' => '學習教材',
  'progress' => '播放進度',
  'library' => '教材分類',
  'wordBank' => '單字庫',
  _ => '其他操作',
};

final class SyncQueueGroup {
  const SyncQueueGroup({
    required this.kind,
    required this.state,
    required this.count,
    this.errorCode,
    this.nextRetryAt,
    this.attempts = 0,
  });
  final String kind;
  final String state;
  final int count;
  final String? errorCode;
  final DateTime? nextRetryAt;
  final int attempts;
}

final class SyncQueueSnapshot {
  const SyncQueueSnapshot(this.groups, this.observedAt, {this.lastCompletedAt});
  final DateTime? lastCompletedAt;
  final List<SyncQueueGroup> groups;
  final DateTime observedAt;
  int count(String state) =>
      groups.where((g) => g.state == state).fold(0, (n, g) => n + g.count);
  int get pending => groups.fold(0, (n, g) => n + g.count);
}

final class SyncDiagnosticsStore {
  const SyncDiagnosticsStore(this.scope, this.db);
  final AccountScope scope;
  final LocalDatabase db;

  // The database is opened per local account. The legacy saved-word table
  // has no owner column; all other tables additionally filter owner_id.
  Future<SyncQueueSnapshot> read(DateTime now) => db.transaction(() async {
    final rows = await db
        .customSelect(
          """
      SELECT entity_type, state, last_error, COUNT(*) AS total,
        MAX(attempts) AS attempts, MIN(next_retry_at_ms) AS retry_at
      FROM sync_outbox
      WHERE owner_id = ? AND state != 'completed'
      GROUP BY entity_type,state,last_error
      ORDER BY entity_type,state,last_error
      """,
          variables: [Variable.withString(scope.ownerId)],
        )
        .get();
    final groups = <SyncQueueGroup>[
      for (final row in rows)
        SyncQueueGroup(
          kind: row.read<String>('entity_type'),
          state: row.read<String>('state'),
          count: row.read<int>('total'),
          attempts: row.read<int>('attempts'),
          errorCode: row.readNullable<String>('last_error') == null
              ? null
              : safeSyncCode(row.readNullable<String>('last_error')),
          nextRetryAt:
              row.read<String>('state') == 'queued' &&
                  row.readNullable<String>('last_error') != null
              ? DateTime.fromMillisecondsSinceEpoch(row.read<int>('retry_at'))
              : null,
        ),
    ];
    final other = await db
        .customSelect(
          """
      SELECT 'library' AS kind, COUNT(*) AS total FROM library_changes
        WHERE owner_id = ?1 AND catalog_scope = 'private' AND pending = 1
      UNION ALL
      SELECT 'wordBank', (SELECT COUNT(*) FROM dictionary_saved_words WHERE pending != 0)
        + (SELECT COUNT(*) FROM dictionary_word_contexts WHERE owner_id = ?1 AND pending = 1)
      """,
          variables: [Variable.withString(scope.ownerId)],
        )
        .get();
    for (final row in other) {
      final count = row.read<int>('total');
      if (count > 0) {
        groups.add(
          SyncQueueGroup(
            kind: row.read<String>('kind'),
            state: 'queued',
            count: count,
          ),
        );
      }
    }
    final completed = await db
        .customSelect(
          "SELECT MAX(updated_at_ms) AS completed_at FROM sync_outbox WHERE owner_id=? AND state='completed'",
          variables: [Variable.withString(scope.ownerId)],
        )
        .getSingle();
    final last = completed.readNullable<int>('completed_at');
    return SyncQueueSnapshot(
      List.unmodifiable(groups),
      now,
      lastCompletedAt: last == null
          ? null
          : DateTime.fromMillisecondsSinceEpoch(last),
    );
  });

  /// Only explicit manual sync can re-arm exhausted, previously transient
  /// progress operations. Never alter their identity, hash or payload.
  Future<int> retryTransientProgress(DateTime now) async => db.customUpdate(
    """
      UPDATE sync_outbox SET state='queued', attempts=0, next_retry_at_ms=?1,
        updated_at_ms=?1, lease_until_ms=NULL,last_error=NULL
      WHERE owner_id=?2 AND entity_type='progress' AND state='needsAttention'
        AND attempts>=8 AND (last_error IN ('network_unavailable','network_timeout',
          'firebase_network_error','firebase_transport_unavailable',
          'firebase_http_408','firebase_http_409','firebase_http_429')
          OR last_error GLOB 'firebase_http_5[0-9][0-9]')
      """,
    variables: [
      Variable.withInt(now.millisecondsSinceEpoch),
      Variable.withString(scope.ownerId),
    ],
    updates: const {},
  );
}
