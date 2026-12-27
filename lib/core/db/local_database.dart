import 'package:drift/drift.dart';

import '../content/content_cache_schema.dart';
import '../sync/learning_outbox_entry.dart';
import 'migrations/schema_migrations_v2_to_v36.dart';
import 'review_schema.dart';
import 'schemas/core_media_schema.dart';
import 'schemas/dictionary_word_bank_schema.dart';
import 'schemas/folder_library_schema.dart';
import 'schemas/learning_content_schema.dart';
import 'schemas/subtitle_bookmark_schema.dart';
import 'schemas/sync_progress_schema.dart';
import 'schemas/sync_v3_schema.dart';
import 'word_bank_conflict_schema.dart';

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
      await createCoreMediaSchema(this);
      await createSubtitleSchema(this);
      await createBookmarkSchema(this);
      await createSyncSchema(this);
      await createProgressSchema(this);
      await createPlaybackResumeSchema(this);
      await createFolderLibrarySchema(this);
      await createSyncPreferenceSchema(this);
      await createLibraryChangesSchema(this);
      await createDictionarySchema(this);
      await createWordBankSchema(this);
      await createDictionaryContextSchema(this);
      await createStandaloneSubtitleFilesSchema(this);
      await createFolderImportChoicesSchema(this);
      await createPlaybackHistoryVisibilitySchema(this);
      await createRemoteWordContextSchema(this);
      await createCloudCatalogSchema(this);
      await createLearningContentSchema(this);
      await createLearningPendingSchema(this);
      await createLearningCloudCurrentSchema(this);
      await createIncrementalSyncSchema(this);
      await createIncrementalSyncStateSchema(this);
      await createSyncV2Schema(this);
      await createSyncV3Schema(this);
      await createPersonalLearningSchema(this);
      await createContentCacheSchema(this);
      await createWordBankConflictSchema(this);
      await createReviewSchema(this);
    },
    onUpgrade: (migrator, from, to) async {
      if (from < 2) await createSubtitleSchema(this);
      if (from < 3) await createBookmarkSchema(this);
      if (from < 4) {
        await createSyncSchema(this);
        await backfillMaterialSyncOperations(this);
      }
      if (from < 5) await createProgressSchema(this);
      if (from < 6) await createFolderLibrarySchema(this);
      if (from < 7) await transaction(() => backfillSubtitleSyncOperations(this));
      if (from < 8) await createSyncPreferenceSchema(this);
      if (from < 9) {
        await transaction(() => createLibraryChangesSchema(this, backfill: true));
      }
      if (from < 10) await createDictionarySchema(this);
      if (from < 11) await createWordBankSchema(this);
      if (from == 11) await transaction(() => upgradeWordBankSchema(this));
      if (from < 13) {
        await transaction(() => createPlaybackResumeSchema(this, backfill: true));
      }
      if (from < 14) await transaction(() => createDictionaryContextSchema(this));
      if (from < 15) await upgradeMediaAssetTypes(this);
      if (from < 16) await createStandaloneSubtitleFilesSchema(this);
      if (from < 17) await createFolderImportChoicesSchema(this);
      if (from < 18) await createPlaybackHistoryVisibilitySchema(this);
      // Both development branches used versions 19-21 independently.
      // Reconcile by schema presence rather than guessing the originating branch.
      if (from < 23) {
        await transaction(() async {
          final pending = await customSelect(
            "SELECT name FROM sqlite_master WHERE type='table' AND name='learning_remote_pending'",
          ).getSingleOrNull();
          await createRemoteWordContextSchema(this);
          await createCloudCatalogSchema(this);
          await ensureMaterialDurationColumn(this);
          await ensureMaterialDownloadedAtColumn(this);
          await createLearningContentSchema(this);
          await createLearningPendingSchema(this);
          await createPersonalLearningSchema(this);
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
      if (from < 24) await createLearningCloudCurrentSchema(this);
      if (from < 25) await createIncrementalSyncSchema(this);
      if (from < 26) await createIncrementalSyncStateSchema(this);
      if (from < 27) await ensureSyncDeltaReconciledAtColumn(this);
      if (from < 28) await ensureMaterialSourceFileNameColumn(this);
      if (from < 29) await createSyncV2Schema(this);
      if (from < 30) await transaction(() => addProgressDispatchFence(this));
      if (from < 32) await createSyncV3Schema(this);
      // Release A shipped v33 with the conflict journal only. Earlier VNext
      // candidates used v33 for the content cache instead. Both must exist.
      if (from < 34) {
        await transaction(() async {
          await createContentCacheSchema(this);
          await createWordBankConflictSchema(this);
        });
      }
      if (from < 31) await ensureStandaloneSubtitleSourceColumn(this);
      if (from < 35) await transaction(() => upgradeCatalogScopeAndV3Domains(this));
      if (from < 36) await createReviewSchema(this);
    },
    beforeOpen: (details) async {
      await customStatement('PRAGMA foreign_keys = ON');
    },
  );
}
