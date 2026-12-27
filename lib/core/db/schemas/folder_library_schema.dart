import 'dart:convert';

import 'package:drift/drift.dart';
import 'package:uuid/uuid.dart';

Future<void> createCloudCatalogSchema(DatabaseConnectionUser db) async {
  await db.customStatement('''
    CREATE TABLE IF NOT EXISTS cloud_material_catalog (
      owner_id TEXT NOT NULL,
      material_id TEXT NOT NULL,
      sha256 TEXT NOT NULL,
      payload_json TEXT NOT NULL,
      catalog_scope TEXT NOT NULL DEFAULT 'private',
      PRIMARY KEY (owner_id, material_id),
      FOREIGN KEY (owner_id, material_id)
        REFERENCES materials (owner_id, id) ON DELETE CASCADE
    )
  ''');
  await db.customStatement('''
    CREATE TABLE IF NOT EXISTS offline_download_requests (
      owner_id TEXT NOT NULL,
      material_id TEXT NOT NULL,
      sha256 TEXT NOT NULL,
      PRIMARY KEY (owner_id, material_id),
      FOREIGN KEY (owner_id, material_id)
        REFERENCES materials (owner_id, id) ON DELETE CASCADE
    )
  ''');
}

Future<void> createLibraryChangesSchema(DatabaseConnectionUser db, {bool backfill = false}) async {
  await db.customStatement('''
    CREATE TABLE IF NOT EXISTS library_changes (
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
  if (!backfill) return;
  final folders = await db.customSelect(
    'SELECT owner_id, id, title FROM playlists WHERE source_binding_id IS NULL',
  ).get();
  for (final row in folders) {
    await _seedLibraryChange(
        db,
      row.read<String>('owner_id'),
      'folderName',
      row.read<String>('id'),
      row.read<String>('title'),
    );
  }
  final entries = await db.customSelect('''
    SELECT e.owner_id, e.material_id, e.playlist_id
    FROM playlist_entries e JOIN playlists p
      ON p.owner_id = e.owner_id AND p.id = e.playlist_id
    WHERE p.source_binding_id IS NULL ORDER BY e.playlist_id
  ''').get();
  final memberships = <(String, String), List<String>>{};
  for (final row in entries) {
    (memberships[(
              row.read<String>('owner_id'),
              row.read<String>('material_id'),
            )] ??=
            [])
        .add(row.read<String>('playlist_id'));
  }
  for (final entry in memberships.entries) {
    await _seedLibraryChange(
        db,
      entry.key.$1,
      'materialFolders',
      entry.key.$2,
      jsonEncode(entry.value),
    );
  }
}

Future<void> _seedLibraryChange(
  DatabaseConnectionUser db,
    String owner,
    String field,
    String id,
    String value,
  ) => db.customStatement(
    'INSERT OR IGNORE INTO library_changes (owner_id, field, entity_id, value, revision, op_id, pending) VALUES (?, ?, ?, ?, 1, ?, 1)',
    [owner, field, id, value, const Uuid().v4()],
  );


Future<void> createFolderImportChoicesSchema(DatabaseConnectionUser db) => db.customStatement('''
  CREATE TABLE IF NOT EXISTS folder_import_choices (
    owner_id TEXT NOT NULL,
    binding_id TEXT NOT NULL,
    relative_path TEXT NOT NULL,
    kind TEXT NOT NULL,
    selection TEXT NOT NULL,
    PRIMARY KEY (owner_id, binding_id, relative_path, kind)
  )
''');

Future<void> createPlaybackHistoryVisibilitySchema(DatabaseConnectionUser db) => db.customStatement('''
  CREATE TABLE IF NOT EXISTS playback_history_hidden (
    owner_id TEXT NOT NULL,
    material_id TEXT NOT NULL,
    PRIMARY KEY (owner_id, material_id),
    FOREIGN KEY (owner_id, material_id)
      REFERENCES materials (owner_id, id) ON DELETE CASCADE
  )
''');

Future<void> createFolderLibrarySchema(DatabaseConnectionUser db) async {
  await db.customStatement('''
    CREATE TABLE IF NOT EXISTS playlists (
      owner_id TEXT NOT NULL,
      id TEXT NOT NULL,
      title TEXT NOT NULL,
      source_binding_id TEXT,
      created_at_ms INTEGER NOT NULL,
      PRIMARY KEY (owner_id, id),
      UNIQUE (owner_id, source_binding_id)
    )
  ''');
  await db.customStatement('''
    CREATE TABLE IF NOT EXISTS playlist_entries (
      owner_id TEXT NOT NULL,
      playlist_id TEXT NOT NULL,
      material_id TEXT NOT NULL,
      position INTEGER NOT NULL CHECK (position >= 0),
      PRIMARY KEY (owner_id, playlist_id, material_id),
      FOREIGN KEY (owner_id, playlist_id)
        REFERENCES playlists (owner_id, id),
      FOREIGN KEY (owner_id, material_id)
        REFERENCES materials (owner_id, id)
    )
  ''');
  // Source paths are private local metadata and must never enter sync payloads.
  await db.customStatement('''
    CREATE TABLE IF NOT EXISTS folder_source_entries (
      owner_id TEXT NOT NULL,
      binding_id TEXT NOT NULL,
      relative_path TEXT NOT NULL,
      material_id TEXT NOT NULL,
      content_sha256 TEXT NOT NULL,
      present INTEGER NOT NULL CHECK (present IN (0, 1)),
      updated_at_ms INTEGER NOT NULL,
      PRIMARY KEY (owner_id, binding_id, relative_path),
      FOREIGN KEY (owner_id, material_id)
        REFERENCES materials (owner_id, id)
    )
  ''');
  await db.customStatement('''
    CREATE INDEX IF NOT EXISTS folder_source_rename_candidates
    ON folder_source_entries (owner_id, binding_id, content_sha256, present)
  ''');
}
