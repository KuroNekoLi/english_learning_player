import 'package:drift/drift.dart';

Future<void> createPersonalLearningSchema(DatabaseConnectionUser db) async {
  await db.customStatement("""
    CREATE TABLE IF NOT EXISTS learner_profiles (
      owner_id TEXT PRIMARY KEY NOT NULL,
      cefr TEXT CHECK(cefr IN ('a1','a2','b1','b2','c1','c2')),
      recommended INTEGER NOT NULL CHECK(recommended IN (0,1))
    )
  """);
  await db.customStatement("""
    CREATE TABLE IF NOT EXISTS learner_items (
      owner_id TEXT NOT NULL,
      material_id TEXT NOT NULL,
      item_id TEXT NOT NULL CHECK(length(item_id)=64),
      kind TEXT NOT NULL CHECK(kind IN ('vocabulary','expression','grammar','sentenceAnalysis')),
      title TEXT NOT NULL,
      meaning TEXT NOT NULL,
      status TEXT NOT NULL CHECK(status IN ('unseen','learning','review','mastered')),
      saved INTEGER NOT NULL CHECK(saved IN (0,1)),
      updated_at_ms INTEGER NOT NULL,
      PRIMARY KEY(owner_id,material_id,item_id),
      CHECK(kind <> 'vocabulary' OR saved=0)
    )
  """);
}

Future<void> createLearningCloudCurrentSchema(DatabaseConnectionUser db) async {
  await db.customStatement("""
    CREATE TABLE IF NOT EXISTS learning_cloud_current (
      owner_id TEXT NOT NULL, material_id TEXT NOT NULL,
      document_id TEXT NOT NULL CHECK(length(document_id)=64),
      PRIMARY KEY(owner_id,material_id),
      FOREIGN KEY(owner_id,material_id) REFERENCES materials(owner_id,id)
        ON DELETE CASCADE
    )
  """);
}

Future<void> createLearningPendingSchema(DatabaseConnectionUser db) async {
  await db.customStatement("""
    CREATE TABLE IF NOT EXISTS learning_remote_pending (
      owner_id TEXT NOT NULL,
      material_id TEXT NOT NULL,
      document_id TEXT NOT NULL CHECK(length(document_id) = 64),
      payload_bytes BLOB NOT NULL CHECK(length(payload_bytes) > 0 AND length(payload_bytes) <= 2097152),
      reason TEXT NOT NULL CHECK(reason IN ('missingSubtitle','realign','regenerate','translationChanged')),
      received_at_ms INTEGER NOT NULL,
      PRIMARY KEY (owner_id, material_id, document_id),
      FOREIGN KEY (owner_id, material_id) REFERENCES materials (owner_id, id)
    )
  """);
}

Future<void> createLearningContentSchema(DatabaseConnectionUser db) async {
  await db.customStatement('''
    CREATE TABLE IF NOT EXISTS learning_documents (
      owner_id TEXT NOT NULL,
      material_id TEXT NOT NULL,
      document_id TEXT NOT NULL CHECK (length(document_id) = 64),
      generation_key TEXT NOT NULL CHECK (length(generation_key) = 64),
      english_content_hash TEXT NOT NULL,
      english_anchor_hash TEXT NOT NULL,
      chinese_anchor_hash TEXT,
      english_track_id TEXT NOT NULL,
      english_track_revision INTEGER NOT NULL,
      chinese_track_id TEXT,
      chinese_track_revision INTEGER,
      payload_json TEXT NOT NULL,
      imported_at_ms INTEGER NOT NULL,
      PRIMARY KEY (owner_id, material_id, document_id),
      FOREIGN KEY (owner_id, material_id)
        REFERENCES materials (owner_id, id)
    )
  ''');
  await db.customStatement('''
    CREATE INDEX IF NOT EXISTS learning_generation_lookup
    ON learning_documents (owner_id, generation_key)
  ''');
  await db.customStatement('''
    CREATE INDEX IF NOT EXISTS learning_history_lookup
    ON learning_documents (owner_id, material_id, imported_at_ms DESC, document_id)
  ''');
  await db.customStatement('''
    CREATE TABLE IF NOT EXISTS learning_current (
      owner_id TEXT NOT NULL,
      material_id TEXT NOT NULL,
      document_id TEXT NOT NULL,
      PRIMARY KEY (owner_id, material_id),
      FOREIGN KEY (owner_id, material_id, document_id)
        REFERENCES learning_documents (owner_id, material_id, document_id)
    )
  ''');
  await db.customStatement('''
    CREATE TABLE IF NOT EXISTS learning_items (
      owner_id TEXT NOT NULL,
      material_id TEXT NOT NULL,
      document_id TEXT NOT NULL,
      item_id TEXT NOT NULL,
      item_ordinal INTEGER NOT NULL,
      kind TEXT NOT NULL CHECK (kind IN ('vocabulary','expression','grammar','sentenceAnalysis')),
      cefr_estimate TEXT,
      PRIMARY KEY (owner_id, material_id, document_id, item_id),
      UNIQUE (owner_id, material_id, document_id, item_ordinal),
      FOREIGN KEY (owner_id, material_id, document_id)
        REFERENCES learning_documents (owner_id, material_id, document_id)
        ON DELETE CASCADE
    )
  ''');
  await db.customStatement('''
    CREATE INDEX IF NOT EXISTS learning_items_filter
    ON learning_items (owner_id, material_id, document_id, kind, cefr_estimate)
  ''');
  await db.customStatement('''
    CREATE TABLE IF NOT EXISTS learning_occurrences (
      owner_id TEXT NOT NULL,
      material_id TEXT NOT NULL,
      document_id TEXT NOT NULL,
      item_id TEXT NOT NULL,
      occurrence_ordinal INTEGER NOT NULL,
      span_ordinal INTEGER NOT NULL,
      cue_ordinal INTEGER NOT NULL,
      PRIMARY KEY (owner_id, material_id, document_id, item_id,
        occurrence_ordinal, span_ordinal),
      FOREIGN KEY (owner_id, material_id, document_id, item_id)
        REFERENCES learning_items (owner_id, material_id, document_id, item_id)
        ON DELETE CASCADE
    )
  ''');
  await db.customStatement('''
    CREATE INDEX IF NOT EXISTS learning_occurrences_cue
    ON learning_occurrences (owner_id, material_id, document_id, cue_ordinal, item_id)
  ''');
}
