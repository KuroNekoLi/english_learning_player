import 'dart:convert';

import 'package:drift/drift.dart';

import '../../../core/db/account_scope.dart';
import '../../../core/db/local_database.dart';
import '../../../core/sync/sqlite_sync_outbox.dart';
import '../../../core/sync/sync_contracts.dart';
import '../material_repository.dart';
import 'sqlite_folder_source_store.dart';
import 'sqlite_library_changes.dart';
import 'sqlite_subtitle_track_store.dart';
import '../../subtitles/domain/subtitle_models.dart';
import '../../subtitles/data/sqlite_standalone_subtitle_file_store.dart';
import '../../subtitles/domain/standalone_subtitle_file.dart';
import '../../subtitles/standalone_subtitle_file_repository.dart';

final class SqliteMaterialRepository
    implements
        MaterialRepository,
        FolderReconciliationRepository,
        CloudMaterialCacheRepository,
        CloudSubtitleCacheRepository,
        StandaloneSubtitleFileRepository,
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
  SqliteStandaloneSubtitleFileStore get _standaloneSubtitles =>
      SqliteStandaloneSubtitleFileStore(_scope, _database);

  @override
  Future<StandaloneSubtitleFile?> getStandaloneSubtitleFile(String id) =>
      _standaloneSubtitles.getStandaloneSubtitleFile(id);

  @override
  Future<List<StandaloneSubtitleFile>> listStandaloneSubtitleFiles() =>
      _standaloneSubtitles.listStandaloneSubtitleFiles();

  @override
  Future<StandaloneSubtitleFile> importFolderSubtitle({
    required String bindingId,
    required String relativePath,
    required List<int> bytes,
    required String sha256,
    required int nowMs,
  }) => _standaloneSubtitles.importFolderSubtitle(
    bindingId: bindingId,
    relativePath: relativePath,
    bytes: bytes,
    sha256: sha256,
    nowMs: nowMs,
  );

  @override
  Future<void> saveDownloadedStandaloneSubtitle(StandaloneSubtitleFile file) =>
      _standaloneSubtitles.saveDownloadedStandaloneSubtitle(file);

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
      _database.transaction(() async {
        final now = DateTime.now().toUtc();
        await _database.customStatement(
          'DELETE FROM cloud_material_catalog WHERE owner_id = ?',
          [_scope.ownerId],
        );
        for (final item in catalog) {
          final assetId = await _ensureAsset(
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
              (owner_id, id, audio_asset_id, title, status, created_at_ms)
            VALUES (?, ?, ?, ?, 'localReady', ?)
            ON CONFLICT(owner_id, id) DO UPDATE SET
              audio_asset_id = excluded.audio_asset_id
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
              (owner_id, material_id, sha256, payload_json)
            VALUES (?, ?, ?, ?)
            ''',
            [
              _scope.ownerId,
              item.materialId,
              item.sha256,
              jsonEncode(item.toFirestoreDocument(_scope.cloudUid)),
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
            previous.storagePath == item.storagePath) {
          return false;
        }
        final now = DateTime.now().toUtc();
        final assetId = await _ensureAsset(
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
            (owner_id, id, audio_asset_id, title, status, created_at_ms)
          VALUES (?, ?, ?, ?, 'localReady', ?)
          ON CONFLICT(owner_id, id) DO UPDATE SET
            audio_asset_id = excluded.audio_asset_id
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
            (owner_id, material_id, sha256, payload_json)
          VALUES (?, ?, ?, ?)
          ON CONFLICT(owner_id, material_id) DO UPDATE SET
            sha256 = excluded.sha256, payload_json = excluded.payload_json
          ''',
          [
            _scope.ownerId,
            item.materialId,
            item.sha256,
            jsonEncode(item.toFirestoreDocument(_scope.cloudUid)),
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
  Future<bool> removeCloudMaterialDelta(String materialId) =>
      _database.transaction(() async {
        final previous = await readCloudMaterial(materialId);
        if (previous == null) return false;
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
      SELECT catalog.payload_json FROM offline_download_requests AS request
      JOIN cloud_material_catalog AS catalog USING (owner_id, material_id, sha256)
      WHERE request.owner_id = ?
      ''',
          variables: [Variable.withString(_scope.ownerId)],
        )
        .get();
    return rows.map(_decodeCloudMaterial).toList(growable: false);
  }

  Future<CloudMaterialMetadata?> readCloudMaterial(String materialId) async {
    final row = await _database
        .customSelect(
          '''SELECT payload_json FROM cloud_material_catalog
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
      );

  @override
  Future<List<LearningMaterial>> listMaterials() =>
      _database.transaction(() async {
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
             json_extract(c.payload_json, '\$.title') AS cloud_title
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
      SELECT m.id, m.owner_id, m.title, m.audio_asset_id, m.status,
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
        (owner_id, id, audio_asset_id, title, status, created_at_ms,
         downloaded_at_ms)
      VALUES (?, ?, ?, ?, 'localReady', ?, ?)
      ''',
      [
        _scope.ownerId,
        materialId,
        assetId,
        title,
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
