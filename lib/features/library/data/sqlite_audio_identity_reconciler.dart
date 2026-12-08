import 'package:drift/drift.dart';

import '../../../core/db/account_scope.dart';
import '../../../core/db/local_database.dart';
import '../../../core/sync/sqlite_sync_outbox.dart';
import '../../../core/sync/sync_contracts.dart';

/// Adopt an already projected canonical material only for a never-published
/// audio-only alias. Rich references require an explicit merge protocol.
final class SqliteAudioIdentityReconciler {
  const SqliteAudioIdentityReconciler(this.scope, this.db);
  final AccountScope scope;
  final LocalDatabase db;

  Future<bool> reconcile(
    SyncOperation op,
    CloudMaterialMetadata canonical,
  ) => db.transaction(() async {
    final owner = scope.ownerId;
    final alias = op.entityId;
    final target = canonical.materialId;
    if (op.ownerId != owner ||
        scope.cloudUid != owner ||
        alias == target ||
        op.kind != SyncOperationKind.material) {
      return false;
    }
    final rows = await db
        .customSelect(
          """SELECT m.id, m.audio_asset_id, a.sha256, a.byte_length, a.media_type,
                m.duration_ms, m.downloaded_at_ms, c.sha256 AS catalog_sha,
                s.state
         FROM materials m JOIN media_assets a ON a.owner_id=m.owner_id AND a.id=m.audio_asset_id
         LEFT JOIN cloud_material_catalog c ON c.owner_id=m.owner_id AND c.material_id=m.id
         LEFT JOIN material_sync_state s ON s.owner_id=m.owner_id AND s.material_id=m.id
         WHERE m.owner_id=? AND m.id IN (?,?)""",
          variables: [
            Variable.withString(owner),
            Variable.withString(alias),
            Variable.withString(target),
          ],
        )
        .get();
    if (rows.length != 2) return false;
    final a = rows.singleWhere((r) => r.read<String>('id') == alias);
    final b = rows.singleWhere((r) => r.read<String>('id') == target);
    if (a.readNullable<String>('catalog_sha') != null ||
        b.readNullable<String>('catalog_sha') != canonical.sha256 ||
        b.readNullable<String>('state') != 'cloudReady' ||
        a.readNullable<int>('duration_ms') != null ||
        a.read<String>('audio_asset_id') != b.read<String>('audio_asset_id') ||
        rows.any(
          (r) =>
              r.read<String>('sha256') != canonical.sha256 ||
              r.read<int>('byte_length') != canonical.byteLength ||
              r.read<String>('media_type') != canonical.mediaType,
        )) {
      return false;
    }
    if (await _hasReferences(alias, target, op.opId)) return false;
    // Source paths are app-private local metadata. Preserve them, and keep
    // the shared audio asset/file intact.
    for (final table in ['material_sources', 'folder_source_entries']) {
      await db.customStatement(
        'UPDATE $table SET material_id=? WHERE owner_id=? AND material_id=?',
        [target, owner, alias],
      );
    }
    await db.customStatement(
      'UPDATE materials SET downloaded_at_ms=COALESCE(downloaded_at_ms,?) WHERE owner_id=? AND id=?',
      [a.readNullable<int>('downloaded_at_ms'), owner, target],
    );
    // Retain the old operation as historical evidence; do not forge a
    // publication/authoring receipt for the canonical ID.
    await SqliteSyncOutbox(
      scope: scope,
      db: db,
    ).complete(owner, op.opId, DateTime.now());
    await db.customStatement(
      'DELETE FROM materials WHERE owner_id=? AND id=?',
      [owner, alias],
    );
    return true;
  });

  Future<bool> _hasReferences(String alias, String target, String opId) async {
    final owner = scope.ownerId;
    Future<bool> exists(String sql, List<String> args) async =>
        (await db
                .customSelect(
                  sql,
                  variables: args.map(Variable.withString).toList(),
                )
                .get())
            .isNotEmpty;
    // Never silently discard an authored subtitle, learning revision, user
    // edit, progress stream, bookmark, or a folder membership.
    for (final table in [
      'subtitle_tracks',
      'learning_documents',
      'learning_current',
      'learning_cloud_current',
      'learning_remote_pending',
      'learning_items',
      'learning_occurrences',
      'learner_items',
      'bookmarks',
      'playback_progress',
      'playback_resume_state',
      'progress_stream_state',
      'progress_conflicts',
      'playback_history_hidden',
      'playlist_entries',
      'offline_download_requests',
      'dictionary_remote_context_projections',
    ]) {
      if (await exists(
        'SELECT 1 FROM $table WHERE owner_id=? AND material_id=? LIMIT 1',
        [owner, alias],
      )) {
        return true;
      }
    }
    if (await exists(
      """SELECT 1 FROM sync_outbox WHERE owner_id=? AND
          (entity_id=? OR instr(payload_json,?)>0) AND op_id<>? LIMIT 1""",
      [owner, alias, alias, opId],
    )) {
      return true;
    }
    if (await exists(
      """SELECT 1 FROM library_changes WHERE owner_id=? AND
          (entity_id=? OR (entity_id=? AND field='materialDeleted')) LIMIT 1""",
      [owner, alias, target],
    )) {
      return true;
    }
    for (final table in ['sync_v2_manifest_catalog', 'sync_v2_tombstones']) {
      if (await exists(
        "SELECT 1 FROM $table WHERE owner_id=? AND (entity_id=? OR substr(entity_id,1,length(?)+1)=?||':') LIMIT 1",
        [owner, alias, alias, alias],
      )) {
        return true;
      }
    }
    if (await exists(
      'SELECT 1 FROM dictionary_word_contexts WHERE owner_id=? AND instr(payload_json,?)>0 LIMIT 1',
      [owner, alias],
    )) {
      return true;
    }
    if (await exists(
      'SELECT 1 FROM dictionary_saved_words WHERE instr(payload_json,?)>0 LIMIT 1',
      [alias],
    )) {
      return true;
    }
    if (await exists(
      'SELECT 1 FROM sync_v2_tombstones WHERE owner_id=? AND entity_id=? LIMIT 1',
      [owner, target],
    )) {
      return true;
    }
    return exists(
      'SELECT 1 FROM sync_delta_inbox WHERE local_uid=? AND (entity_id=? OR instr(event_json,?)>0) LIMIT 1',
      [owner, alias, alias],
    );
  }
}
