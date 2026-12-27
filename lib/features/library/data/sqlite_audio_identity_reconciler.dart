import 'package:drift/drift.dart';

import '../../../core/account/account_scope.dart';
import '../../../core/db/local_database.dart';
import '../../../core/sync/sqlite_sync_outbox.dart';
import '../../../core/sync/sync_contracts.dart';
import '../domain/reconciliation_sidecars.dart';
import 'sqlite_sidecar_reconciler.dart';

/// Adopt an already projected canonical material only for a never-published
/// alias, with optional verified sidecar migration.
final class SqliteAudioIdentityReconciler {
  const SqliteAudioIdentityReconciler(
    this.scope,
    this.db, {
    this.verifySidecars,
    this.authorized,
  });
  final Future<bool> Function(String, ReconciliationSidecars)? verifySidecars;
  final Future<bool> Function()? authorized;
  final AccountScope scope;
  final LocalDatabase db;

  Future<bool> reconcile(
    SyncOperation op,
    CloudMaterialMetadata canonical,
  ) async {
    final sidecars = SqliteSidecarReconciler(scope, db);
    ReconciliationSidecars? evidence;
    if (verifySidecars != null && authorized != null) {
      evidence = await db.transaction(() async {
        if (await _eligible(op, canonical, allowSidecars: true) == null) {
          return null;
        }
        return sidecars.inspect(op.entityId, canonical.materialId);
      });
      if (evidence == null) return false;
      if (evidence.tracks.isNotEmpty || evidence.learning != null) {
        if (!await authorized!() ||
            !await verifySidecars!(canonical.materialId, evidence)) {
          return false;
        }
      }
    }
    final verified = evidence;
    return db.transaction(() async {
      final row = await _eligible(
        op,
        canonical,
        allowSidecars: verified != null,
      );
      if (row == null) return false;
      if (verified != null) {
        final latest = await sidecars.inspect(
          op.entityId,
          canonical.materialId,
        );
        if (latest == null ||
            !verified.sameAs(latest) ||
            !await authorized!()) {
          return false;
        }
        await sidecars.migrate(
          op.entityId,
          canonical.materialId,
          verified,
          authorized!,
        );
      }
      await _adopt(op, canonical, row);
      if (authorized != null && !await authorized!()) {
        throw const SyncFailure(
          SyncFailureKind.permissionDenied,
          'consent_required',
        );
      }
      return true;
    });
  }

  Future<QueryRow?> _eligible(
    SyncOperation op,
    CloudMaterialMetadata canonical, {
    required bool allowSidecars,
  }) async {
    final owner = scope.ownerId;
    final alias = op.entityId;
    final target = canonical.materialId;
    if (op.ownerId != owner ||
        scope.cloudUid != owner ||
        alias == target ||
        op.kind != SyncOperationKind.material) {
      return null;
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
    if (rows.length != 2) return null;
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
      return null;
    }
    if (await _hasReferences(
      alias,
      target,
      op.opId,
      allowSidecars: allowSidecars,
    )) {
      return null;
    }
    return a;
  }

  Future<void> _adopt(
    SyncOperation op,
    CloudMaterialMetadata canonical,
    QueryRow a,
  ) async {
    final owner = scope.ownerId,
        alias = op.entityId,
        target = canonical.materialId;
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
  }

  Future<bool> _hasReferences(
    String alias,
    String target,
    String opId, {
    required bool allowSidecars,
  }) async {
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
      if (!allowSidecars) ...[
        'subtitle_tracks',
        'learning_documents',
        'learning_current',
        'learning_items',
        'learning_occurrences',
      ],
      'learning_cloud_current',
      'learning_remote_pending',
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
          (entity_id=? OR instr(payload_json,?)>0) AND op_id<>?
          ${allowSidecars ? "AND NOT (entity_id=? AND entity_type IN ('subtitle','learning') AND state IN ('queued','waitingForAuth'))" : ''}
          LIMIT 1""",
      [owner, alias, alias, opId, if (allowSidecars) alias],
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
    if (await exists(
      'SELECT 1 FROM folder_import_choices WHERE owner_id=? AND selection=? LIMIT 1',
      [owner, alias],
    )) {
      return true;
    }
    return exists(
      'SELECT 1 FROM sync_delta_inbox WHERE local_uid=? AND (entity_id=? OR instr(event_json,?)>0) LIMIT 1',
      [owner, alias, alias],
    );
  }
}
