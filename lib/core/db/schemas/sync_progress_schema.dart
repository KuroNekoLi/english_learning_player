import 'package:drift/drift.dart';

Future<void> createSyncPreferenceSchema(DatabaseConnectionUser db) => db.customStatement('''
  CREATE TABLE IF NOT EXISTS sync_preferences (
    owner_id TEXT NOT NULL,
    project_id TEXT NOT NULL,
    enabled INTEGER NOT NULL CHECK (enabled IN (0, 1)),
    PRIMARY KEY (owner_id, project_id)
  )
''');

Future<void> createSyncSchema(DatabaseConnectionUser db) async {
  await db.customStatement('''
    CREATE TABLE IF NOT EXISTS sync_outbox (
      owner_id TEXT NOT NULL,
      op_id TEXT NOT NULL,
      entity_type TEXT NOT NULL,
      entity_id TEXT NOT NULL,
      operation TEXT NOT NULL,
      payload_version INTEGER NOT NULL CHECK (payload_version > 0),
      payload_json TEXT NOT NULL,
      payload_hash TEXT NOT NULL,
      first_dispatched_at_ms INTEGER,
      attempts INTEGER NOT NULL DEFAULT 0 CHECK (attempts >= 0),
      next_retry_at_ms INTEGER NOT NULL,
      lease_until_ms INTEGER,
      state TEXT NOT NULL CHECK (state IN ('queued', 'leased', 'waitingForAuth', 'needsAttention', 'completed')),
      last_error TEXT,
      created_at_ms INTEGER NOT NULL,
      updated_at_ms INTEGER NOT NULL,
      PRIMARY KEY (owner_id, op_id)
    )
  ''');
  await db.customStatement('''
    CREATE INDEX IF NOT EXISTS sync_outbox_due
    ON sync_outbox (owner_id, state, next_retry_at_ms, created_at_ms)
  ''');
  await db.customStatement('''
    CREATE INDEX IF NOT EXISTS sync_outbox_entity
    ON sync_outbox (owner_id, entity_type, entity_id, state)
  ''');
  await db.customStatement('''
    CREATE TABLE IF NOT EXISTS material_sync_state (
      owner_id TEXT NOT NULL,
      material_id TEXT NOT NULL,
      state TEXT NOT NULL CHECK (state IN ('localReady', 'uploading', 'cloudReady', 'error')),
      last_error TEXT,
      last_synced_at_ms INTEGER,
      PRIMARY KEY (owner_id, material_id),
      FOREIGN KEY (owner_id, material_id)
        REFERENCES materials (owner_id, id) ON DELETE CASCADE
    )
  ''');
}

Future<void> createProgressSchema(DatabaseConnectionUser db) async {
  await db.customStatement('''
    CREATE TABLE IF NOT EXISTS progress_device_identity (
      owner_id TEXT NOT NULL PRIMARY KEY,
      device_id TEXT NOT NULL UNIQUE
    )
  ''');
  await db.customStatement('''
    CREATE TABLE IF NOT EXISTS playback_progress (
      owner_id TEXT NOT NULL,
      material_id TEXT NOT NULL,
      position_ms INTEGER NOT NULL CHECK (position_ms >= 0),
      state TEXT NOT NULL CHECK (state IN ('playing', 'paused', 'stopped', 'completed')),
      device_id TEXT NOT NULL,
      session_id TEXT NOT NULL,
      sequence INTEGER NOT NULL CHECK (sequence > 0),
      revision INTEGER NOT NULL CHECK (revision >= 0),
      updated_at_ms INTEGER NOT NULL,
      PRIMARY KEY (owner_id, material_id),
      FOREIGN KEY (owner_id, material_id)
        REFERENCES materials (owner_id, id) ON DELETE CASCADE
    )
  ''');
  await db.customStatement('''
    CREATE TABLE IF NOT EXISTS progress_stream_state (
      owner_id TEXT NOT NULL,
      material_id TEXT NOT NULL,
      device_id TEXT NOT NULL,
      session_id TEXT NOT NULL,
      next_sequence INTEGER NOT NULL CHECK (next_sequence > 0),
      confirmed_revision INTEGER NOT NULL CHECK (confirmed_revision >= 0),
      PRIMARY KEY (owner_id, material_id, device_id, session_id),
      FOREIGN KEY (owner_id, material_id)
        REFERENCES materials (owner_id, id) ON DELETE CASCADE
    )
  ''');
  await db.customStatement('''
    CREATE TABLE IF NOT EXISTS progress_conflicts (
      owner_id TEXT NOT NULL,
      candidate_id TEXT NOT NULL,
      material_id TEXT NOT NULL,
      device_id TEXT NOT NULL,
      session_id TEXT NOT NULL,
      sequence INTEGER NOT NULL CHECK (sequence > 0),
      base_revision INTEGER NOT NULL CHECK (base_revision >= 0),
      position_ms INTEGER NOT NULL CHECK (position_ms >= 0),
      state TEXT NOT NULL CHECK (state IN ('playing', 'paused', 'stopped', 'completed')),
      created_at_ms INTEGER NOT NULL,
      resolved_at_ms INTEGER,
      PRIMARY KEY (owner_id, candidate_id),
      FOREIGN KEY (owner_id, material_id)
        REFERENCES materials (owner_id, id) ON DELETE CASCADE
    )
  ''');
  await db.customStatement('''
    CREATE INDEX IF NOT EXISTS progress_conflicts_open
    ON progress_conflicts (owner_id, material_id, resolved_at_ms)
  ''');
  await db.customStatement('''
    CREATE INDEX IF NOT EXISTS progress_outbox_due
    ON sync_outbox (owner_id, entity_type, state, next_retry_at_ms, created_at_ms)
  ''');
}

Future<void> createPlaybackResumeSchema(DatabaseConnectionUser db, {bool backfill = false}) async {
  await db.customStatement('''
    CREATE TABLE IF NOT EXISTS playback_resume_state (
      owner_id TEXT NOT NULL,
      material_id TEXT NOT NULL,
      position_ms INTEGER NOT NULL CHECK (position_ms >= 0),
      state TEXT NOT NULL CHECK (state IN ('playing', 'paused', 'stopped', 'completed')),
      device_id TEXT NOT NULL,
      session_id TEXT NOT NULL,
      sequence INTEGER NOT NULL CHECK (sequence > 0),
      base_revision INTEGER NOT NULL CHECK (base_revision >= 0),
      sync_state TEXT NOT NULL CHECK (sync_state IN ('pending', 'synced', 'conflict')),
      last_played_at_ms INTEGER NOT NULL DEFAULT 0,
      updated_at_ms INTEGER NOT NULL,
      PRIMARY KEY (owner_id, material_id),
      FOREIGN KEY (owner_id, material_id)
        REFERENCES materials (owner_id, id) ON DELETE CASCADE
    )
  ''');
  await db.customStatement('''
    CREATE INDEX IF NOT EXISTS playback_resume_recent
    ON playback_resume_state (owner_id, last_played_at_ms DESC, updated_at_ms DESC)
  ''');
  if (backfill) {
    await db.customStatement('''
      INSERT OR IGNORE INTO playback_resume_state
        (owner_id, material_id, position_ms, state, device_id, session_id,
         sequence, base_revision, sync_state, last_played_at_ms, updated_at_ms)
      SELECT owner_id, material_id, position_ms, state, device_id, session_id,
             sequence, revision, 'synced', updated_at_ms, updated_at_ms
      FROM playback_progress
    ''');
  }
}
