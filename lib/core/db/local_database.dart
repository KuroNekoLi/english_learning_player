import 'dart:convert';

import 'package:crypto/crypto.dart';
import 'package:drift/drift.dart';
import 'package:uuid/uuid.dart';

import '../content/content_cache_schema.dart';
import 'review_schema.dart';
import 'word_bank_conflict_schema.dart';
import '../sync/subtitle_outbox_entry.dart';
import '../sync/learning_outbox_entry.dart';

class LocalDatabase extends GeneratedDatabase {
  LocalDatabase(super.executor);

  @override
  int get schemaVersion => 36;

  @override
  Iterable<TableInfo<Table, Object?>> get allSchemaEntities => const [];

  @override
  List<TableInfo<Table, Object?>> get allTables => const [];

  @override
  MigrationStrategy get migration => MigrationStrategy(
    onCreate: (migrator) async {
      await customStatement('PRAGMA foreign_keys = ON');
      await customStatement('''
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
      await customStatement('''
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
      await customStatement(
        'CREATE INDEX materials_created_at '
        'ON materials (owner_id, created_at_ms DESC)',
      );
      await customStatement('''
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
      await _createSubtitleSchema();
      await _createBookmarkSchema();
      await _createSyncSchema();
      await _createProgressSchema();
      await _createPlaybackResumeSchema();
      await _createFolderLibrarySchema();
      await _createSyncPreferenceSchema();
      await _createLibraryChangesSchema();
      await _createDictionarySchema();
      await _createWordBankSchema();
      await _createDictionaryContextSchema();
      await _createStandaloneSubtitleFilesSchema();
      await _createFolderImportChoicesSchema();
      await _createPlaybackHistoryVisibilitySchema();
      await _createRemoteWordContextSchema();
      await _createCloudCatalogSchema();
      await _createLearningContentSchema();
      await _createLearningPendingSchema();
      await _createLearningCloudCurrentSchema();
      await _createIncrementalSyncSchema();
      await _createIncrementalSyncStateSchema();
      await _createSyncV2Schema();
      await _createSyncV3Schema();
      await _createPersonalLearningSchema();
      await createContentCacheSchema(this);
      await createWordBankConflictSchema(this);
      await createReviewSchema(this);
    },
    onUpgrade: (migrator, from, to) async {
      if (from < 2) await _createSubtitleSchema();
      if (from < 3) await _createBookmarkSchema();
      if (from < 4) {
        await _createSyncSchema();
        await _backfillMaterialSyncOperations();
      }
      if (from < 5) await _createProgressSchema();
      if (from < 6) await _createFolderLibrarySchema();
      if (from < 7) await transaction(_backfillSubtitleSyncOperations);
      if (from < 8) await _createSyncPreferenceSchema();
      if (from < 9) {
        await transaction(() => _createLibraryChangesSchema(backfill: true));
      }
      if (from < 10) await _createDictionarySchema();
      if (from < 11) await _createWordBankSchema();
      if (from == 11) await transaction(_upgradeWordBankSchema);
      if (from < 13) {
        await transaction(() => _createPlaybackResumeSchema(backfill: true));
      }
      if (from < 14) {
        await transaction(_createDictionaryContextSchema);
      }
      if (from < 15) await _upgradeMediaAssetTypes();
      if (from < 16) await _createStandaloneSubtitleFilesSchema();
      if (from < 17) await _createFolderImportChoicesSchema();
      if (from < 18) await _createPlaybackHistoryVisibilitySchema();
      // Both development branches used versions 19–21 independently.
      // Reconcile by schema presence rather than guessing the originating branch.
      if (from < 23) {
        await transaction(() async {
          final pending = await customSelect(
            "SELECT name FROM sqlite_master WHERE type='table' AND name='learning_remote_pending'",
          ).getSingleOrNull();
          await _createRemoteWordContextSchema();
          await _createCloudCatalogSchema();
          await _ensureMaterialDurationColumn();
          await _ensureMaterialDownloadedAtColumn();
          await _createLearningContentSchema();
          await _createLearningPendingSchema();
          await _createPersonalLearningSchema();
          if (pending == null) {
            final rows = await customSelect(
              'SELECT owner_id, material_id, document_id, imported_at_ms FROM learning_documents',
            ).get();
            for (final row in rows) {
              await LearningOutboxEntry.enqueue(
                db: this,
                ownerId: row.read<String>('owner_id'),
                materialId: row.read<String>('material_id'),
                documentId: row.read<String>('document_id'),
                nowMs: row.read<int>('imported_at_ms'),
              );
            }
          }
        });
      }
      if (from < 24) await _createLearningCloudCurrentSchema();
      if (from < 25) await _createIncrementalSyncSchema();
      if (from < 26) await _createIncrementalSyncStateSchema();
      if (from < 27) await _ensureSyncDeltaReconciledAtColumn();
      if (from < 28) await _ensureMaterialSourceFileNameColumn();
      if (from < 29) await _createSyncV2Schema();
      if (from < 30) await transaction(_addProgressDispatchFence);
      if (from < 32) await _createSyncV3Schema();
      // Release A shipped v33 with the conflict journal only. Earlier
      // VNext candidates used v33 for the content cache instead. Both
      // schemas must exist after upgrading either predecessor.
      if (from < 34) {
        await transaction(() async {
          await createContentCacheSchema(this);
          await createWordBankConflictSchema(this);
        });
      }
      if (from < 31) {
        await _ensureStandaloneSubtitleSourceColumn();
      }
      if (from < 35) {
        await transaction(_upgradeCatalogScopeAndV3Domains);
      }
      if (from < 36) {
        await createReviewSchema(this);
      }
    },
    beforeOpen: (details) async {
      await customStatement('PRAGMA foreign_keys = ON');
    },
  );

  Future<void> _createPersonalLearningSchema() async {
    await customStatement("""
      CREATE TABLE IF NOT EXISTS learner_profiles (
        owner_id TEXT PRIMARY KEY NOT NULL,
        cefr TEXT CHECK(cefr IN ('a1','a2','b1','b2','c1','c2')),
        recommended INTEGER NOT NULL CHECK(recommended IN (0,1))
      )
    """);
    await customStatement("""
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

  Future<void> _createLearningCloudCurrentSchema() async {
    await customStatement("""
      CREATE TABLE IF NOT EXISTS learning_cloud_current (
        owner_id TEXT NOT NULL, material_id TEXT NOT NULL,
        document_id TEXT NOT NULL CHECK(length(document_id)=64),
        PRIMARY KEY(owner_id,material_id),
        FOREIGN KEY(owner_id,material_id) REFERENCES materials(owner_id,id)
          ON DELETE CASCADE
      )
    """);
  }

  Future<void> _createLearningPendingSchema() async {
    await customStatement("""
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

  Future<void> _createLearningContentSchema() async {
    await customStatement('''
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
    await customStatement('''
      CREATE INDEX IF NOT EXISTS learning_generation_lookup
      ON learning_documents (owner_id, generation_key)
    ''');
    await customStatement('''
      CREATE INDEX IF NOT EXISTS learning_history_lookup
      ON learning_documents (owner_id, material_id, imported_at_ms DESC, document_id)
    ''');
    await customStatement('''
      CREATE TABLE IF NOT EXISTS learning_current (
        owner_id TEXT NOT NULL,
        material_id TEXT NOT NULL,
        document_id TEXT NOT NULL,
        PRIMARY KEY (owner_id, material_id),
        FOREIGN KEY (owner_id, material_id, document_id)
          REFERENCES learning_documents (owner_id, material_id, document_id)
      )
    ''');
    await customStatement('''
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
    await customStatement('''
      CREATE INDEX IF NOT EXISTS learning_items_filter
      ON learning_items (owner_id, material_id, document_id, kind, cefr_estimate)
    ''');
    await customStatement('''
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
    await customStatement('''
      CREATE INDEX IF NOT EXISTS learning_occurrences_cue
      ON learning_occurrences (owner_id, material_id, document_id, cue_ordinal, item_id)
    ''');
  }

  Future<void> _ensureMaterialDurationColumn() async {
    final columns = await customSelect('PRAGMA table_info(materials)').get();
    if (columns.any((column) => column.read<String>('name') == 'duration_ms')) {
      return;
    }
    await customStatement(
      'ALTER TABLE materials ADD COLUMN duration_ms INTEGER '
      'CHECK (duration_ms IS NULL OR duration_ms > 0)',
    );
  }

  Future<void> _ensureMaterialDownloadedAtColumn() async {
    final columns = await customSelect('PRAGMA table_info(materials)').get();
    if (columns.any(
      (column) => column.read<String>('name') == 'downloaded_at_ms',
    )) {
      return;
    }
    await customStatement(
      'ALTER TABLE materials ADD COLUMN downloaded_at_ms INTEGER '
      'CHECK (downloaded_at_ms IS NULL OR downloaded_at_ms > 0)',
    );
    await customStatement('''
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

  Future<void> _ensureMaterialSourceFileNameColumn() async {
    final columns = await customSelect('PRAGMA table_info(materials)').get();
    if (columns.any(
      (column) => column.read<String>('name') == 'source_file_name',
    )) {
      return;
    }
    await customStatement(
      'ALTER TABLE materials ADD COLUMN source_file_name TEXT',
    );
  }

  Future<void> _createCloudCatalogSchema() async {
    await customStatement('''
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
    await customStatement('''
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

  Future<void> _createIncrementalSyncSchema() async {
    await customStatement('''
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
    await customStatement('''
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
    await customStatement('''
      CREATE INDEX IF NOT EXISTS sync_delta_inbox_pending
      ON sync_delta_inbox (
        project_id, local_uid, cloud_owner_uid, entity_scope,
        protocol_version, state, created_at_seconds, created_at_nanos,
        document_name
      )
    ''');
  }

  Future<void> _createIncrementalSyncStateSchema() => customStatement('''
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

  Future<void> _createSyncV3Schema() async {
    await customStatement('''
      CREATE TABLE IF NOT EXISTS sync_v3_domain_cursor (
        project_id TEXT NOT NULL, local_uid TEXT NOT NULL, cloud_owner_uid TEXT NOT NULL,
        domain TEXT NOT NULL CHECK(domain IN ('platformCatalog','catalog','progress','wordBank')),
        generation INTEGER NOT NULL CHECK(generation>0),revision INTEGER NOT NULL CHECK(revision>=0),
        PRIMARY KEY(project_id,local_uid,cloud_owner_uid,domain)
      )
    ''');
    await customStatement('''
      CREATE TABLE IF NOT EXISTS sync_v3_word_recovery_candidates (
        project_id TEXT NOT NULL,local_uid TEXT NOT NULL,cloud_owner_uid TEXT NOT NULL,
        entity_scope TEXT NOT NULL,entity_id TEXT NOT NULL,payload_json TEXT NOT NULL,
        revision INTEGER,op_id TEXT,
        PRIMARY KEY(project_id,local_uid,cloud_owner_uid,entity_scope,entity_id)
      )
    ''');
    await customStatement('''
      CREATE TABLE IF NOT EXISTS sync_v3_deferred_progress (
        project_id TEXT NOT NULL,local_uid TEXT NOT NULL,cloud_owner_uid TEXT NOT NULL,
        material_id TEXT NOT NULL,payload_json TEXT NOT NULL,
        PRIMARY KEY(project_id,local_uid,cloud_owner_uid,material_id)
      )
    ''');
  }

  Future<void> _createSyncV2Schema() async {
    await customStatement('''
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
    await customStatement('''
      CREATE TABLE IF NOT EXISTS sync_v2_manifest_catalog (
        owner_id TEXT NOT NULL,
        catalog_scope TEXT NOT NULL DEFAULT 'private',
        scope TEXT NOT NULL,
        entity_id TEXT NOT NULL,
        payload_json TEXT NOT NULL,
        PRIMARY KEY (owner_id, catalog_scope, scope, entity_id)
      )
    ''');
    await customStatement('''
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

  Future<void> _ensureSyncDeltaReconciledAtColumn() async {
    final columns = await customSelect('PRAGMA table_info(sync_delta_state)')
        .get();
    if (columns.any(
      (column) => column.read<String>('name') == 'last_reconciled_at_ms',
    )) {
      return;
    }
    await customStatement(
      'ALTER TABLE sync_delta_state ADD COLUMN last_reconciled_at_ms INTEGER',
    );
  }

  Future<void> _upgradeMediaAssetTypes() async {
    await customStatement('PRAGMA foreign_keys = OFF');
    try {
      await transaction(() async {
        await customStatement('''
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
        await customStatement('''
          INSERT INTO media_assets_v15
          SELECT owner_id, id, sha256, byte_length, media_type,
                 relative_path, created_at_ms
          FROM media_assets
        ''');
        await customStatement('DROP TABLE media_assets');
        await customStatement(
          'ALTER TABLE media_assets_v15 RENAME TO media_assets',
        );
      });
    } finally {
      await customStatement('PRAGMA foreign_keys = ON');
    }
  }

  Future<void> _createLibraryChangesSchema({bool backfill = false}) async {
    await customStatement('''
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
    final folders = await customSelect(
      'SELECT owner_id, id, title FROM playlists WHERE source_binding_id IS NULL',
    ).get();
    for (final row in folders) {
      await _seedLibraryChange(
        row.read<String>('owner_id'),
        'folderName',
        row.read<String>('id'),
        row.read<String>('title'),
      );
    }
    final entries = await customSelect('''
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
        entry.key.$1,
        'materialFolders',
        entry.key.$2,
        jsonEncode(entry.value),
      );
    }
  }

  Future<void> _upgradeCatalogScopeAndV3Domains() async {
    final catalogColumns = await customSelect(
      'PRAGMA table_info(cloud_material_catalog)',
    ).get();
    if (!catalogColumns.any(
      (column) => column.read<String>('name') == 'catalog_scope',
    )) {
      await customStatement(
        "ALTER TABLE cloud_material_catalog ADD COLUMN catalog_scope TEXT NOT NULL DEFAULT 'private'",
      );
    }

    await customStatement('''
      CREATE TABLE sync_v3_domain_cursor_v35 (
        project_id TEXT NOT NULL, local_uid TEXT NOT NULL, cloud_owner_uid TEXT NOT NULL,
        domain TEXT NOT NULL CHECK(domain IN ('platformCatalog','catalog','progress','wordBank')),
        generation INTEGER NOT NULL CHECK(generation>0), revision INTEGER NOT NULL CHECK(revision>=0),
        PRIMARY KEY(project_id,local_uid,cloud_owner_uid,domain)
      )
    ''');
    await customStatement('''
      INSERT INTO sync_v3_domain_cursor_v35
      SELECT project_id, local_uid, cloud_owner_uid, domain, generation, revision
      FROM sync_v3_domain_cursor
    ''');
    await customStatement('DROP TABLE sync_v3_domain_cursor');
    await customStatement(
      'ALTER TABLE sync_v3_domain_cursor_v35 RENAME TO sync_v3_domain_cursor',
    );

    final manifestCols = await customSelect(
      'PRAGMA table_info(sync_v2_manifest_catalog)',
    ).get();
    if (!manifestCols.any((c) => c.read<String>('name') == 'catalog_scope')) {
      await customStatement('''
        CREATE TABLE sync_v2_manifest_catalog_v35 (
          owner_id TEXT NOT NULL,
          catalog_scope TEXT NOT NULL DEFAULT 'private',
          scope TEXT NOT NULL,
          entity_id TEXT NOT NULL,
          payload_json TEXT NOT NULL,
          PRIMARY KEY (owner_id, catalog_scope, scope, entity_id)
        )
      ''');
      await customStatement('''
        INSERT INTO sync_v2_manifest_catalog_v35
          (owner_id, catalog_scope, scope, entity_id, payload_json)
        SELECT owner_id, 'private', scope, entity_id, payload_json
        FROM sync_v2_manifest_catalog
      ''');
      await customStatement('DROP TABLE sync_v2_manifest_catalog');
      await customStatement(
        'ALTER TABLE sync_v2_manifest_catalog_v35 RENAME TO sync_v2_manifest_catalog',
      );
    }

    final tombstoneCols = await customSelect(
      'PRAGMA table_info(sync_v2_tombstones)',
    ).get();
    if (!tombstoneCols.any((c) => c.read<String>('name') == 'catalog_scope')) {
      await customStatement('''
        CREATE TABLE sync_v2_tombstones_v35 (
          owner_id TEXT NOT NULL,
          catalog_scope TEXT NOT NULL DEFAULT 'private',
          scope TEXT NOT NULL,
          entity_id TEXT NOT NULL,
          revision INTEGER NOT NULL CHECK (revision >= 0),
          PRIMARY KEY (owner_id, catalog_scope, scope, entity_id)
        )
      ''');
      await customStatement('''
        INSERT INTO sync_v2_tombstones_v35
          (owner_id, catalog_scope, scope, entity_id, revision)
        SELECT owner_id, 'private', scope, entity_id, revision
        FROM sync_v2_tombstones
      ''');
      await customStatement('DROP TABLE sync_v2_tombstones');
      await customStatement(
        'ALTER TABLE sync_v2_tombstones_v35 RENAME TO sync_v2_tombstones',
      );
    }

    final libCols = await customSelect(
      'PRAGMA table_info(library_changes)',
    ).get();
    if (!libCols.any((c) => c.read<String>('name') == 'catalog_scope')) {
      await customStatement('''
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
      await customStatement('''
        INSERT INTO library_changes_v35
          (owner_id, catalog_scope, field, entity_id, value, revision, op_id, pending)
        SELECT owner_id, 'private', field, entity_id, value, revision, op_id, pending
        FROM library_changes
      ''');
      await customStatement('DROP TABLE library_changes');
      await customStatement(
        'ALTER TABLE library_changes_v35 RENAME TO library_changes',
      );
    }
  }

  Future<void> _seedLibraryChange(
    String owner,
    String field,
    String id,
    String value,
  ) => customStatement(
    'INSERT OR IGNORE INTO library_changes (owner_id, field, entity_id, value, revision, op_id, pending) VALUES (?, ?, ?, ?, 1, ?, 1)',
    [owner, field, id, value, const Uuid().v4()],
  );

  Future<void> _createSyncPreferenceSchema() => customStatement('''
    CREATE TABLE IF NOT EXISTS sync_preferences (
      owner_id TEXT NOT NULL,
      project_id TEXT NOT NULL,
      enabled INTEGER NOT NULL CHECK (enabled IN (0, 1)),
      PRIMARY KEY (owner_id, project_id)
    )
  ''');

  Future<void> _createDictionarySchema() => customStatement('''
    CREATE TABLE IF NOT EXISTS dictionary_words (
      word TEXT NOT NULL PRIMARY KEY,
      payload_json TEXT NOT NULL,
      cached_at_ms INTEGER NOT NULL,
      last_lookup_at_ms INTEGER NOT NULL
    )
  ''');

  Future<void> _createFolderImportChoicesSchema() => customStatement('''
    CREATE TABLE IF NOT EXISTS folder_import_choices (
      owner_id TEXT NOT NULL,
      binding_id TEXT NOT NULL,
      relative_path TEXT NOT NULL,
      kind TEXT NOT NULL,
      selection TEXT NOT NULL,
      PRIMARY KEY (owner_id, binding_id, relative_path, kind)
    )
  ''');

  Future<void> _createPlaybackHistoryVisibilitySchema() => customStatement('''
    CREATE TABLE IF NOT EXISTS playback_history_hidden (
      owner_id TEXT NOT NULL,
      material_id TEXT NOT NULL,
      PRIMARY KEY (owner_id, material_id),
      FOREIGN KEY (owner_id, material_id)
        REFERENCES materials (owner_id, id) ON DELETE CASCADE
    )
  ''');

  Future<void> _createStandaloneSubtitleFilesSchema() async {
    await customStatement('''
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
    await customStatement('''
      CREATE INDEX IF NOT EXISTS standalone_subtitle_binding_path
      ON standalone_subtitle_files (owner_id, binding_id, relative_path)
    ''');
  }

  Future<void> _ensureStandaloneSubtitleSourceColumn() async {
    final columns = await customSelect(
      'PRAGMA table_info(standalone_subtitle_files)',
    ).get();
    if (columns.any((row) => row.read<String>('name') == 'is_source')) return;
    await customStatement(
      'ALTER TABLE standalone_subtitle_files ADD COLUMN is_source INTEGER NOT NULL DEFAULT 0 CHECK (is_source IN (0, 1))',
    );
    await customStatement('''
      UPDATE standalone_subtitle_files SET is_source = 1
      WHERE EXISTS (
        SELECT 1 FROM playlists
        WHERE playlists.owner_id = standalone_subtitle_files.owner_id
          AND playlists.source_binding_id = standalone_subtitle_files.binding_id
      )
    ''');
  }

  Future<void> _createWordBankSchema() => customStatement('''
    CREATE TABLE IF NOT EXISTS dictionary_saved_words (
      word TEXT NOT NULL PRIMARY KEY,
      payload_json TEXT NOT NULL,
      saved_at_ms INTEGER NOT NULL,
      revision INTEGER NOT NULL DEFAULT 0,
      pending INTEGER NOT NULL DEFAULT 0,
      op_id TEXT NOT NULL DEFAULT ''
    )
  ''');

  Future<void> _createRemoteWordContextSchema() => customStatement('''
    CREATE TABLE IF NOT EXISTS dictionary_remote_context_projections (
      owner_id TEXT NOT NULL,
      material_id TEXT NOT NULL,
      subtitle_version TEXT NOT NULL,
      input_key TEXT NOT NULL,
      payload_json TEXT NOT NULL,
      PRIMARY KEY (owner_id, material_id)
    )
  ''');

  Future<void> _createDictionaryContextSchema() async {
    await customStatement('''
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
    await customStatement(
      'CREATE INDEX IF NOT EXISTS dictionary_word_contexts_lookup '
      'ON dictionary_word_contexts (owner_id, word, created_at_ms, context_id)',
    );
    await customStatement('''
      CREATE TABLE IF NOT EXISTS dictionary_context_scan_state (
        owner_id TEXT NOT NULL PRIMARY KEY,
        source_revision INTEGER NOT NULL DEFAULT 0,
        processed_revision INTEGER NOT NULL DEFAULT -1
      )
    ''');
    await customStatement('''
      CREATE TRIGGER IF NOT EXISTS subtitle_tracks_context_insert
      AFTER INSERT ON subtitle_tracks BEGIN
        INSERT INTO dictionary_context_scan_state (owner_id, source_revision, processed_revision)
        VALUES (NEW.owner_id, 1, 0)
        ON CONFLICT(owner_id) DO UPDATE SET source_revision = source_revision + 1;
      END
    ''');
    await customStatement('''
      CREATE TRIGGER IF NOT EXISTS subtitle_tracks_context_update
      AFTER UPDATE ON subtitle_tracks BEGIN
        INSERT INTO dictionary_context_scan_state (owner_id, source_revision, processed_revision)
        VALUES (NEW.owner_id, 1, 0)
        ON CONFLICT(owner_id) DO UPDATE SET source_revision = source_revision + 1;
      END
    ''');
    await customStatement('''
      CREATE TRIGGER IF NOT EXISTS subtitle_tracks_context_delete
      AFTER DELETE ON subtitle_tracks BEGIN
        INSERT INTO dictionary_context_scan_state (owner_id, source_revision, processed_revision)
        VALUES (OLD.owner_id, 1, 0)
        ON CONFLICT(owner_id) DO UPDATE SET source_revision = source_revision + 1;
      END
    ''');
    await customStatement('''
      CREATE TRIGGER IF NOT EXISTS subtitle_cues_context_insert
      AFTER INSERT ON subtitle_cues BEGIN
        INSERT INTO dictionary_context_scan_state (owner_id, source_revision, processed_revision)
        VALUES (NEW.owner_id, 1, 0)
        ON CONFLICT(owner_id) DO UPDATE SET source_revision = source_revision + 1;
      END
    ''');
    await customStatement('''
      CREATE TRIGGER IF NOT EXISTS subtitle_cues_context_update
      AFTER UPDATE ON subtitle_cues BEGIN
        INSERT INTO dictionary_context_scan_state (owner_id, source_revision, processed_revision)
        VALUES (NEW.owner_id, 1, 0)
        ON CONFLICT(owner_id) DO UPDATE SET source_revision = source_revision + 1;
      END
    ''');
    await customStatement('''
      CREATE TRIGGER IF NOT EXISTS subtitle_cues_context_delete
      AFTER DELETE ON subtitle_cues BEGIN
        INSERT INTO dictionary_context_scan_state (owner_id, source_revision, processed_revision)
        VALUES (OLD.owner_id, 1, 0)
        ON CONFLICT(owner_id) DO UPDATE SET source_revision = source_revision + 1;
      END
    ''');
    await customStatement('''
      INSERT OR IGNORE INTO dictionary_context_scan_state
        (owner_id, source_revision, processed_revision)
      SELECT DISTINCT owner_id, 1, 0 FROM subtitle_tracks
    ''');
  }

  Future<void> _upgradeWordBankSchema() async {
    await customStatement(
      'ALTER TABLE dictionary_saved_words ADD COLUMN revision INTEGER NOT NULL DEFAULT 0',
    );
    await customStatement(
      'ALTER TABLE dictionary_saved_words ADD COLUMN pending INTEGER NOT NULL DEFAULT 2',
    );
    await customStatement(
      "ALTER TABLE dictionary_saved_words ADD COLUMN op_id TEXT NOT NULL DEFAULT ''",
    );
    await customStatement(
      'UPDATE dictionary_saved_words SET op_id = lower(hex(randomblob(16)))',
    );
  }

  Future<void> _createSubtitleSchema() async {
    await customStatement('''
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
    await customStatement('''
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
    await customStatement('''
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
    await customStatement(
      'CREATE INDEX subtitle_cues_timeline '
      'ON subtitle_cues (owner_id, track_id, start_ms, end_ms)',
    );
  }

  Future<void> _createBookmarkSchema() async {
    await customStatement('''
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
    await customStatement('''
      CREATE UNIQUE INDEX bookmarks_active_anchor
      ON bookmarks (owner_id, material_id, track_id, track_revision, cue_id)
      WHERE deleted_at_ms IS NULL
    ''');
    await customStatement(
      'CREATE INDEX bookmarks_material_created '
      'ON bookmarks (owner_id, material_id, created_at_ms DESC)',
    );
  }

  Future<void> _createSyncSchema() async {
    await customStatement('''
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
    await customStatement('''
      CREATE INDEX IF NOT EXISTS sync_outbox_due
      ON sync_outbox (owner_id, state, next_retry_at_ms, created_at_ms)
    ''');
    await customStatement('''
      CREATE INDEX IF NOT EXISTS sync_outbox_entity
      ON sync_outbox (owner_id, entity_type, entity_id, state)
    ''');
    await customStatement('''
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

  Future<void> _addProgressDispatchFence() async {
    final columns = await customSelect('PRAGMA table_info(sync_outbox)').get();
    if (!columns.any(
      (row) => row.read<String>('name') == 'first_dispatched_at_ms',
    )) {
      await customStatement(
        'ALTER TABLE sync_outbox ADD COLUMN first_dispatched_at_ms INTEGER',
      );
    }
    // Existing rows have no reliable dispatch history. Freeze every historical
    // progress payload conservatively; new operations start with a NULL fence.
    await customStatement('''
      UPDATE sync_outbox SET first_dispatched_at_ms = updated_at_ms
      WHERE entity_type = 'progress' AND first_dispatched_at_ms IS NULL
    ''');
  }

  Future<void> _createProgressSchema() async {
    await customStatement('''
      CREATE TABLE IF NOT EXISTS progress_device_identity (
        owner_id TEXT NOT NULL PRIMARY KEY,
        device_id TEXT NOT NULL UNIQUE
      )
    ''');
    await customStatement('''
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
    await customStatement('''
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
    await customStatement('''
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
    await customStatement('''
      CREATE INDEX IF NOT EXISTS progress_conflicts_open
      ON progress_conflicts (owner_id, material_id, resolved_at_ms)
    ''');
    await customStatement('''
      CREATE INDEX IF NOT EXISTS progress_outbox_due
      ON sync_outbox (owner_id, entity_type, state, next_retry_at_ms, created_at_ms)
    ''');
  }

  Future<void> _createPlaybackResumeSchema({bool backfill = false}) async {
    await customStatement('''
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
    await customStatement('''
      CREATE INDEX IF NOT EXISTS playback_resume_recent
      ON playback_resume_state (owner_id, last_played_at_ms DESC, updated_at_ms DESC)
    ''');
    if (backfill) {
      await customStatement('''
        INSERT OR IGNORE INTO playback_resume_state
          (owner_id, material_id, position_ms, state, device_id, session_id,
           sequence, base_revision, sync_state, last_played_at_ms, updated_at_ms)
        SELECT owner_id, material_id, position_ms, state, device_id, session_id,
               sequence, revision, 'synced', updated_at_ms, updated_at_ms
        FROM playback_progress
      ''');
    }
  }

  Future<void> _createFolderLibrarySchema() async {
    await customStatement('''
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
    await customStatement('''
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
    await customStatement('''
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
    await customStatement('''
      CREATE INDEX IF NOT EXISTS folder_source_rename_candidates
      ON folder_source_entries (owner_id, binding_id, content_sha256, present)
    ''');
  }

  Future<void> _backfillMaterialSyncOperations() async {
    final rows = await customSelect('''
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
      final existingOperations = await customSelect(
        '''SELECT 1 FROM sync_outbox
           WHERE owner_id = ? AND entity_type = 'material' AND entity_id = ? LIMIT 1''',
        variables: [
          Variable.withString(ownerId),
          Variable.withString(materialId),
        ],
      ).get();
      if (existingOperations.isNotEmpty) continue;
      await customStatement(
        '''
        INSERT OR IGNORE INTO material_sync_state
          (owner_id, material_id, state, last_error, last_synced_at_ms)
        VALUES (?, ?, 'localReady', NULL, NULL)
      ''',
        [ownerId, materialId],
      );
      await customStatement(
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

  Future<void> _backfillSubtitleSyncOperations() async {
    final rows = await customSelect('''
      SELECT DISTINCT owner_id, material_id FROM subtitle_tracks
      WHERE is_selected = 1
    ''').get();
    final nowMs = DateTime.now().millisecondsSinceEpoch;
    for (final row in rows) {
      await SubtitleOutboxEntry.enqueue(
        this,
        ownerId: row.read<String>('owner_id'),
        materialId: row.read<String>('material_id'),
        nowMs: nowMs,
      );
    }
  }
}
