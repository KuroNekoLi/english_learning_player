import 'package:drift/drift.dart';
import 'package:uuid/uuid.dart';

import '../../../core/account/account_scope.dart';
import '../../../core/db/local_database.dart';
import '../../../core/sync/sqlite_sync_outbox.dart';
import '../../../core/sync/sync_contracts.dart';
import '../../subtitles/domain/subtitle_models.dart';
import '../../sync/domain/account_snapshot.dart';
import '../../sync/domain/sync_v3.dart';
import '../domain/material_repository.dart';
import 'sqlite_cloud_catalog_store.dart';
import 'sqlite_folder_source_store.dart';
import 'sqlite_library_changes.dart';
import 'sqlite_subtitle_track_store.dart';
import 'sqlite_sync_v3_catalog_applier.dart';

final class SqliteMaterialRepository
    implements
        MaterialRepository,
        SourceMaterialReplacementRepository,
        FolderReconciliationRepository,
        CloudMaterialCacheRepository,
        CloudSubtitleCacheRepository,
        SubtitleTrackBatchWriter {
  const SqliteMaterialRepository({
    required this._scope,
    required this._database,
  });

  final AccountScope _scope;
  final LocalDatabase _database;

  Future<void> close() => _database.close();

  SqliteFolderSourceStore get _folders =>
      SqliteFolderSourceStore(_scope, _database);
  SqliteSubtitleTrackStore get _subtitles =>
      SqliteSubtitleTrackStore(_scope, _database);
  SqliteCloudCatalogStore get _catalog => SqliteCloudCatalogStore(
    _scope,
    _database,
    ensureAsset: _ensureAsset,
  );
  SqliteSyncV3CatalogApplier get _v3Applier => SqliteSyncV3CatalogApplier(
    _scope,
    _database,
    ensureAsset: _ensureAsset,
    catalog: _catalog,
  );

  @override
  Future<List<FolderSourceRecord>> listFolderSources(String bindingId) =>
      _folders.listFolderSources(bindingId);

  @override
  Future<void> finishFolderScan({
    required String bindingId,
    required Set<String> inventoryPaths,
  }) => _folders.finishFolderScan(
    bindingId: bindingId,
    inventoryPaths: inventoryPaths,
  );

  @override
  Future<void> saveFolderSource({
    required String bindingId,
    required String relativePath,
    required String materialId,
    required String contentSha256,
  }) => _folders.saveFolderSource(
    bindingId: bindingId,
    relativePath: relativePath,
    materialId: materialId,
    contentSha256: contentSha256,
  );

  @override
  Future<void> addToFolderPlaylist({
    required String bindingId,
    required String materialId,
    required String title,
  }) => _folders.addToFolderPlaylist(
    bindingId: bindingId,
    materialId: materialId,
    title: title,
  );

  Future<void> replaceCloudCatalog(List<CloudMaterialMetadata> catalog) =>
      _catalog.replaceCloudCatalog(catalog);

  Future<void> applyAccountSnapshot({
    required String projectId,
    required AccountSnapshot snapshot,
    required int initializedAtMs,
    bool recordV2Cursor = true,
    String catalogScope = 'private',
  }) => _v3Applier.applyAccountSnapshot(
    projectId: projectId,
    snapshot: snapshot,
    initializedAtMs: initializedAtMs,
    recordV2Cursor: recordV2Cursor,
    catalogScope: catalogScope,
  );

  Future<void> applyV3CatalogBaseline({
    required String projectId,
    required AccountSnapshot snapshot,
    required int nowMs,
    String catalogScope = 'private',
  }) => _v3Applier.applyV3CatalogBaseline(
    projectId: projectId,
    snapshot: snapshot,
    nowMs: nowMs,
    catalogScope: catalogScope,
  );

  Future<void> applyV3CatalogEvent(
    SyncV3Event event,
  ) => _v3Applier.applyV3CatalogEvent(event);

  Future<List<Map<String, Object?>>> playbackManifests(
    String materialId,
    String scope,
  ) => _catalog.playbackManifests(materialId, scope);

  Future<void> rememberSharedPlayback(CloudMaterialMetadata item) =>
      _catalog.rememberSharedPlayback(item);

  Future<bool> upsertCloudMaterialDelta(CloudMaterialMetadata item) =>
      _catalog.upsertCloudMaterialDelta(item);

  Future<bool> removeCloudMaterialDelta(
    String materialId, {
    String? catalogScope,
  }) => _catalog.removeCloudMaterialDelta(
    materialId,
    catalogScope: catalogScope,
  );

  Future<void> requestOfflineDownload(CloudMaterialMetadata item) =>
      _catalog.requestOfflineDownload(item);

  Future<void> finishOfflineDownload(CloudMaterialMetadata item) =>
      _catalog.finishOfflineDownload(item);

  Future<List<CloudMaterialMetadata>> pendingOfflineDownloads() =>
      _catalog.pendingOfflineDownloads();

  Future<
    ({List<Map<String, Object?>> subtitles, Map<String, Object?>? learning})
  >
  readOfflineMaterialManifests(String materialId) =>
      _catalog.readOfflineMaterialManifests(materialId);

  Future<List<CloudMaterialMetadata>> cloudCatalog() =>
      _catalog.cloudCatalog();

  Future<CloudMaterialMetadata?> readCloudMaterial(String materialId) =>
      _catalog.readCloudMaterial(materialId);

  @override
  Future<List<LearningMaterial>> listMaterials() =>
      _database.transaction(() async {
        // Repair historical V2 delta projections that created the material
        // and catalog row but omitted its sync-state row. Never overwrite an
        // existing local operation's state or touch other accounts.
        await _database.customStatement(
          '''
          INSERT INTO material_sync_state
            (owner_id, material_id, state, last_synced_at_ms)
          SELECT m.owner_id, m.id, 'cloudReady', ?
          FROM materials m
          JOIN cloud_material_catalog c
            ON c.owner_id = m.owner_id AND c.material_id = m.id
          LEFT JOIN material_sync_state ms
            ON ms.owner_id = m.owner_id AND ms.material_id = m.id
          WHERE m.owner_id = ? AND m.status = 'localReady'
            AND ms.material_id IS NULL
          ON CONFLICT(owner_id, material_id) DO NOTHING
          ''',
          [DateTime.now().millisecondsSinceEpoch, _scope.ownerId],
        );
        final library = await SqliteLibraryChanges(
          _database,
          _scope.ownerId,
        ).structure(materialDisplayOnly: true);
        final rows = await _database
            .customSelect(
              '''
      SELECT m.id, m.owner_id, m.title, m.audio_asset_id,
             COALESCE(ms.state, m.status) AS status,
             m.created_at_ms, m.duration_ms, m.downloaded_at_ms,
             a.sha256, a.byte_length,
             a.relative_path,
             c.sha256 AS cloud_sha256,
             c.catalog_scope AS catalog_scope,
             json_extract(c.payload_json, '\$.publishedAt') AS publishedAt,
             json_extract(c.payload_json, '\$.publishedAtPrecision') AS publishedAtPrecision,
             json_extract(c.payload_json, '\$.sourceChannelId') AS sourceChannelId,
             json_extract(c.payload_json, '\$.sourceChannelName') AS sourceChannelName,
             json_extract(c.payload_json, '\$.title') AS cloud_title,
             COALESCE(json_extract(c.payload_json, '\$.sourceFileName'),
                      m.source_file_name) AS source_file_name
      FROM materials AS m
      JOIN media_assets AS a
        ON a.owner_id = m.owner_id AND a.id = m.audio_asset_id
      LEFT JOIN material_sync_state AS ms
        ON ms.owner_id = m.owner_id AND ms.material_id = m.id
      LEFT JOIN cloud_material_catalog AS c
        ON c.owner_id = m.owner_id AND c.material_id = m.id
      WHERE m.owner_id = ? AND (a.relative_path != '' OR c.material_id IS NOT NULL)
      ORDER BY m.created_at_ms DESC, m.id ASC
      ''',
              variables: [Variable.withString(_scope.ownerId)],
            )
            .get();

        final subtitleRows = await _database
            .customSelect(
              '''SELECT material_id, language_tag, source_name, is_selected
             FROM subtitle_tracks WHERE owner_id = ?
             ORDER BY material_id, language_tag, is_selected DESC, source_name''',
              variables: [Variable.withString(_scope.ownerId)],
            )
            .get();
        final tracksByMaterial = <String, List<MaterialSubtitleTrackSummary>>{};
        for (final row in subtitleRows) {
          tracksByMaterial
              .putIfAbsent(row.read<String>('material_id'), () => [])
              .add(
                MaterialSubtitleTrackSummary(
                  languageTag: row.read<String>('language_tag'),
                  sourceName: row.read<String>('source_name'),
                  isSelected: row.read<int>('is_selected') == 1,
                ),
              );
        }

        final manifests = await _database
            .customSelect(
              '''
          SELECT v.scope, v.entity_id,
            json_extract(v.payload_json, '\$.languageTag') AS language_tag
          FROM sync_v2_manifest_catalog v
          WHERE v.owner_id = ? AND v.scope IN ('subtitles', 'learning')
          ''',
              variables: [Variable.withString(_scope.ownerId)],
            )
            .get();
        final cloudLanguages = <String, Set<String>>{};
        final cloudLearning = <String>{};
        for (final manifest in manifests) {
          final entityId = manifest.read<String>('entity_id');
          if (manifest.read<String>('scope') == 'learning') {
            cloudLearning.add(entityId);
          } else {
            final separator = entityId.lastIndexOf(':');
            final language = manifest.readNullable<String>('language_tag');
            if (separator > 0 && language != null) {
              cloudLanguages
                  .putIfAbsent(entityId.substring(0, separator), () => {})
                  .add(language.toLowerCase());
            }
          }
        }
        return List.unmodifiable(
          rows
              .where(
                (row) =>
                    !library.removedMaterials.contains(row.read<String>('id')),
              )
              .map(
                (row) => LearningMaterial(
                  id: row.read<String>('id'),
                  ownerId: row.read<String>('owner_id'),
                  title: library.materialTitle(
                    row.read<String>('id'),
                    row.readNullable<String>('cloud_title') ??
                        row.read<String>('title'),
                  ),
                  sourceFileName: row.readNullable<String>('source_file_name'),
                  publishedAt: DateTime.tryParse(
                    row.readNullable<String>('publishedAt') ?? '',
                  )?.toUtc(),
                  publishedAtPrecision: row.readNullable<String>(
                    'publishedAtPrecision',
                  ),
                  sourceChannelId: row.readNullable<String>('sourceChannelId'),
                  sourceChannelName: row.readNullable<String>(
                    'sourceChannelName',
                  ),
                  audioAssetId: row.read<String>('audio_asset_id'),
                  audioSha256: row.read<String>('sha256'),
                  byteLength: row.read<int>('byte_length'),
                  hasOfflineAudio: row.read<String>('relative_path').isNotEmpty,
                  cloudAudioUpdateAvailable:
                      row.read<String>('relative_path').isNotEmpty &&
                      row.readNullable<String>('cloud_sha256') != null &&
                      row.read<String>('cloud_sha256') !=
                          row.read<String>('sha256'),
                  status: MaterialStatus.values.byName(
                    row.read<String>('status'),
                  ),
                  createdAt: DateTime.fromMillisecondsSinceEpoch(
                    row.read<int>('created_at_ms'),
                    isUtc: true,
                  ),
                  downloadedAt: _dateFromNullableMs(
                    row.readNullable<int>('downloaded_at_ms'),
                  ),
                  durationMs: row.readNullable<int>('duration_ms'),
                  subtitleTracks: List.unmodifiable(
                    tracksByMaterial[row.read<String>('id')] ?? const [],
                  ),
                  cloudSubtitleLanguages:
                      row.readNullable<String>('cloud_sha256') == null
                      ? const []
                      : List.unmodifiable(
                          cloudLanguages[row.read<String>('id')] ??
                              const <String>{},
                        ),
                  hasCloudLearning:
                      row.readNullable<String>('cloud_sha256') != null &&
                      cloudLearning.contains(row.read<String>('id')),
                  isPlatform:
                      row.readNullable<String>('catalog_scope') == 'platform',
                ),
              ),
        );
      });

  @override
  Future<void> saveDuration({
    required String materialId,
    required int durationMs,
  }) async {
    if (durationMs <= 0) return;
    await _database.customStatement(
      'UPDATE materials SET duration_ms = ? WHERE owner_id = ? AND id = ?',
      [durationMs, _scope.ownerId, materialId],
    );
  }

  @override
  Future<StoredAudioAsset?> audioAssetForMaterial(String materialId) async {
    final rows = await _database
        .customSelect(
          '''
          SELECT a.id, a.sha256, a.byte_length, a.media_type, a.relative_path
          FROM materials AS m
          JOIN media_assets AS a
            ON a.owner_id = m.owner_id AND a.id = m.audio_asset_id
          WHERE m.owner_id = ? AND m.id = ?
          LIMIT 1
          ''',
          variables: [
            Variable.withString(_scope.ownerId),
            Variable.withString(materialId),
          ],
        )
        .get();
    if (rows.isEmpty) return null;
    final row = rows.single;
    return StoredAudioAsset(
      id: row.read<String>('id'),
      sha256: row.read<String>('sha256'),
      byteLength: row.read<int>('byte_length'),
      mediaType: row.read<String>('media_type'),
      relativePath: row.read<String>('relative_path'),
    );
  }

  @override
  Future<InsertMaterialResult> insertAudio({
    required StoredAudioAsset asset,
    required String sourceKey,
    required String title,
    String? sourceFileName,
    required String materialId,
    required DateTime createdAt,
  }) async => _database.transaction(() async {
    final storedCreatedAt = DateTime.fromMillisecondsSinceEpoch(
      createdAt.millisecondsSinceEpoch,
      isUtc: true,
    );
    final existing = await _database
        .customSelect(
          '''
      SELECT m.id, m.owner_id, m.title, m.source_file_name, m.audio_asset_id, m.status,
             m.created_at_ms, m.duration_ms, m.downloaded_at_ms,
             a.sha256, a.byte_length
      FROM material_sources AS s
      JOIN materials AS m
        ON m.owner_id = s.owner_id AND m.id = s.material_id
      JOIN media_assets AS a
        ON a.owner_id = s.owner_id AND a.id = s.asset_id
      WHERE s.owner_id = ? AND s.source_key = ? AND a.sha256 = ?
      ''',
          variables: [
            Variable.withString(_scope.ownerId),
            Variable.withString(sourceKey),
            Variable.withString(asset.sha256),
          ],
        )
        .get();
    // A source key identifies the import path, not the audio identity.
    // Reuse an active material by account + exact bytes even when the source
    // key/name differs (BBC Publisher, iCloud mirror, or manual import).
    final reusable = await _findReusableAudio(asset);
    if (reusable != null) {
      final id = reusable.read<String>('id');
      final assetId = await _ensureAsset(
        asset,
        storedCreatedAt,
        requireMatchingMetadata: true,
      );
      await _database.customStatement(
        '''INSERT INTO material_sources
           (owner_id, source_key, asset_id, material_id) VALUES (?, ?, ?, ?)
           ON CONFLICT(owner_id, source_key, asset_id)
           DO UPDATE SET material_id = excluded.material_id''',
        [_scope.ownerId, sourceKey, assetId, id],
      );
      await _database.customStatement(
        '''UPDATE materials SET downloaded_at_ms = COALESCE(downloaded_at_ms, ?)
           WHERE owner_id = ? AND id = ?''',
        [storedCreatedAt.millisecondsSinceEpoch, _scope.ownerId, id],
      );
      final material = await cacheCloudAudio(
        materialId: id,
        asset: asset,
        title: reusable.read<String>('title'),
        cachedAt: storedCreatedAt,
      );
      return InsertMaterialResult(material: material, wasDuplicate: true);
    }
    // A rescan of an explicitly deleted source must not resurrect it.
    if (existing.isNotEmpty) {
      return InsertMaterialResult(
        material: _materialFromRow(existing.single),
        wasDuplicate: true,
      );
    }

    final assetId = await _ensureAsset(asset, storedCreatedAt);
    await _database.customStatement(
      '''
      INSERT INTO materials
        (owner_id, id, audio_asset_id, title, source_file_name, status, created_at_ms,
         downloaded_at_ms)
      VALUES (?, ?, ?, ?, ?, 'localReady', ?, ?)
      ''',
      [
        _scope.ownerId,
        materialId,
        assetId,
        title,
        sourceFileName,
        storedCreatedAt.millisecondsSinceEpoch,
        storedCreatedAt.millisecondsSinceEpoch,
      ],
    );
    await _database.customStatement(
      '''
      INSERT INTO material_sources (owner_id, source_key, asset_id, material_id)
      VALUES (?, ?, ?, ?)
      ''',
      [_scope.ownerId, sourceKey, assetId, materialId],
    );
    final payload = SqliteSyncOutbox.canonicalMaterialPayload(
      materialId: materialId,
      title: title,
      assetId: assetId,
      sha256: asset.sha256,
      byteLength: asset.byteLength,
      mediaType: asset.mediaType,
      sourceFileName: sourceFileName,
    );
    await SqliteSyncOutbox.enqueueMaterialInTransaction(
      db: _database,
      ownerId: _scope.ownerId,
      materialId: materialId,
      payloadJson: payload,
      nowMs: storedCreatedAt.millisecondsSinceEpoch,
    );
    return InsertMaterialResult(
      material: LearningMaterial(
        id: materialId,
        ownerId: _scope.ownerId,
        title: title,
        sourceFileName: sourceFileName,
        audioAssetId: assetId,
        audioSha256: asset.sha256,
        byteLength: asset.byteLength,
        status: MaterialStatus.localReady,
        createdAt: storedCreatedAt,
        downloadedAt: storedCreatedAt,
      ),
      wasDuplicate: false,
    );
  });

  /// Select a material which contains the union of known learning capabilities.
  /// Cloud manifests count even before their files have been cached locally.
  /// If historical duplicates have complementary capabilities, fail closed
  /// rather than select an incomplete alias or create yet another material.
  Future<QueryRow?> _findReusableAudio(StoredAudioAsset asset) async {
    final candidates = await _database
        .customSelect(
          '''
      SELECT m.id, m.title,
        (EXISTS (SELECT 1 FROM subtitle_tracks s WHERE s.owner_id=m.owner_id
          AND s.material_id=m.id AND lower(s.language_tag) LIKE 'en%')
         OR EXISTS (SELECT 1 FROM sync_v2_manifest_catalog v
           WHERE v.owner_id=m.owner_id AND v.scope='subtitles'
             AND substr(v.entity_id,1,length(m.id)+1)=m.id||':'
             AND lower(substr(v.entity_id,length(m.id)+2)) LIKE 'en%')) AS has_en,
        (EXISTS (SELECT 1 FROM subtitle_tracks s WHERE s.owner_id=m.owner_id
          AND s.material_id=m.id AND lower(s.language_tag) LIKE 'zh%')
         OR EXISTS (SELECT 1 FROM sync_v2_manifest_catalog v
           WHERE v.owner_id=m.owner_id AND v.scope='subtitles'
             AND substr(v.entity_id,1,length(m.id)+1)=m.id||':'
             AND lower(substr(v.entity_id,length(m.id)+2)) LIKE 'zh%')) AS has_zh,
        (EXISTS (SELECT 1 FROM learning_current l WHERE l.owner_id=m.owner_id
          AND l.material_id=m.id)
         OR EXISTS (SELECT 1 FROM sync_v2_manifest_catalog v
           WHERE v.owner_id=m.owner_id AND v.scope='learning'
             AND v.entity_id=m.id)) AS has_learning
      FROM materials m JOIN media_assets a
        ON a.owner_id=m.owner_id AND a.id=m.audio_asset_id
      LEFT JOIN cloud_material_catalog c
        ON c.owner_id=m.owner_id AND c.material_id=m.id
      WHERE m.owner_id=? AND a.sha256=? AND a.byte_length=? AND a.media_type=?
        AND (a.relative_path != '' OR c.sha256=a.sha256)
        AND NOT EXISTS (SELECT 1 FROM library_changes l
          WHERE l.owner_id=m.owner_id AND l.entity_id=m.id
            AND l.field='materialDeleted')
      ORDER BY m.created_at_ms DESC,m.id ASC
      ''',
          variables: [
            Variable.withString(_scope.ownerId),
            Variable.withString(asset.sha256),
            Variable.withInt(asset.byteLength),
            Variable.withString(asset.mediaType),
          ],
        )
        .get();
    if (candidates.isEmpty) return null;
    const capabilities = ['has_en', 'has_zh', 'has_learning'];
    final required = capabilities.where(
      (name) => candidates.any((row) => row.read<int>(name) != 0),
    );
    for (final row in candidates) {
      if (required.every((name) => row.read<int>(name) != 0)) return row;
    }
    throw StateError('duplicate_audio_requires_reconciliation');
  }

  @override
  Future<LearningMaterial> replaceAudioFromSource({
    required StoredAudioAsset asset,
    required String sourceKey,
    required String materialId,
    required String sourceFileName,
    required DateTime updatedAt,
  }) async => _database.transaction(() async {
    final existing = await _database
        .customSelect(
          '''SELECT m.title, m.created_at_ms FROM materials m
         WHERE m.owner_id = ? AND m.id = ?''',
          variables: [
            Variable.withString(_scope.ownerId),
            Variable.withString(materialId),
          ],
        )
        .getSingleOrNull();
    if (existing == null) throw StateError('Source material is missing.');
    // A changed folder file must not overwrite the audio for another
    // source which shares this material, or a centrally published BBC item.
    final shared = await _database
        .customSelect(
          '''SELECT
         (SELECT COUNT(DISTINCT source_key) FROM material_sources
           WHERE owner_id=? AND material_id=? AND source_key!=?) AS other_sources,
         (SELECT COUNT(*) FROM folder_source_entries
           WHERE owner_id=? AND material_id=? AND present=1) AS folder_sources''',
          variables: [
            Variable.withString(_scope.ownerId),
            Variable.withString(materialId),
            Variable.withString(sourceKey),
            Variable.withString(_scope.ownerId),
            Variable.withString(materialId),
          ],
        )
        .getSingle();
    final reusable = await _findReusableAudio(asset);
    if (RegExp(r'^bbc_[A-Za-z0-9_-]{11}$').hasMatch(materialId) ||
        shared.read<int>('other_sources') > 0 ||
        shared.read<int>('folder_sources') > 1 ||
        (reusable != null && reusable.read<String>('id') != materialId)) {
      final imported = await insertAudio(
        asset: asset,
        sourceKey: sourceKey,
        title: existing.read<String>('title'),
        sourceFileName: sourceFileName,
        materialId: const Uuid().v4(),
        createdAt: updatedAt,
      );
      return imported.material;
    }
    final at = DateTime.fromMillisecondsSinceEpoch(
      updatedAt.millisecondsSinceEpoch,
      isUtc: true,
    );
    final assetId = await _ensureAsset(asset, at);
    await _database.customStatement(
      '''UPDATE materials SET audio_asset_id = ?, source_file_name = ?,
         duration_ms = NULL, status = 'localReady'
         WHERE owner_id = ? AND id = ?''',
      [assetId, sourceFileName, _scope.ownerId, materialId],
    );
    await _database.customStatement(
      '''INSERT OR IGNORE INTO material_sources
         (owner_id, source_key, asset_id, material_id) VALUES (?, ?, ?, ?)''',
      [_scope.ownerId, sourceKey, assetId, materialId],
    );
    final payload = SqliteSyncOutbox.canonicalMaterialPayload(
      materialId: materialId,
      title: existing.read<String>('title'),
      sourceFileName: sourceFileName,
      assetId: assetId,
      sha256: asset.sha256,
      byteLength: asset.byteLength,
      mediaType: asset.mediaType,
    );
    await _database.customStatement(
      '''DELETE FROM sync_outbox WHERE owner_id = ? AND entity_type = 'material'
         AND entity_id = ? AND state IN ('queued', 'waitingForAuth', 'needsAttention')
         AND attempts = 0''',
      [_scope.ownerId, materialId],
    );
    await SqliteSyncOutbox.enqueueMaterialInTransaction(
      db: _database,
      ownerId: _scope.ownerId,
      materialId: materialId,
      payloadJson: payload,
      nowMs: at.millisecondsSinceEpoch,
    );
    return LearningMaterial(
      id: materialId,
      ownerId: _scope.ownerId,
      title: existing.read<String>('title'),
      sourceFileName: sourceFileName,
      audioAssetId: assetId,
      audioSha256: asset.sha256,
      byteLength: asset.byteLength,
      status: MaterialStatus.localReady,
      createdAt: DateTime.fromMillisecondsSinceEpoch(
        existing.read<int>('created_at_ms'),
        isUtc: true,
      ),
    );
  });

  Future<String> _ensureAsset(
    StoredAudioAsset asset,
    DateTime createdAt, {
    bool requireMatchingMetadata = false,
  }) async {
    final assets = await _database
        .customSelect(
          '''SELECT id, byte_length, media_type, relative_path FROM media_assets
             WHERE owner_id = ? AND sha256 = ?''',
          variables: [
            Variable.withString(_scope.ownerId),
            Variable.withString(asset.sha256),
          ],
        )
        .get();
    if (assets.isNotEmpty) {
      final existing = assets.single;
      final id = existing.read<String>('id');
      final path = existing.read<String>('relative_path');
      if (requireMatchingMetadata &&
          (existing.read<int>('byte_length') != asset.byteLength ||
              existing.read<String>('media_type') != asset.mediaType ||
              (path.isNotEmpty &&
                  asset.relativePath.isNotEmpty &&
                  path != asset.relativePath))) {
        throw StateError('Downloaded asset conflicts with local media.');
      }
      if (path.isEmpty && asset.relativePath.isNotEmpty) {
        await _database.customStatement(
          'UPDATE media_assets SET relative_path = ? WHERE owner_id = ? AND id = ?',
          [asset.relativePath, _scope.ownerId, id],
        );
      }
      return id;
    }
    await _database.customStatement(
      '''
        INSERT INTO media_assets
          (owner_id, id, sha256, byte_length, media_type, relative_path, created_at_ms)
        VALUES (?, ?, ?, ?, ?, ?, ?)
        ''',
      [
        _scope.ownerId,
        asset.id,
        asset.sha256,
        asset.byteLength,
        asset.mediaType,
        asset.relativePath,
        createdAt.millisecondsSinceEpoch,
      ],
    );
    return asset.id;
  }

  @override
  Future<LearningMaterial> cacheCloudAudio({
    required String materialId,
    required StoredAudioAsset asset,
    required String title,
    required DateTime cachedAt,
  }) => _database.transaction(() async {
    final existing = await _database
        .customSelect(
          '''
      SELECT m.id, m.owner_id, m.title, m.audio_asset_id, m.created_at_ms,
             m.source_file_name,
             m.duration_ms, m.downloaded_at_ms,
             COALESCE(ms.state, m.status) AS status,
             a.sha256, a.byte_length, a.media_type, a.relative_path
      FROM materials m JOIN media_assets a
        ON a.owner_id = m.owner_id AND a.id = m.audio_asset_id
      LEFT JOIN material_sync_state ms
        ON ms.owner_id = m.owner_id AND ms.material_id = m.id
      WHERE m.owner_id = ? AND m.id = ?
      ''',
          variables: [
            Variable.withString(_scope.ownerId),
            Variable.withString(materialId),
          ],
        )
        .getSingleOrNull();
    if (existing != null) {
      if (existing.read<String>('sha256') == asset.sha256) {
        await _ensureAsset(asset, cachedAt, requireMatchingMetadata: true);
        if (existing.read<String>('relative_path').isEmpty) {
          await _database.customStatement(
            'UPDATE materials SET downloaded_at_ms = ? '
            'WHERE owner_id = ? AND id = ? AND downloaded_at_ms IS NULL',
            [cachedAt.millisecondsSinceEpoch, _scope.ownerId, materialId],
          );
          final cached = await _database
              .customSelect(
                '''SELECT m.id, m.owner_id, m.title, m.audio_asset_id,
                      m.source_file_name,
                      m.created_at_ms, m.duration_ms, m.downloaded_at_ms,
                      COALESCE(ms.state, m.status) AS status,
                      a.sha256, a.byte_length
               FROM materials m JOIN media_assets a
                 ON a.owner_id = m.owner_id AND a.id = m.audio_asset_id
               LEFT JOIN material_sync_state ms
                 ON ms.owner_id = m.owner_id AND ms.material_id = m.id
               WHERE m.owner_id = ? AND m.id = ?''',
                variables: [
                  Variable.withString(_scope.ownerId),
                  Variable.withString(materialId),
                ],
              )
              .getSingle();
          return _materialFromRow(cached);
        }
        return _materialFromRow(existing);
      }
      final pending = await _database
          .customSelect(
            '''SELECT 1 FROM sync_outbox WHERE owner_id = ? AND entity_id = ?
           AND entity_type = 'material' AND state != 'completed' LIMIT 1''',
            variables: [
              Variable.withString(_scope.ownerId),
              Variable.withString(materialId),
            ],
          )
          .getSingleOrNull();
      if (existing.read<String>('status') != 'cloudReady' || pending != null) {
        throw StateError('Downloaded material conflicts with local media.');
      }
      final replacementId = await _ensureAsset(
        asset,
        cachedAt,
        requireMatchingMetadata: true,
      );
      await _database.customStatement(
        '''UPDATE materials SET audio_asset_id = ?, duration_ms = NULL,
           downloaded_at_ms = ?
           WHERE owner_id = ? AND id = ?''',
        [
          replacementId,
          cachedAt.millisecondsSinceEpoch,
          _scope.ownerId,
          materialId,
        ],
      );
      return LearningMaterial(
        id: materialId,
        ownerId: _scope.ownerId,
        title: existing.read<String>('title'),
        sourceFileName: existing.readNullable<String>('source_file_name'),
        audioAssetId: replacementId,
        audioSha256: asset.sha256,
        byteLength: asset.byteLength,
        status: MaterialStatus.cloudReady,
        createdAt: DateTime.fromMillisecondsSinceEpoch(
          existing.read<int>('created_at_ms'),
          isUtc: true,
        ),
        downloadedAt: cachedAt,
      );
    }

    final assetId = await _ensureAsset(
      asset,
      cachedAt,
      requireMatchingMetadata: true,
    );
    await _database.customStatement(
      '''
      INSERT INTO materials
        (owner_id, id, audio_asset_id, title, status, created_at_ms,
         downloaded_at_ms)
      VALUES (?, ?, ?, ?, 'localReady', ?, ?)
      ''',
      [
        _scope.ownerId,
        materialId,
        assetId,
        title,
        cachedAt.millisecondsSinceEpoch,
        cachedAt.millisecondsSinceEpoch,
      ],
    );
    await _database.customStatement(
      '''
      INSERT INTO material_sync_state (owner_id, material_id, state, last_synced_at_ms)
      VALUES (?, ?, 'cloudReady', ?)
      ''',
      [_scope.ownerId, materialId, cachedAt.millisecondsSinceEpoch],
    );
    return LearningMaterial(
      id: materialId,
      ownerId: _scope.ownerId,
      title: title,
      audioAssetId: assetId,
      audioSha256: asset.sha256,
      byteLength: asset.byteLength,
      status: MaterialStatus.cloudReady,
      createdAt: cachedAt,
      downloadedAt: cachedAt,
    );
  });

  @override
  Future<SubtitleTrack> saveSubtitleTrack(
    SubtitleTrack track, {
    required bool manual,
  }) => _subtitles.saveSubtitleTrack(
    track,
    manual: manual,
    queueForPublication: true,
  );

  @override
  Future<List<SubtitleTrack>> saveSubtitleTracks(
    List<SubtitleTrack> tracks, {
    required bool manual,
  }) => _database.transaction(
    () async => [
      for (final track in tracks)
        await saveSubtitleTrack(track, manual: manual),
    ],
  );

  @override
  Future<SubtitleTrack> saveDownloadedSubtitleTrack(SubtitleTrack track) =>
      _subtitles.replaceDownloadedTrack(track);

  @override
  Future<List<SubtitleTrack>> listSubtitleTracks(String materialId) =>
      _subtitles.listSubtitleTracks(materialId);

  LearningMaterial _materialFromRow(QueryRow row) => LearningMaterial(
    id: row.read<String>('id'),
    ownerId: row.read<String>('owner_id'),
    title: row.read<String>('title'),
    sourceFileName: row.readNullable<String>('source_file_name'),
    audioAssetId: row.read<String>('audio_asset_id'),
    status: MaterialStatus.values.byName(row.read<String>('status')),
    createdAt: DateTime.fromMillisecondsSinceEpoch(
      row.read<int>('created_at_ms'),
      isUtc: true,
    ),
    downloadedAt: _dateFromNullableMs(
      row.readNullable<int>('downloaded_at_ms'),
    ),
    durationMs: row.readNullable<int>('duration_ms'),
    audioSha256: row.readNullable<String>('sha256'),
    byteLength: row.read<int>('byte_length'),
  );
}

DateTime? _dateFromNullableMs(int? value) => value == null
    ? null
    : DateTime.fromMillisecondsSinceEpoch(value, isUtc: true);
