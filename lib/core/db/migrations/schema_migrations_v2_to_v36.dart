import 'dart:convert';

import 'package:crypto/crypto.dart';
import 'package:drift/drift.dart';
import 'package:uuid/uuid.dart';

import '../../sync/subtitle_outbox_entry.dart';

Future<void> ensureMaterialDurationColumn(DatabaseConnectionUser db) async {
  final columns = await db.customSelect('PRAGMA table_info(materials)').get();
  if (columns.any((column) => column.read<String>('name') == 'duration_ms')) {
    return;
  }
  await db.customStatement(
    'ALTER TABLE materials ADD COLUMN duration_ms INTEGER '
    'CHECK (duration_ms IS NULL OR duration_ms > 0)',
  );
}

Future<void> ensureMaterialDownloadedAtColumn(DatabaseConnectionUser db) async {
  final columns = await db.customSelect('PRAGMA table_info(materials)').get();
  if (columns.any(
    (column) => column.read<String>('name') == 'downloaded_at_ms',
  )) {
    return;
  }
  await db.customStatement(
    'ALTER TABLE materials ADD COLUMN downloaded_at_ms INTEGER '
    'CHECK (downloaded_at_ms IS NULL OR downloaded_at_ms > 0)',
  );
  await db.customStatement('''
    UPDATE materials
    SET downloaded_at_ms = (
      SELECT media_assets.created_at_ms
      FROM media_assets
      WHERE media_assets.owner_id = materials.owner_id
        AND media_assets.id = materials.audio_asset_id
        AND media_assets.relative_path != ''
    )
    WHERE downloaded_at_ms IS NULL
  ''');
}

Future<void> ensureMaterialSourceFileNameColumn(DatabaseConnectionUser db) async {
  final columns = await db.customSelect('PRAGMA table_info(materials)').get();
  if (columns.any(
    (column) => column.read<String>('name') == 'source_file_name',
  )) {
    return;
  }
  await db.customStatement(
    'ALTER TABLE materials ADD COLUMN source_file_name TEXT',
  );
}

Future<void> ensureSyncDeltaReconciledAtColumn(DatabaseConnectionUser db) async {
  final columns = await db.customSelect('PRAGMA table_info(sync_delta_state)')
      .get();
  if (columns.any(
    (column) => column.read<String>('name') == 'last_reconciled_at_ms',
  )) {
    return;
  }
  await db.customStatement(
    'ALTER TABLE sync_delta_state ADD COLUMN last_reconciled_at_ms INTEGER',
  );
}

Future<void> upgradeMediaAssetTypes(DatabaseConnectionUser db) async {
  await db.customStatement('PRAGMA foreign_keys = OFF');
  try {
    await db.transaction(() async {
      await db.customStatement('''
        CREATE TABLE media_assets_v15 (
          owner_id TEXT NOT NULL,
          id TEXT NOT NULL,
          sha256 TEXT NOT NULL,
          byte_length INTEGER NOT NULL CHECK (byte_length > 0),
          media_type TEXT NOT NULL CHECK (
            media_type IN ('audio/mpeg', 'audio/mp4', 'video/webm')
          ),
          relative_path TEXT NOT NULL,
          created_at_ms INTEGER NOT NULL,
          PRIMARY KEY (owner_id, id),
          UNIQUE (owner_id, sha256)
        )
      ''');
      await db.customStatement('''
        INSERT INTO media_assets_v15
        SELECT owner_id, id, sha256, byte_length, media_type,
               relative_path, created_at_ms
        FROM media_assets
      ''');
      await db.customStatement('DROP TABLE media_assets');
      await db.customStatement(
        'ALTER TABLE media_assets_v15 RENAME TO media_assets',
      );
    });
  } finally {
    await db.customStatement('PRAGMA foreign_keys = ON');
  }
}

Future<void> upgradeCatalogScopeAndV3Domains(DatabaseConnectionUser db) async {
  final catalogColumns = await db.customSelect(
    'PRAGMA table_info(cloud_material_catalog)',
  ).get();
  if (!catalogColumns.any(
    (column) => column.read<String>('name') == 'catalog_scope',
  )) {
    await db.customStatement(
      "ALTER TABLE cloud_material_catalog ADD COLUMN catalog_scope TEXT NOT NULL DEFAULT 'private'",
    );
  }

  await db.customStatement('''
    CREATE TABLE sync_v3_domain_cursor_v35 (
      project_id TEXT NOT NULL, local_uid TEXT NOT NULL, cloud_owner_uid TEXT NOT NULL,
      domain TEXT NOT NULL CHECK(domain IN ('platformCatalog','catalog','progress','wordBank')),
      generation INTEGER NOT NULL CHECK(generation>0), revision INTEGER NOT NULL CHECK(revision>=0),
      PRIMARY KEY(project_id,local_uid,cloud_owner_uid,domain)
    )
  ''');
  await db.customStatement('''
    INSERT INTO sync_v3_domain_cursor_v35
    SELECT project_id, local_uid, cloud_owner_uid, domain, generation, revision
    FROM sync_v3_domain_cursor
  ''');
  await db.customStatement('DROP TABLE sync_v3_domain_cursor');
  await db.customStatement(
    'ALTER TABLE sync_v3_domain_cursor_v35 RENAME TO sync_v3_domain_cursor',
  );

  final manifestCols = await db.customSelect(
    'PRAGMA table_info(sync_v2_manifest_catalog)',
  ).get();
  if (!manifestCols.any((c) => c.read<String>('name') == 'catalog_scope')) {
    await db.customStatement('''
      CREATE TABLE sync_v2_manifest_catalog_v35 (
        owner_id TEXT NOT NULL,
        catalog_scope TEXT NOT NULL DEFAULT 'private',
        scope TEXT NOT NULL,
        entity_id TEXT NOT NULL,
        payload_json TEXT NOT NULL,
        PRIMARY KEY (owner_id, catalog_scope, scope, entity_id)
      )
    ''');
    await db.customStatement('''
      INSERT INTO sync_v2_manifest_catalog_v35
        (owner_id, catalog_scope, scope, entity_id, payload_json)
      SELECT owner_id, 'private', scope, entity_id, payload_json
      FROM sync_v2_manifest_catalog
    ''');
    await db.customStatement('DROP TABLE sync_v2_manifest_catalog');
    await db.customStatement(
      'ALTER TABLE sync_v2_manifest_catalog_v35 RENAME TO sync_v2_manifest_catalog',
    );
  }

  final tombstoneCols = await db.customSelect(
    'PRAGMA table_info(sync_v2_tombstones)',
  ).get();
  if (!tombstoneCols.any((c) => c.read<String>('name') == 'catalog_scope')) {
    await db.customStatement('''
      CREATE TABLE sync_v2_tombstones_v35 (
        owner_id TEXT NOT NULL,
        catalog_scope TEXT NOT NULL DEFAULT 'private',
        scope TEXT NOT NULL,
        entity_id TEXT NOT NULL,
        revision INTEGER NOT NULL CHECK (revision >= 0),
        PRIMARY KEY (owner_id, catalog_scope, scope, entity_id)
      )
    ''');
    await db.customStatement('''
      INSERT INTO sync_v2_tombstones_v35
        (owner_id, catalog_scope, scope, entity_id, revision)
      SELECT owner_id, 'private', scope, entity_id, revision
      FROM sync_v2_tombstones
    ''');
    await db.customStatement('DROP TABLE sync_v2_tombstones');
    await db.customStatement(
      'ALTER TABLE sync_v2_tombstones_v35 RENAME TO sync_v2_tombstones',
    );
  }

  final libCols = await db.customSelect(
    'PRAGMA table_info(library_changes)',
  ).get();
  if (!libCols.any((c) => c.read<String>('name') == 'catalog_scope')) {
    await db.customStatement('''
      CREATE TABLE library_changes_v35 (
        owner_id TEXT NOT NULL,
        catalog_scope TEXT NOT NULL DEFAULT 'private',
        field TEXT NOT NULL,
        entity_id TEXT NOT NULL,
        value TEXT NOT NULL,
        revision INTEGER NOT NULL,
        op_id TEXT NOT NULL,
        pending INTEGER NOT NULL CHECK (pending IN (0, 1)),
        PRIMARY KEY (owner_id, catalog_scope, field, entity_id)
      )
    ''');
    await db.customStatement('''
      INSERT INTO library_changes_v35
        (owner_id, catalog_scope, field, entity_id, value, revision, op_id, pending)
      SELECT owner_id, 'private', field, entity_id, value, revision, op_id, pending
      FROM library_changes
    ''');
    await db.customStatement('DROP TABLE library_changes');
    await db.customStatement(
      'ALTER TABLE library_changes_v35 RENAME TO library_changes',
    );
  }
}

Future<void> ensureStandaloneSubtitleSourceColumn(DatabaseConnectionUser db) async {
  final columns = await db.customSelect(
    'PRAGMA table_info(standalone_subtitle_files)',
  ).get();
  if (columns.any((row) => row.read<String>('name') == 'is_source')) return;
  await db.customStatement(
    'ALTER TABLE standalone_subtitle_files ADD COLUMN is_source INTEGER NOT NULL DEFAULT 0 CHECK (is_source IN (0, 1))',
  );
  await db.customStatement('''
    UPDATE standalone_subtitle_files SET is_source = 1
    WHERE EXISTS (
      SELECT 1 FROM playlists
      WHERE playlists.owner_id = standalone_subtitle_files.owner_id
        AND playlists.source_binding_id = standalone_subtitle_files.binding_id
    )
  ''');
}

Future<void> upgradeWordBankSchema(DatabaseConnectionUser db) async {
  await db.customStatement(
    'ALTER TABLE dictionary_saved_words ADD COLUMN revision INTEGER NOT NULL DEFAULT 0',
  );
  await db.customStatement(
    'ALTER TABLE dictionary_saved_words ADD COLUMN pending INTEGER NOT NULL DEFAULT 2',
  );
  await db.customStatement(
    "ALTER TABLE dictionary_saved_words ADD COLUMN op_id TEXT NOT NULL DEFAULT ''",
  );
  await db.customStatement(
    'UPDATE dictionary_saved_words SET op_id = lower(hex(randomblob(16)))',
  );
}

Future<void> addProgressDispatchFence(DatabaseConnectionUser db) async {
  final columns = await db.customSelect('PRAGMA table_info(sync_outbox)').get();
  if (!columns.any(
    (row) => row.read<String>('name') == 'first_dispatched_at_ms',
  )) {
    await db.customStatement(
      'ALTER TABLE sync_outbox ADD COLUMN first_dispatched_at_ms INTEGER',
    );
  }
  // Existing rows have no reliable dispatch history. Freeze every historical
  // progress payload conservatively; new operations start with a NULL fence.
  await db.customStatement('''
    UPDATE sync_outbox SET first_dispatched_at_ms = updated_at_ms
    WHERE entity_type = 'progress' AND first_dispatched_at_ms IS NULL
  ''');
}

Future<void> backfillMaterialSyncOperations(DatabaseConnectionUser db) async {
  final rows = await db.customSelect('''
    SELECT m.owner_id, m.id AS material_id, m.title, a.id AS asset_id,
           a.sha256, a.byte_length, a.media_type, m.created_at_ms
    FROM materials m JOIN media_assets a
      ON a.owner_id = m.owner_id AND a.id = m.audio_asset_id
  ''').get();
  const uuid = Uuid();
  for (final row in rows) {
    final ownerId = row.read<String>('owner_id');
    final materialId = row.read<String>('material_id');
    final createdAtMs = row.read<int>('created_at_ms');
    final payload = jsonEncode({
      'schemaVersion': 1,
      'materialId': materialId,
      'title': row.read<String>('title'),
      'assetId': row.read<String>('asset_id'),
      'sha256': row.read<String>('sha256'),
      'byteLength': row.read<int>('byte_length'),
      'mediaType': row.read<String>('media_type'),
    });
    final existingOperations = await db.customSelect(
      '''SELECT 1 FROM sync_outbox
         WHERE owner_id = ? AND entity_type = 'material' AND entity_id = ? LIMIT 1''',
      variables: [
        Variable.withString(ownerId),
        Variable.withString(materialId),
      ],
    ).get();
    if (existingOperations.isNotEmpty) continue;
    await db.customStatement(
      '''
      INSERT OR IGNORE INTO material_sync_state
        (owner_id, material_id, state, last_error, last_synced_at_ms)
      VALUES (?, ?, 'localReady', NULL, NULL)
    ''',
      [ownerId, materialId],
    );
    await db.customStatement(
      '''
      INSERT INTO sync_outbox
        (owner_id, op_id, entity_type, entity_id, operation, payload_version,
         payload_json, payload_hash, attempts, next_retry_at_ms, state,
         created_at_ms, updated_at_ms)
      VALUES (?, ?, 'material', ?, 'uploadMaterial', 1, ?, ?, 0, ?, 'queued', ?, ?)
    ''',
      [
        ownerId,
        uuid.v4(),
        materialId,
        payload,
        sha256.convert(utf8.encode(payload)).toString(),
        createdAtMs,
        createdAtMs,
        createdAtMs,
      ],
    );
  }
}

Future<void> backfillSubtitleSyncOperations(DatabaseConnectionUser db) async {
  final rows = await db.customSelect('''
    SELECT DISTINCT owner_id, material_id FROM subtitle_tracks
    WHERE is_selected = 1
  ''').get();
  final nowMs = DateTime.now().millisecondsSinceEpoch;
  for (final row in rows) {
    await SubtitleOutboxEntry.enqueue(
      db,
      ownerId: row.read<String>('owner_id'),
      materialId: row.read<String>('material_id'),
      nowMs: nowMs,
    );
  }
}
