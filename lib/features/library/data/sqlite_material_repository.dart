import 'dart:convert';

import 'package:crypto/crypto.dart';
import 'package:drift/drift.dart';
import 'package:uuid/uuid.dart';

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
import '../../sync/domain/account_snapshot.dart';
import '../../sync/domain/sync_v2_catalog_event.dart';
import '../../sync/domain/sync_v3.dart';
import '../../subtitles/standalone_subtitle_file_repository.dart';

final class SqliteMaterialRepository
    implements
        MaterialRepository,
        SourceMaterialReplacementRepository,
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
  Future<StandaloneSubtitleFile?> promoteLocalSourceVersion(
    String id, {
    required int minimumRevision,
    required int updatedAtMs,
  }) => _standaloneSubtitles.promoteLocalSourceVersion(
    id,
    minimumRevision: minimumRevision,
    updatedAtMs: updatedAtMs,
  );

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
        await removeCloudMaterialDelta(id, catalogScope: catalogScope);
        await _markV3Deletion(scope, id, catalogScope: catalogScope);
      } else {
        final item = record as Map<String, Object?>;
        await upsertCloudMaterialDelta(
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

  /// Applies one direct payload event and advances the catalog high-water in
  /// the same SQLite transaction. A replay of an already committed sequence
  /// is harmless; gaps and epoch changes require a fresh snapshot.
  Future<CloudMaterialMetadata?> applySyncV2CatalogEvent({
    required String projectId,
    required SyncV2CatalogEvent event,
    required int nowMs,
  }) => _database.transaction(() async {
    final state = await _database
        .customSelect(
          '''
      SELECT epoch, catalog_revision FROM sync_v2_account_state
      WHERE project_id = ? AND local_uid = ? AND cloud_owner_uid = ?
      ''',
          variables: [
            Variable.withString(projectId),
            Variable.withString(_scope.ownerId),
            Variable.withString(_scope.cloudUid),
          ],
        )
        .getSingleOrNull();
    if (state == null) throw StateError('Account snapshot is not initialized.');
    final epoch = state.read<int>('epoch');
    final revision = state.read<int>('catalog_revision');
    if (event.epoch != epoch) {
      throw const SyncFailure(
        SyncFailureKind.transient,
        'sync_v2_epoch_changed',
      );
    }
    if (event.sequence <= revision) return null;
    if (event.sequence != revision + 1) {
      throw const SyncFailure(
        SyncFailureKind.transient,
        'sync_v2_sequence_gap',
      );
    }
    final scope = event.scope;
    final operation = event.operation;
    final entity = event.payload['entity'];
    CloudMaterialMetadata? changed;
    switch (scope) {
      case 'materials':
        if (operation == 'delete') {
          await _database.customStatement(
            'DELETE FROM cloud_material_catalog WHERE owner_id = ? AND material_id = ?',
            [_scope.ownerId, event.entityId],
          );
          await _database.customStatement(
            'DELETE FROM offline_download_requests WHERE owner_id = ? AND material_id = ?',
            [_scope.ownerId, event.entityId],
          );
        } else {
          if (entity is! Map<String, Object?>) _invalidV2Payload();
          final item = CloudMaterialMetadata.fromDocument(
            _scope.cloudUid,
            entity,
          );
          final assetId = await _ensureAsset(
            StoredAudioAsset(
              id: item.assetId,
              sha256: item.sha256,
              byteLength: item.byteLength,
              mediaType: item.mediaType,
              relativePath: '',
            ),
            DateTime.fromMillisecondsSinceEpoch(nowMs, isUtc: true),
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
              SELECT 1 FROM media_assets AS a WHERE a.owner_id = materials.owner_id
                AND a.id = materials.audio_asset_id AND a.relative_path = ''
            )
            ''',
            [
              _scope.ownerId,
              item.materialId,
              assetId,
              item.title,
              item.sourceFileName,
              nowMs,
            ],
          );
          await _database.customStatement(
            '''
            INSERT INTO cloud_material_catalog (owner_id, material_id, sha256, payload_json)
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
            INSERT INTO material_sync_state
              (owner_id, material_id, state, last_synced_at_ms)
            VALUES (?, ?, 'cloudReady', ?)
            ON CONFLICT(owner_id, material_id) DO NOTHING
            ''',
            [_scope.ownerId, item.materialId, nowMs],
          );
          changed = item;
        }
      case 'library':
        if (entity is! Map<String, Object?>) _invalidV2Payload();
        final field = entity['field'];
        final id = entity['entityId'];
        final value = entity['value'];
        final fieldRevision = entity['revision'];
        final opId = entity['opId'];
        if (field is! String ||
            id is! String ||
            value is! String ||
            fieldRevision is! int ||
            opId is! String ||
            !const {
              'folderName',
              'folderParent',
              'folderDeleted',
              'materialTitle',
              'materialFolders',
              'materialDeleted',
            }.contains(field) ||
            // Historical projector events used the library change document
            // key (field_entityId); current events use the entity ID.
            (event.entityId != id && event.entityId != '${field}_$id') ||
            (entity.containsKey('ownerId') &&
                entity['ownerId'] != _scope.cloudUid)) {
          _invalidV2Payload();
        }
        await _mergeSnapshotLibraryField(
          field: field,
          id: id,
          value: value,
          version: {'revision': fieldRevision, 'opId': opId},
        );
        // LibraryChange tombstones are journaled as field upserts whose value
        // represents the deletion marker; only entity-scoped delete events use
        // operation == 'delete'. Support both wire forms.
        if (field == 'materialDeleted' &&
            (operation == 'delete' || value == '1' || value == 'true')) {
          await _database.customStatement(
            'DELETE FROM cloud_material_catalog WHERE owner_id = ? AND material_id = ?',
            [_scope.ownerId, id],
          );
        }
      case 'subtitles':
      case 'learning':
      case 'standaloneSubtitles':
        final id = scope == 'learning' && entity is Map<String, Object?>
            ? (entity['materialId'] as String?) ?? event.entityId
            : event.entityId;
        if (operation == 'delete') {
          await _database.customStatement(
            'DELETE FROM sync_v2_manifest_catalog WHERE owner_id = ? AND scope = ? AND entity_id = ?',
            [_scope.ownerId, scope, id],
          );
        } else {
          if (entity is! Map<String, Object?>) _invalidV2Payload();
          await _database.customStatement(
            '''
            INSERT INTO sync_v2_manifest_catalog (owner_id, catalog_scope, scope, entity_id, payload_json)
            VALUES (?, 'private', ?, ?, ?)
            ON CONFLICT(owner_id, catalog_scope, scope, entity_id) DO UPDATE SET payload_json = excluded.payload_json
            ''',
            [_scope.ownerId, scope, id, jsonEncode(entity)],
          );
        }
      default:
        _invalidV2Payload();
    }
    if (operation == 'delete') {
      await _database.customStatement(
        '''
        INSERT INTO sync_v2_tombstones (owner_id, catalog_scope, scope, entity_id, revision)
        VALUES (?, 'private', ?, ?, ?)
        ON CONFLICT(owner_id, catalog_scope, scope, entity_id) DO UPDATE SET revision = excluded.revision
        ''',
        [_scope.ownerId, scope, event.entityId, event.sequence],
      );
    } else {
      await _database.customStatement(
        'DELETE FROM sync_v2_tombstones WHERE owner_id = ? AND scope = ? AND entity_id = ?',
        [_scope.ownerId, scope, event.entityId],
      );
    }
    await _database.customStatement(
      '''
      UPDATE sync_v2_account_state SET catalog_revision = ?
      WHERE project_id = ? AND local_uid = ? AND cloud_owner_uid = ?
        AND epoch = ? AND catalog_revision = ?
      ''',
      [
        event.sequence,
        projectId,
        _scope.ownerId,
        _scope.cloudUid,
        epoch,
        revision,
      ],
    );
    return changed;
  });

  /// Only positive, revision-scoped manifest matches may bypass cloud reads.
  /// An absent manifest is not proof that the remote sidecar is absent.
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

  static Never _invalidV2Payload() => throw const SyncFailure(
    SyncFailureKind.invalidData,
    'invalid_sync_v2_catalog_payload',
  );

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
