import 'dart:convert';

import 'package:crypto/crypto.dart';
import 'package:drift/drift.dart';

import '../../../core/account/account_scope.dart';
import '../../../core/db/local_database.dart';
import '../../../core/sync/sync_contracts.dart';
import '../../sync/domain/account_snapshot.dart';
import '../../sync/domain/sync_v3.dart';
import '../domain/material_repository.dart';
import 'sqlite_cloud_catalog_store.dart';

/// Focused transactional applier for Sync V3 catalog baselines and events.
final class SqliteSyncV3CatalogApplier {
  const SqliteSyncV3CatalogApplier(
    this._scope,
    this._database, {
    required this.ensureAsset,
    required this.catalog,
  });

  final AccountScope _scope;
  final LocalDatabase _database;
  final Future<String> Function(
    StoredAudioAsset asset,
    DateTime createdAt, {
    bool requireMatchingMetadata,
  }) ensureAsset;
  final SqliteCloudCatalogStore catalog;

  Future<void> applyAccountSnapshot({
    required String projectId,
    required AccountSnapshot snapshot,
    required int initializedAtMs,
    bool recordV2Cursor = true,
    String catalogScope = 'private',
  }) => _database.transaction(() async {
    if (projectId.isEmpty || initializedAtMs <= 0) {
      throw ArgumentError('Invalid snapshot scope or timestamp.');
    }
    final now = DateTime.fromMillisecondsSinceEpoch(
      initializedAtMs,
      isUtc: true,
    );
    final catalog = snapshot.materials
        .map((m) => _snapshotMaterial(m, catalogScope: catalogScope))
        .toList();
    await _database.customStatement(
      'DELETE FROM cloud_material_catalog WHERE owner_id = ? AND catalog_scope = ?',
      [_scope.ownerId, catalogScope],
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
          initializedAtMs,
        ],
      );
      await _database.customStatement(
        '''
        INSERT INTO material_sync_state
          (owner_id, material_id, state, last_synced_at_ms)
        VALUES (?, ?, 'cloudReady', ?)
        ON CONFLICT(owner_id, material_id) DO NOTHING
        ''',
        [_scope.ownerId, item.materialId, initializedAtMs],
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
          catalogScope,
        ],
      );
    }

    await _database.customStatement(
      'DELETE FROM sync_v2_manifest_catalog WHERE owner_id = ? AND catalog_scope = ?',
      [_scope.ownerId, catalogScope],
    );
    await _database.customStatement(
      'DELETE FROM sync_v2_tombstones WHERE owner_id = ? AND catalog_scope = ?',
      [_scope.ownerId, catalogScope],
    );
    await _database.customStatement(
      'DELETE FROM library_changes WHERE owner_id = ? AND catalog_scope = ? AND pending = 0',
      [_scope.ownerId, catalogScope],
    );
    for (final folder in snapshot.folders) {
      final fields = folder['libraryFields'];
      if (fields is Map<String, Object?>) {
        await _mergeSnapshotLibraryField(
          field: 'folderName',
          id: folder['id'] as String,
          value: folder['name'] as String,
          version: fields['folderName'],
          catalogScope: catalogScope,
        );
        await _mergeSnapshotLibraryField(
          field: 'folderParent',
          id: folder['id'] as String,
          value: (folder['parentId'] as String?) ?? '',
          version: fields['folderParent'],
          catalogScope: catalogScope,
        );
      }
    }
    for (final material in snapshot.materials) {
      final id = material['id'] as String;
      final fields = material['libraryFields'];
      if (fields is Map<String, Object?>) {
        await _mergeSnapshotLibraryField(
          field: 'materialTitle',
          id: id,
          value: material['displayName'] as String,
          version: fields['materialTitle'],
          catalogScope: catalogScope,
        );
        await _mergeSnapshotLibraryField(
          field: 'materialFolders',
          id: id,
          value: jsonEncode(material['folderIds']),
          version: fields['materialFolders'],
          catalogScope: catalogScope,
        );
      }
      for (final track in material['subtitleTracks'] as List) {
        final language = (track as Map<String, Object?>)['languageTag'];
        await _insertSnapshotManifest(
          'subtitles',
          '$id:$language',
          track,
          catalogScope: catalogScope,
        );
      }
      final learning = material['learningManifest'];
      if (learning is Map<String, Object?>) {
        await _insertSnapshotManifest(
          'learning',
          id,
          learning,
          catalogScope: catalogScope,
        );
      }
    }
    for (final item in snapshot.standaloneSubtitles) {
      await _insertSnapshotManifest(
        'standaloneSubtitles',
        item['id'] as String,
        item,
        catalogScope: catalogScope,
      );
    }
    for (final tombstone in snapshot.tombstones) {
      await _database.customStatement(
        '''
        INSERT INTO sync_v2_tombstones (owner_id, catalog_scope, scope, entity_id, revision)
        VALUES (?, ?, ?, ?, ?)
        ON CONFLICT(owner_id, catalog_scope, scope, entity_id) DO UPDATE SET
          revision = excluded.revision
        ''',
        [
          _scope.ownerId,
          catalogScope,
          tombstone['scope'],
          tombstone['id'],
          tombstone['revision'],
        ],
      );
    }
    if (recordV2Cursor) {
      await _database.customStatement(
        '''
      INSERT INTO sync_v2_account_state
        (project_id, local_uid, cloud_owner_uid, epoch, catalog_revision,
         progress_revision, word_bank_revision, initialized_at_ms)
      VALUES (?, ?, ?, ?, ?, 0, 0, ?)
      ON CONFLICT(project_id, local_uid, cloud_owner_uid) DO UPDATE SET
        epoch = excluded.epoch,
        catalog_revision = excluded.catalog_revision,
        progress_revision = 0,
        initialized_at_ms = excluded.initialized_at_ms
      ''',
        [
          projectId,
          _scope.ownerId,
          _scope.cloudUid,
          snapshot.epoch,
          snapshot.highWater,
          initializedAtMs,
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

  Future<void> applyV3CatalogBaseline({
    required String projectId,
    required AccountSnapshot snapshot,
    required int nowMs,
    String catalogScope = 'private',
  }) => _database.transaction(() async {
    await applyAccountSnapshot(
      projectId: projectId,
      snapshot: snapshot,
      initializedAtMs: nowMs,
      recordV2Cursor: false,
      catalogScope: catalogScope,
    );
    for (final folder in snapshot.folders) {
      await _clearV3Deletion(
        'folders',
        folder['id'] as String,
        catalogScope: catalogScope,
      );
    }
    for (final material in snapshot.materials) {
      await _clearV3Deletion(
        'materials',
        material['id'] as String,
        catalogScope: catalogScope,
      );
    }
    for (final t in snapshot.tombstones) {
      final scope = t['scope'] as String, id = t['id'] as String;
      if (scope == 'materials' || scope == 'folders') {
        await _markV3Deletion(scope, id, catalogScope: catalogScope);
      }
    }
  });

  Future<void> _clearV3Deletion(
    String scope,
    String id, {
    String catalogScope = 'private',
  }) => _database.customStatement(
    'DELETE FROM library_changes WHERE owner_id=? AND catalog_scope=? AND field=? AND entity_id=? AND pending=0',
    [
      _scope.ownerId,
      catalogScope,
      scope == 'folders' ? 'folderDeleted' : 'materialDeleted',
      id,
    ],
  );

  Future<void> _markV3Deletion(
    String scope,
    String id, {
    String catalogScope = 'private',
  }) => _database.customStatement(
    '''
    INSERT INTO library_changes(owner_id,catalog_scope,field,entity_id,value,revision,op_id,pending)
    VALUES(?,?,?,?,'1',1,'00000000-0000-0000-0000-000000000000',0)
    ON CONFLICT(owner_id,catalog_scope,field,entity_id) DO NOTHING
  ''',
    [
      _scope.ownerId,
      catalogScope,
      scope == 'folders' ? 'folderDeleted' : 'materialDeleted',
      id,
    ],
  );

  /// Apply complete projected entity, keeping pending local edits and media.
  Future<void> applyV3CatalogEvent(
    SyncV3Event event,
  ) => _database.transaction(() async {
    if (!event.domain.isCatalog) {
      invalidV3();
    }
    final catalogScope = event.domain.catalogScope;
    final scope = event.scope, id = event.id, record = event.payload['record'];
    if (!const [
          'materials',
          'folders',
          'standaloneSubtitles',
        ].contains(scope) ||
        !v3Id.hasMatch(id) ||
        event.payload['scope'] != scope ||
        event.payload['id'] != id) {
      invalidV3();
    }
    final removed = event.operation == 'delete';
    if (!removed) {
      if (event.operation != 'upsert' ||
          record is! Map<String, Object?> ||
          record['id'] != id) {
        invalidV3();
      }
      AccountSnapshot.fromDocument({
        'schemaVersion': 1,
        'epoch': event.generation,
        'revision': event.sequence,
        'highWater': event.sequence,
        for (final kind in ['materials', 'folders', 'standaloneSubtitles'])
          kind: kind == scope ? [record] : [],
        'tombstones': [],
      }, allowPartialHierarchy: true);
    } else if (record != null) {
      invalidV3();
    }
    if (scope == 'materials') {
      await _database.customStatement(
        '''
        DELETE FROM sync_v2_manifest_catalog WHERE owner_id=? AND catalog_scope=? AND
        ((scope='subtitles' AND substr(entity_id,1,length(?)+1)=?||':') OR
         (scope='learning' AND entity_id=?))
      ''',
        [_scope.ownerId, catalogScope, id, id, id],
      );
      if (removed) {
        await catalog.removeCloudMaterialDelta(id, catalogScope: catalogScope);
        await _markV3Deletion(scope, id, catalogScope: catalogScope);
      } else {
        final item = record as Map<String, Object?>;
        await catalog.upsertCloudMaterialDelta(
          _snapshotMaterial(item, catalogScope: catalogScope),
        );
        await _clearV3Deletion(scope, id, catalogScope: catalogScope);
        final fields = item['libraryFields'] as Map<String, Object?>? ?? {};
        await _mergeSnapshotLibraryField(
          field: 'materialTitle',
          id: id,
          value: item['displayName'] as String,
          version: fields['materialTitle'],
          catalogScope: catalogScope,
        );
        await _mergeSnapshotLibraryField(
          field: 'materialFolders',
          id: id,
          value: jsonEncode(item['folderIds']),
          version: fields['materialFolders'],
          catalogScope: catalogScope,
        );
        for (final raw in item['subtitleTracks'] as List) {
          final track = raw as Map<String, Object?>;
          await _insertSnapshotManifest(
            'subtitles',
            '$id:${track['languageTag']}',
            track,
            catalogScope: catalogScope,
          );
        }
        if (item['learningManifest'] case final Map<String, Object?> learning) {
          await _insertSnapshotManifest(
            'learning',
            id,
            learning,
            catalogScope: catalogScope,
          );
        }
      }
    } else if (scope == 'folders') {
      if (removed) {
        await _markV3Deletion(scope, id, catalogScope: catalogScope);
      } else {
        final item = record as Map<String, Object?>,
            fields = item['libraryFields'] as Map<String, Object?>? ?? {};
        await _clearV3Deletion(scope, id, catalogScope: catalogScope);
        await _mergeSnapshotLibraryField(
          field: 'folderName',
          id: id,
          value: item['name'] as String,
          version: fields['folderName'],
          catalogScope: catalogScope,
        );
        await _mergeSnapshotLibraryField(
          field: 'folderParent',
          id: id,
          value: item['parentId'] as String? ?? '',
          version: fields['folderParent'],
          catalogScope: catalogScope,
        );
      }
    } else {
      await _database.customStatement(
        "DELETE FROM sync_v2_manifest_catalog WHERE owner_id=? AND catalog_scope=? AND scope='standaloneSubtitles' AND entity_id=?",
        [_scope.ownerId, catalogScope, id],
      );
      if (!removed) {
        await _insertSnapshotManifest(
          scope,
          id,
          record as Map<String, Object?>,
          catalogScope: catalogScope,
        );
      }
    }
    if (removed) {
      await _database.customStatement(
        '''
        INSERT INTO sync_v2_tombstones(owner_id,catalog_scope,scope,entity_id,revision) VALUES(?,?,?,?,?)
        ON CONFLICT(owner_id,catalog_scope,scope,entity_id) DO UPDATE SET revision=excluded.revision
      ''',
        [_scope.ownerId, catalogScope, scope, id, event.sequence],
      );
    } else {
      await _database.customStatement(
        'DELETE FROM sync_v2_tombstones WHERE owner_id=? AND catalog_scope=? AND scope=? AND entity_id=?',
        [_scope.ownerId, catalogScope, scope, id],
      );
    }
  });


  CloudMaterialMetadata _snapshotMaterial(
    Map<String, Object?> record, {
    String catalogScope = 'private',
  }) {
    final id = record['id'];
    final title = record['displayName'];
    final assetId = record['assetId'];
    final hash = record['sha256'];
    final byteLength = record['byteLength'];
    final mediaType = record['mediaType'];
    if (id is! String ||
        title is! String ||
        assetId is! String ||
        hash is! String ||
        byteLength is! int ||
        mediaType is! String) {
      throw const SyncFailure(
        SyncFailureKind.invalidData,
        'invalid_account_snapshot',
      );
    }
    final rawPath = record['storagePath'];
    final defaultPath = catalogScope == 'platform'
        ? 'platform/assets/$assetId/$hash'
        : 'users/${_scope.cloudUid}/assets/$assetId/$hash';
    final path = rawPath is String && rawPath.isNotEmpty
        ? rawPath
        : defaultPath;
    if (catalogScope == 'platform' &&
        !CloudMaterialMetadata.isValidPlatformStoragePath(
          path,
          assetId,
          hash,
        )) {
      throw const SyncFailure(
        SyncFailureKind.invalidData,
        'invalid_account_snapshot',
      );
    }
    final projectionHash = sha256
        .convert(utf8.encode(jsonEncode(record)))
        .toString();
    return CloudMaterialMetadata(
      materialId: id,
      title: title,
      sourceFileName: record['sourceFileName'] as String?,
      publishedAt: DateTime.tryParse(
        record['publishedAt'] is String ? record['publishedAt'] as String : '',
      )?.toUtc(),
      publishedAtPrecision: record['publishedAtPrecision'] as String?,
      sourceChannelId: record['sourceChannelId'] as String?,
      sourceChannelName: record['sourceChannelName'] as String?,
      assetId: assetId,
      sha256: hash,
      byteLength: byteLength,
      mediaType: mediaType,
      storagePath: path,
      catalogScope: catalogScope,
      opId: 'snapshot-${record['revision'] ?? 0}',
      payloadHash: projectionHash,
    );
  }

  Future<void> _insertSnapshotManifest(
    String scope,
    String id,
    Map<String, Object?> payload, {
    String catalogScope = 'private',
  }) => _database.customStatement(
    '''
    INSERT INTO sync_v2_manifest_catalog (owner_id, catalog_scope, scope, entity_id, payload_json)
    VALUES (?, ?, ?, ?, ?)
    ON CONFLICT(owner_id, catalog_scope, scope, entity_id) DO UPDATE SET
      payload_json = excluded.payload_json
    ''',
    [_scope.ownerId, catalogScope, scope, id, jsonEncode(payload)],
  );

  Future<void> _mergeSnapshotLibraryField({
    required String field,
    required String id,
    required String value,
    required Object? version,
    String catalogScope = 'private',
  }) async {
    if (version is! Map<String, Object?> ||
        version['revision'] is! int ||
        version['opId'] is! String) {
      return;
    }
    final revision = version['revision'] as int;
    final opId = version['opId'] as String;
    if (revision <= 0 || opId.isEmpty) return;
    final current = await _database
        .customSelect(
          '''
      SELECT revision, op_id, pending FROM library_changes
      WHERE owner_id = ? AND catalog_scope = ? AND field = ? AND entity_id = ?
      ''',
          variables: [
            Variable.withString(_scope.ownerId),
            Variable.withString(catalogScope),
            Variable.withString(field),
            Variable.withString(id),
          ],
        )
        .getSingleOrNull();
    if (current != null) {
      if (current.read<int>('pending') == 1) return;
      final localRevision = current.read<int>('revision');
      final localOpId = current.read<String>('op_id');
      if (localRevision > revision ||
          (localRevision == revision && localOpId.compareTo(opId) >= 0)) {
        return;
      }
    }
    await _database.customStatement(
      '''
      INSERT INTO library_changes (owner_id, catalog_scope, field, entity_id, value, revision, op_id, pending)
      VALUES (?, ?, ?, ?, ?, ?, ?, 0)
      ON CONFLICT(owner_id, catalog_scope, field, entity_id) DO UPDATE SET
        value = excluded.value, revision = excluded.revision,
        op_id = excluded.op_id, pending = 0
      ''',
      [_scope.ownerId, catalogScope, field, id, value, revision, opId],
    );
  }

  /// Register an opened shared lesson for local bookmarks and playback history.
}
