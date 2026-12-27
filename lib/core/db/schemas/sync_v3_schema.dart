import 'package:drift/drift.dart';

Future<void> createIncrementalSyncSchema(DatabaseConnectionUser db) async {
  await db.customStatement('''
    CREATE TABLE IF NOT EXISTS sync_delta_cursor (
      project_id TEXT NOT NULL,
      local_uid TEXT NOT NULL,
      cloud_owner_uid TEXT NOT NULL,
      entity_scope TEXT NOT NULL,
      protocol_version INTEGER NOT NULL CHECK (protocol_version > 0),
      created_at TEXT NOT NULL,
      created_at_seconds INTEGER NOT NULL,
      created_at_nanos INTEGER NOT NULL CHECK (created_at_nanos BETWEEN 0 AND 999999999),
      document_name TEXT NOT NULL,
      updated_at_ms INTEGER NOT NULL,
      PRIMARY KEY (
        project_id, local_uid, cloud_owner_uid, entity_scope, protocol_version
      )
    )
  ''');
  await db.customStatement('''
    CREATE TABLE IF NOT EXISTS sync_delta_inbox (
      project_id TEXT NOT NULL,
      local_uid TEXT NOT NULL,
      cloud_owner_uid TEXT NOT NULL,
      entity_scope TEXT NOT NULL,
      protocol_version INTEGER NOT NULL CHECK (protocol_version > 0),
      event_id TEXT NOT NULL,
      created_at TEXT NOT NULL,
      created_at_seconds INTEGER NOT NULL,
      created_at_nanos INTEGER NOT NULL CHECK (created_at_nanos BETWEEN 0 AND 999999999),
      document_name TEXT NOT NULL,
      entity_id TEXT NOT NULL,
      operation TEXT NOT NULL CHECK (operation IN ('create', 'update', 'delete')),
      event_json TEXT NOT NULL,
      state TEXT NOT NULL CHECK (state IN ('queued', 'applied')),
      applied_at_ms INTEGER,
      PRIMARY KEY (
        project_id, local_uid, cloud_owner_uid, entity_scope,
        protocol_version, event_id
      )
    )
  ''');
  await db.customStatement('''
    CREATE INDEX IF NOT EXISTS sync_delta_inbox_pending
    ON sync_delta_inbox (
      project_id, local_uid, cloud_owner_uid, entity_scope,
      protocol_version, state, created_at_seconds, created_at_nanos,
      document_name
    )
  ''');
}

Future<void> createIncrementalSyncStateSchema(DatabaseConnectionUser db) => db.customStatement('''
  CREATE TABLE IF NOT EXISTS sync_delta_state (
    project_id TEXT NOT NULL,
    local_uid TEXT NOT NULL,
    cloud_owner_uid TEXT NOT NULL,
    entity_scope TEXT NOT NULL,
    protocol_version INTEGER NOT NULL CHECK (protocol_version > 0),
    initialized_at_ms INTEGER NOT NULL,
    last_reconciled_at_ms INTEGER,
    PRIMARY KEY (
      project_id, local_uid, cloud_owner_uid, entity_scope, protocol_version
    )
  )
''');

Future<void> createSyncV3Schema(DatabaseConnectionUser db) async {
  await db.customStatement('''
    CREATE TABLE IF NOT EXISTS sync_v3_domain_cursor (
      project_id TEXT NOT NULL, local_uid TEXT NOT NULL, cloud_owner_uid TEXT NOT NULL,
      domain TEXT NOT NULL CHECK(domain IN ('platformCatalog','catalog','progress','wordBank')),
      generation INTEGER NOT NULL CHECK(generation>0),revision INTEGER NOT NULL CHECK(revision>=0),
      PRIMARY KEY(project_id,local_uid,cloud_owner_uid,domain)
    )
  ''');
  await db.customStatement('''
    CREATE TABLE IF NOT EXISTS sync_v3_word_recovery_candidates (
      project_id TEXT NOT NULL,local_uid TEXT NOT NULL,cloud_owner_uid TEXT NOT NULL,
      entity_scope TEXT NOT NULL,entity_id TEXT NOT NULL,payload_json TEXT NOT NULL,
      revision INTEGER,op_id TEXT,
      PRIMARY KEY(project_id,local_uid,cloud_owner_uid,entity_scope,entity_id)
    )
  ''');
  await db.customStatement('''
    CREATE TABLE IF NOT EXISTS sync_v3_deferred_progress (
      project_id TEXT NOT NULL,local_uid TEXT NOT NULL,cloud_owner_uid TEXT NOT NULL,
      material_id TEXT NOT NULL,payload_json TEXT NOT NULL,
      PRIMARY KEY(project_id,local_uid,cloud_owner_uid,material_id)
    )
  ''');
}

Future<void> createSyncV2Schema(DatabaseConnectionUser db) async {
  await db.customStatement('''
    CREATE TABLE IF NOT EXISTS sync_v2_account_state (
      project_id TEXT NOT NULL,
      local_uid TEXT NOT NULL,
      cloud_owner_uid TEXT NOT NULL,
      epoch INTEGER NOT NULL CHECK (epoch > 0),
      catalog_revision INTEGER NOT NULL CHECK (catalog_revision >= 0),
      progress_revision INTEGER NOT NULL DEFAULT 0 CHECK (progress_revision >= 0),
      word_bank_revision INTEGER NOT NULL DEFAULT 0 CHECK (word_bank_revision >= 0),
      initialized_at_ms INTEGER NOT NULL,
      PRIMARY KEY (project_id, local_uid, cloud_owner_uid)
    )
  ''');
  await db.customStatement('''
    CREATE TABLE IF NOT EXISTS sync_v2_manifest_catalog (
      owner_id TEXT NOT NULL,
      catalog_scope TEXT NOT NULL DEFAULT 'private',
      scope TEXT NOT NULL,
      entity_id TEXT NOT NULL,
      payload_json TEXT NOT NULL,
      PRIMARY KEY (owner_id, catalog_scope, scope, entity_id)
    )
  ''');
  await db.customStatement('''
    CREATE TABLE IF NOT EXISTS sync_v2_tombstones (
      owner_id TEXT NOT NULL,
      catalog_scope TEXT NOT NULL DEFAULT 'private',
      scope TEXT NOT NULL,
      entity_id TEXT NOT NULL,
      revision INTEGER NOT NULL CHECK (revision >= 0),
      PRIMARY KEY (owner_id, catalog_scope, scope, entity_id)
    )
  ''');
}
