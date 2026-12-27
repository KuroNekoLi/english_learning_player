import 'package:drift/drift.dart';

Future<void> createCoreMediaSchema(DatabaseConnectionUser db) async {
  await db.customStatement('''
    CREATE TABLE media_assets (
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
    CREATE TABLE materials (
      owner_id TEXT NOT NULL,
      id TEXT NOT NULL,
      audio_asset_id TEXT NOT NULL,
      title TEXT NOT NULL,
      source_file_name TEXT,
      status TEXT NOT NULL CHECK (status = 'localReady'),
      created_at_ms INTEGER NOT NULL,
      duration_ms INTEGER CHECK (duration_ms IS NULL OR duration_ms > 0),
      downloaded_at_ms INTEGER CHECK (
        downloaded_at_ms IS NULL OR downloaded_at_ms > 0
      ),
      PRIMARY KEY (owner_id, id),
      FOREIGN KEY (owner_id, audio_asset_id)
        REFERENCES media_assets (owner_id, id)
    )
  ''');
  await db.customStatement(
    'CREATE INDEX materials_created_at '
    'ON materials (owner_id, created_at_ms DESC)',
  );
  await db.customStatement('''
    CREATE TABLE material_sources (
      owner_id TEXT NOT NULL,
      source_key TEXT NOT NULL,
      asset_id TEXT NOT NULL,
      material_id TEXT NOT NULL,
      PRIMARY KEY (owner_id, source_key, asset_id),
      FOREIGN KEY (owner_id, asset_id)
        REFERENCES media_assets (owner_id, id),
      FOREIGN KEY (owner_id, material_id)
        REFERENCES materials (owner_id, id)
    )
  ''');
}
