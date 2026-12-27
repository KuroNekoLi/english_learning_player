import 'dart:convert';

import 'package:drift/drift.dart';

import '../../../core/account/account_scope.dart';
import '../../../core/db/local_database.dart';
import '../../../core/sync/sync_contracts.dart';
import '../domain/material_repository.dart';

/// Focused SQLite store for cloud catalog reads, offline download intents,
/// and verified playback sidecar manifests.
final class SqliteCloudCatalogStore {
  const SqliteCloudCatalogStore(
    this._scope,
    this._database, {
    required this.ensureAsset,
  });

  final AccountScope _scope;
  final LocalDatabase _database;
  final Future<String> Function(
    StoredAudioAsset asset,
    DateTime createdAt, {
    bool requireMatchingMetadata,
  }) ensureAsset;

  Future<void> replaceCloudCatalog(List<CloudMaterialMetadata> catalog) =>
      _database.transaction(() async {
        final now = DateTime.now().toUtc();
        await _database.customStatement(
          'DELETE FROM cloud_material_catalog WHERE owner_id = ?',
          [_scope.ownerId],
        );
        for (final item in catalog) {
          final assetId = await ensureAsset(
            StoredAudioAsset(
              id: item.assetId,
              sha256: item.sha256,
              byteLength: item.byteLength,
              mediaType: item.mediaType,
              relativePath: '',
            ),
            now,
            requireMatchingMetadata: true,
          );
          await _database.customStatement(
            '''
            INSERT INTO materials
              (owner_id, id, audio_asset_id, title, source_file_name, status, created_at_ms)
            VALUES (?, ?, ?, ?, ?, 'localReady', ?)
            ON CONFLICT(owner_id, id) DO UPDATE SET
              audio_asset_id = excluded.audio_asset_id,
              source_file_name = COALESCE(excluded.source_file_name, materials.source_file_name)
              WHERE EXISTS (
                SELECT 1 FROM media_assets AS a
                WHERE a.owner_id = materials.owner_id
                  AND a.id = materials.audio_asset_id AND a.relative_path = ''
              )
            ''',
            [
              _scope.ownerId,
              item.materialId,
              assetId,
              item.title,
              item.sourceFileName,
              now.millisecondsSinceEpoch,
            ],
          );
          await _database.customStatement(
            '''
            INSERT INTO material_sync_state
              (owner_id, material_id, state, last_synced_at_ms)
            VALUES (?, ?, 'cloudReady', ?)
            ON CONFLICT(owner_id, material_id) DO NOTHING
            ''',
            [_scope.ownerId, item.materialId, now.millisecondsSinceEpoch],
          );
          await _database.customStatement(
            '''
            INSERT INTO cloud_material_catalog
              (owner_id, material_id, sha256, payload_json, catalog_scope)
            VALUES (?, ?, ?, ?, ?)
            ON CONFLICT(owner_id, material_id) DO UPDATE SET
              sha256 = excluded.sha256,
              payload_json = excluded.payload_json,
              catalog_scope = excluded.catalog_scope
            ''',
            [
              _scope.ownerId,
              item.materialId,
              item.sha256,
              jsonEncode(item.toLocalCatalogDocument(_scope.cloudUid)),
              item.catalogScope,
            ],
          );
        }
        await _database.customStatement(
          '''
          DELETE FROM offline_download_requests AS request
          WHERE request.owner_id = ? AND NOT EXISTS (
            SELECT 1 FROM cloud_material_catalog AS catalog
            WHERE catalog.owner_id = request.owner_id
              AND catalog.material_id = request.material_id
              AND catalog.sha256 = request.sha256
          )
          ''',
          [_scope.ownerId],
        );
      });

  /// Applies a validated account snapshot and its high-water in one SQLite
  /// transaction. Only metadata/manifests are stored; content bodies remain
  /// lazy and local pending LibraryChange rows keep precedence.

  Future<List<Map<String, Object?>>> playbackManifests(
    String materialId,
    String scope,
  ) async {
    if (scope != 'subtitles' && scope != 'learning') {
      throw ArgumentError.value(scope);
    }
    final rows = await _database
        .customSelect(
          """
      SELECT payload_json FROM sync_v2_manifest_catalog
      WHERE owner_id = ? AND scope = ?
      AND (entity_id = ? OR substr(entity_id, 1, length(?) + 1) = ? || ':')
      ORDER BY entity_id
      """,
          variables: [
            Variable.withString(_scope.ownerId),
            Variable.withString(scope),
            Variable.withString(materialId),
            Variable.withString(materialId),
            Variable.withString(materialId),
          ],
        )
        .get();
    return rows
        .map(
          (row) => (jsonDecode(row.read<String>('payload_json')) as Map)
              .cast<String, Object?>(),
        )
        .toList(growable: false);
  }


  Future<void> rememberSharedPlayback(
    CloudMaterialMetadata item,
  ) => _database.transaction(() async {
    final existing = await readCloudMaterial(item.materialId);
    if (item.catalogScope != 'platform' ||
        (existing != null && existing.catalogScope != 'platform')) {
      throw const SyncFailure(SyncFailureKind.invalidData, 'invalid_catalog');
    }
    if (existing == null) {
      final collision = await _database
          .customSelect(
            'SELECT id FROM materials WHERE owner_id = ? AND id = ?',
            variables: [Variable(_scope.ownerId), Variable(item.materialId)],
          )
          .getSingleOrNull();
      if (collision != null) {
        throw const SyncFailure(SyncFailureKind.invalidData, 'invalid_catalog');
      }
    }
    await upsertCloudMaterialDelta(item);
  });

  /// Apply one remote material without deleting/replacing the complete catalog.
  /// Returns false when its user-visible and asset metadata are unchanged.
  Future<bool> upsertCloudMaterialDelta(CloudMaterialMetadata item) =>
      _database.transaction(() async {
        final previous = await readCloudMaterial(item.materialId);
        if (previous != null &&
            previous.title == item.title &&
            previous.assetId == item.assetId &&
            previous.sha256 == item.sha256 &&
            previous.byteLength == item.byteLength &&
            previous.mediaType == item.mediaType &&
            previous.storagePath == item.storagePath &&
            previous.catalogScope == item.catalogScope &&
            previous.sourceFileName == item.sourceFileName &&
            previous.publishedAt == item.publishedAt &&
            previous.publishedAtPrecision == item.publishedAtPrecision &&
            previous.sourceChannelId == item.sourceChannelId &&
            previous.sourceChannelName == item.sourceChannelName) {
          return false;
        }
        final now = DateTime.now().toUtc();
        final assetId = await ensureAsset(
          StoredAudioAsset(
            id: item.assetId,
            sha256: item.sha256,
            byteLength: item.byteLength,
            mediaType: item.mediaType,
            relativePath: '',
          ),
          now,
          requireMatchingMetadata: true,
        );
        await _database.customStatement(
          '''
          INSERT INTO materials
            (owner_id, id, audio_asset_id, title, source_file_name, status, created_at_ms)
          VALUES (?, ?, ?, ?, ?, 'localReady', ?)
          ON CONFLICT(owner_id, id) DO UPDATE SET
            audio_asset_id = excluded.audio_asset_id,
            source_file_name = COALESCE(excluded.source_file_name, materials.source_file_name)
            WHERE EXISTS (
              SELECT 1 FROM media_assets AS a
              WHERE a.owner_id = materials.owner_id
                AND a.id = materials.audio_asset_id AND a.relative_path = ''
            )
          ''',
          [
            _scope.ownerId,
            item.materialId,
            assetId,
            item.title,
            item.sourceFileName,
            now.millisecondsSinceEpoch,
          ],
        );
        await _database.customStatement(
          '''
          INSERT INTO material_sync_state
            (owner_id, material_id, state, last_synced_at_ms)
          VALUES (?, ?, 'cloudReady', ?)
          ON CONFLICT(owner_id, material_id) DO NOTHING
          ''',
          [_scope.ownerId, item.materialId, now.millisecondsSinceEpoch],
        );
        await _database.customStatement(
          '''
          INSERT INTO cloud_material_catalog
            (owner_id, material_id, sha256, payload_json, catalog_scope)
          VALUES (?, ?, ?, ?, ?)
          ON CONFLICT(owner_id, material_id) DO UPDATE SET
            sha256 = excluded.sha256,
            payload_json = excluded.payload_json,
            catalog_scope = excluded.catalog_scope
          ''',
          [
            _scope.ownerId,
            item.materialId,
            item.sha256,
            jsonEncode(item.toLocalCatalogDocument(_scope.cloudUid)),
            item.catalogScope,
          ],
        );
        await _database.customStatement(
          '''
          DELETE FROM offline_download_requests
          WHERE owner_id = ? AND material_id = ? AND sha256 != ?
          ''',
          [_scope.ownerId, item.materialId, item.sha256],
        );
        return true;
      });

  /// Remove only the cloud membership. Bookmarks, progress, learning records,
  /// and any locally stored audio remain available for local references.
  Future<bool> removeCloudMaterialDelta(
    String materialId, {
    String? catalogScope,
  }) => _database.transaction(() async {
    final previous = await readCloudMaterial(materialId);
    if (previous == null ||
        (catalogScope != null && previous.catalogScope != catalogScope)) {
      return false;
    }
    await _database.customStatement(
      'DELETE FROM cloud_material_catalog WHERE owner_id = ? AND material_id = ?',
      [_scope.ownerId, materialId],
    );
    await _database.customStatement(
      'DELETE FROM offline_download_requests WHERE owner_id = ? AND material_id = ?',
      [_scope.ownerId, materialId],
    );
    return true;
  });

  Future<void> requestOfflineDownload(CloudMaterialMetadata item) =>
      _database.customStatement(
        '''
        INSERT INTO offline_download_requests (owner_id, material_id, sha256)
        SELECT owner_id, material_id, sha256 FROM cloud_material_catalog
        WHERE owner_id = ? AND material_id = ? AND sha256 = ?
        ON CONFLICT(owner_id, material_id) DO UPDATE SET sha256 = excluded.sha256
        ''',
        [_scope.ownerId, item.materialId, item.sha256],
      );

  Future<void> finishOfflineDownload(CloudMaterialMetadata item) =>
      _database.customStatement(
        '''
        DELETE FROM offline_download_requests
        WHERE owner_id = ? AND material_id = ? AND sha256 = ?
        ''',
        [_scope.ownerId, item.materialId, item.sha256],
      );

  Future<List<CloudMaterialMetadata>> pendingOfflineDownloads() async {
    final rows = await _database
        .customSelect(
          '''
      SELECT catalog.payload_json, catalog.catalog_scope FROM offline_download_requests AS request
      JOIN cloud_material_catalog AS catalog USING (owner_id, material_id, sha256)
      WHERE request.owner_id = ?
      ''',
          variables: [Variable.withString(_scope.ownerId)],
        )
        .get();
    return rows.map(_decodeCloudMaterial).toList(growable: false);
  }

  /// Read the authoritative, locally projected child manifests. No remote read.
  Future<
    ({List<Map<String, Object?>> subtitles, Map<String, Object?>? learning})
  >
  readOfflineMaterialManifests(String materialId) async {
    final rows = await _database
        .customSelect(
          '''
      SELECT scope, payload_json FROM sync_v2_manifest_catalog
      WHERE owner_id = ? AND (
        (scope = 'subtitles' AND substr(entity_id, 1, length(?) + 1) = ? || ':')
        OR (scope = 'learning' AND entity_id = ?))
      ''',
          variables: [
            Variable.withString(_scope.ownerId),
            Variable.withString(materialId),
            Variable.withString(materialId),
            Variable.withString(materialId),
          ],
        )
        .get();
    final subtitles = <Map<String, Object?>>[];
    Map<String, Object?>? learning;
    for (final row in rows) {
      final payload =
          jsonDecode(row.read<String>('payload_json')) as Map<String, Object?>;
      if (row.read<String>('scope') == 'subtitles') {
        subtitles.add(payload);
      } else {
        learning = payload;
      }
    }
    return (
      subtitles: List<Map<String, Object?>>.unmodifiable(subtitles),
      learning: learning,
    );
  }

  Future<List<CloudMaterialMetadata>> cloudCatalog() async {
    final rows = await _database
        .customSelect(
          '''
      SELECT payload_json, catalog_scope FROM cloud_material_catalog
      WHERE owner_id = ? ORDER BY material_id
      ''',
          variables: [Variable.withString(_scope.ownerId)],
        )
        .get();
    return List.unmodifiable(rows.map(_decodeCloudMaterial));
  }

  Future<CloudMaterialMetadata?> readCloudMaterial(String materialId) async {
    final row = await _database
        .customSelect(
          '''SELECT payload_json, catalog_scope FROM cloud_material_catalog
         WHERE owner_id = ? AND material_id = ?''',
          variables: [
            Variable.withString(_scope.ownerId),
            Variable.withString(materialId),
          ],
        )
        .getSingleOrNull();
    return row == null ? null : _decodeCloudMaterial(row);
  }

  CloudMaterialMetadata _decodeCloudMaterial(QueryRow row) =>
      CloudMaterialMetadata.fromDocument(
        _scope.cloudUid,
        jsonDecode(row.read<String>('payload_json')) as Map<String, Object?>,
        scopeOverride: row.read<String>('catalog_scope'),
      );

}
