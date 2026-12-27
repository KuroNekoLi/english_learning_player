import 'package:drift/drift.dart';

Future<void> createStandaloneSubtitleFilesSchema(DatabaseConnectionUser db) async {
  await db.customStatement('''
    CREATE TABLE IF NOT EXISTS standalone_subtitle_files (
      owner_id TEXT NOT NULL,
      id TEXT NOT NULL,
      binding_id TEXT NOT NULL,
      relative_path TEXT NOT NULL,
      sha256 TEXT NOT NULL CHECK (length(sha256) = 64),
      byte_length INTEGER NOT NULL CHECK (byte_length > 0 AND byte_length <= 2097152),
      original_srt BLOB NOT NULL,
      revision INTEGER NOT NULL CHECK (revision > 0),
      created_at_ms INTEGER NOT NULL,
      updated_at_ms INTEGER NOT NULL,
      is_source INTEGER NOT NULL DEFAULT 0 CHECK (is_source IN (0, 1)),
      PRIMARY KEY (owner_id, id),
      UNIQUE (owner_id, binding_id, relative_path)
    )
  ''');
  await db.customStatement('''
    CREATE INDEX IF NOT EXISTS standalone_subtitle_binding_path
    ON standalone_subtitle_files (owner_id, binding_id, relative_path)
  ''');
}

Future<void> createSubtitleSchema(DatabaseConnectionUser db) async {
  await db.customStatement('''
    CREATE TABLE subtitle_tracks (
      owner_id TEXT NOT NULL,
      id TEXT NOT NULL,
      material_id TEXT NOT NULL,
      language_tag TEXT NOT NULL,
      source_name TEXT NOT NULL,
      original_srt BLOB NOT NULL,
      revision INTEGER NOT NULL CHECK (revision > 0),
      offset_ms INTEGER NOT NULL,
      selection_mode TEXT NOT NULL CHECK (selection_mode IN ('automatic', 'manual')),
      is_selected INTEGER NOT NULL CHECK (is_selected IN (0, 1)),
      PRIMARY KEY (owner_id, id),
      FOREIGN KEY (owner_id, material_id)
        REFERENCES materials (owner_id, id)
    )
  ''');
  await db.customStatement('''
    CREATE UNIQUE INDEX subtitle_selected_language
    ON subtitle_tracks (
      owner_id,
      material_id,
      CASE
        WHEN lower(language_tag) LIKE 'en%' THEN 'en'
        WHEN lower(language_tag) LIKE 'zh%' THEN 'zh'
        ELSE lower(language_tag)
      END
    )
    WHERE is_selected = 1
  ''');
  await db.customStatement('''
    CREATE TABLE subtitle_cues (
      owner_id TEXT NOT NULL,
      track_id TEXT NOT NULL,
      cue_id TEXT NOT NULL,
      ordinal INTEGER NOT NULL CHECK (ordinal >= 0),
      sequence INTEGER NOT NULL,
      start_ms INTEGER NOT NULL CHECK (start_ms >= 0),
      end_ms INTEGER NOT NULL CHECK (end_ms > start_ms),
      text TEXT NOT NULL,
      PRIMARY KEY (owner_id, track_id, cue_id),
      UNIQUE (owner_id, track_id, ordinal),
      FOREIGN KEY (owner_id, track_id)
        REFERENCES subtitle_tracks (owner_id, id) ON DELETE CASCADE
    )
  ''');
  await db.customStatement(
    'CREATE INDEX subtitle_cues_timeline '
    'ON subtitle_cues (owner_id, track_id, start_ms, end_ms)',
  );
}

Future<void> createBookmarkSchema(DatabaseConnectionUser db) async {
  await db.customStatement('''
    CREATE TABLE bookmarks (
      owner_id TEXT NOT NULL,
      id TEXT NOT NULL,
      material_id TEXT NOT NULL,
      track_id TEXT NOT NULL,
      track_revision INTEGER NOT NULL CHECK (track_revision > 0),
      language_tag TEXT NOT NULL,
      cue_id TEXT NOT NULL,
      cue_text TEXT NOT NULL,
      start_ms INTEGER NOT NULL CHECK (start_ms >= 0),
      end_ms INTEGER NOT NULL CHECK (end_ms > start_ms),
      created_at_ms INTEGER NOT NULL,
      deleted_at_ms INTEGER,
      PRIMARY KEY (owner_id, id),
      FOREIGN KEY (owner_id, material_id)
        REFERENCES materials (owner_id, id)
    )
  ''');
  await db.customStatement('''
    CREATE UNIQUE INDEX bookmarks_active_anchor
    ON bookmarks (owner_id, material_id, track_id, track_revision, cue_id)
    WHERE deleted_at_ms IS NULL
  ''');
  await db.customStatement(
    'CREATE INDEX bookmarks_material_created '
    'ON bookmarks (owner_id, material_id, created_at_ms DESC)',
  );
}
