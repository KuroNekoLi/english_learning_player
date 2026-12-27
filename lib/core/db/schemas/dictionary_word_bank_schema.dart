import 'package:drift/drift.dart';

Future<void> createDictionarySchema(DatabaseConnectionUser db) => db.customStatement('''
  CREATE TABLE IF NOT EXISTS dictionary_words (
    word TEXT NOT NULL PRIMARY KEY,
    payload_json TEXT NOT NULL,
    cached_at_ms INTEGER NOT NULL,
    last_lookup_at_ms INTEGER NOT NULL
  )
''');

Future<void> createWordBankSchema(DatabaseConnectionUser db) => db.customStatement('''
  CREATE TABLE IF NOT EXISTS dictionary_saved_words (
    word TEXT NOT NULL PRIMARY KEY,
    payload_json TEXT NOT NULL,
    saved_at_ms INTEGER NOT NULL,
    revision INTEGER NOT NULL DEFAULT 0,
    pending INTEGER NOT NULL DEFAULT 0,
    op_id TEXT NOT NULL DEFAULT ''
  )
''');

Future<void> createRemoteWordContextSchema(DatabaseConnectionUser db) => db.customStatement('''
  CREATE TABLE IF NOT EXISTS dictionary_remote_context_projections (
    owner_id TEXT NOT NULL,
    material_id TEXT NOT NULL,
    subtitle_version TEXT NOT NULL,
    input_key TEXT NOT NULL,
    payload_json TEXT NOT NULL,
    PRIMARY KEY (owner_id, material_id)
  )
''');

Future<void> createDictionaryContextSchema(DatabaseConnectionUser db) async {
  await db.customStatement('''
    CREATE TABLE IF NOT EXISTS dictionary_word_contexts (
      owner_id TEXT NOT NULL,
      word TEXT NOT NULL,
      context_id TEXT NOT NULL,
      payload_json TEXT NOT NULL,
      pending INTEGER NOT NULL DEFAULT 0 CHECK (pending IN (0, 1)),
      created_at_ms INTEGER NOT NULL,
      PRIMARY KEY (owner_id, word, context_id)
    )
  ''');
  await db.customStatement(
    'CREATE INDEX IF NOT EXISTS dictionary_word_contexts_lookup '
    'ON dictionary_word_contexts (owner_id, word, created_at_ms, context_id)',
  );
  await db.customStatement('''
    CREATE TABLE IF NOT EXISTS dictionary_context_scan_state (
      owner_id TEXT NOT NULL PRIMARY KEY,
      source_revision INTEGER NOT NULL DEFAULT 0,
      processed_revision INTEGER NOT NULL DEFAULT -1
    )
  ''');
  await db.customStatement('''
    CREATE TRIGGER IF NOT EXISTS subtitle_tracks_context_insert
    AFTER INSERT ON subtitle_tracks BEGIN
      INSERT INTO dictionary_context_scan_state (owner_id, source_revision, processed_revision)
      VALUES (NEW.owner_id, 1, 0)
      ON CONFLICT(owner_id) DO UPDATE SET source_revision = source_revision + 1;
    END
  ''');
  await db.customStatement('''
    CREATE TRIGGER IF NOT EXISTS subtitle_tracks_context_update
    AFTER UPDATE ON subtitle_tracks BEGIN
      INSERT INTO dictionary_context_scan_state (owner_id, source_revision, processed_revision)
      VALUES (NEW.owner_id, 1, 0)
      ON CONFLICT(owner_id) DO UPDATE SET source_revision = source_revision + 1;
    END
  ''');
  await db.customStatement('''
    CREATE TRIGGER IF NOT EXISTS subtitle_tracks_context_delete
    AFTER DELETE ON subtitle_tracks BEGIN
      INSERT INTO dictionary_context_scan_state (owner_id, source_revision, processed_revision)
      VALUES (OLD.owner_id, 1, 0)
      ON CONFLICT(owner_id) DO UPDATE SET source_revision = source_revision + 1;
    END
  ''');
  await db.customStatement('''
    CREATE TRIGGER IF NOT EXISTS subtitle_cues_context_insert
    AFTER INSERT ON subtitle_cues BEGIN
      INSERT INTO dictionary_context_scan_state (owner_id, source_revision, processed_revision)
      VALUES (NEW.owner_id, 1, 0)
      ON CONFLICT(owner_id) DO UPDATE SET source_revision = source_revision + 1;
    END
  ''');
  await db.customStatement('''
    CREATE TRIGGER IF NOT EXISTS subtitle_cues_context_update
    AFTER UPDATE ON subtitle_cues BEGIN
      INSERT INTO dictionary_context_scan_state (owner_id, source_revision, processed_revision)
      VALUES (NEW.owner_id, 1, 0)
      ON CONFLICT(owner_id) DO UPDATE SET source_revision = source_revision + 1;
    END
  ''');
  await db.customStatement('''
    CREATE TRIGGER IF NOT EXISTS subtitle_cues_context_delete
    AFTER DELETE ON subtitle_cues BEGIN
      INSERT INTO dictionary_context_scan_state (owner_id, source_revision, processed_revision)
      VALUES (OLD.owner_id, 1, 0)
      ON CONFLICT(owner_id) DO UPDATE SET source_revision = source_revision + 1;
    END
  ''');
  await db.customStatement('''
    INSERT OR IGNORE INTO dictionary_context_scan_state
      (owner_id, source_revision, processed_revision)
    SELECT DISTINCT owner_id, 1, 0 FROM subtitle_tracks
  ''');
}
