import 'dart:io';

import 'package:drift/drift.dart' show driftRuntimeOptions;
import 'package:english_learning_player/core/db/account_database_service.dart';
import 'package:english_learning_player/core/account/account_scope.dart';
import 'package:english_learning_player/core/files/app_media_store.dart';
import 'package:english_learning_player/core/sync/sync_contracts.dart';
import 'package:english_learning_player/features/subtitles/data/sqlite_standalone_subtitle_file_store.dart';
import 'package:english_learning_player/features/library/data/sqlite_material_repository.dart';
import 'package:english_learning_player/core/files/audio_import_source.dart';
import 'package:english_learning_player/features/library/services/audio_import_service.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;

  test('schema v27 adds source filename without losing materials', () async {
    final root = await Directory.systemTemp.createTemp('elp-source-name-v27-');
    addTearDown(() => root.delete(recursive: true));
    final scope = AccountScope('source-name-v27-owner');
    final storage = AccountDatabaseService(supportDirectory: root);
    var database = await storage.open(scope);
    var repository = SqliteMaterialRepository(scope: scope, database: database);
    final previous =
        (await AudioImportService(
              repository: repository,
              mediaStore: AppMediaStore(storage: storage, scope: scope),
            ).importAudio(
              AudioImportSource(
                sourceKey: 'pre-v28-source',
                name: 'original-name.m4a',
                openRead: () => Stream.value([1, 2, 3]),
              ),
            ))
            .material;
    await database.customStatement(
      'ALTER TABLE materials DROP COLUMN source_file_name',
    );
    await database.customStatement('PRAGMA user_version = 27');
    await repository.close();

    database = await storage.open(scope);
    repository = SqliteMaterialRepository(scope: scope, database: database);
    addTearDown(repository.close);
    final migrated = (await repository.listMaterials()).single;
    expect(migrated.id, previous.id);
    expect(migrated.title, 'original-name');
    expect(migrated.sourceFileName, isNull);

    final added =
        (await AudioImportService(
              repository: repository,
              mediaStore: AppMediaStore(storage: storage, scope: scope),
            ).importAudio(
              AudioImportSource(
                sourceKey: 'post-v28-source',
                name: 'new-original.m4a',
                openRead: () => Stream.value([4, 5, 6]),
              ),
            ))
            .material;
    expect(added.sourceFileName, 'new-original.m4a');
    expect(
      (await repository.listMaterials())
          .singleWhere((m) => m.id == added.id)
          .sourceFileName,
      'new-original.m4a',
    );
  });

  test(
    'schema v20 adds persistent media duration without losing materials',
    () async {
      final root = await Directory.systemTemp.createTemp('elp-duration-v20-');
      addTearDown(() => root.delete(recursive: true));
      final scope = AccountScope('duration-migration-owner');
      final storage = AccountDatabaseService(supportDirectory: root);
      var database = await storage.open(scope);
      var repository = SqliteMaterialRepository(
        scope: scope,
        database: database,
      );
      final imported =
          await AudioImportService(
            repository: repository,
            mediaStore: AppMediaStore(storage: storage, scope: scope),
          ).importAudio(
            AudioImportSource(
              sourceKey: 'duration-source',
              name: 'duration.m4a',
              openRead: () => Stream.value([1, 2, 3]),
            ),
          );
      await database.customStatement(
        'ALTER TABLE materials DROP COLUMN duration_ms',
      );
      await database.customStatement(
        'ALTER TABLE materials DROP COLUMN downloaded_at_ms',
      );
      await database.customStatement('PRAGMA user_version = 20');
      await repository.close();

      database = await storage.open(scope);
      repository = SqliteMaterialRepository(scope: scope, database: database);
      addTearDown(repository.close);
      await repository.saveDuration(
        materialId: imported.material.id,
        durationMs: 1_096_000,
      );
      final restored = (await repository.listMaterials()).single;
      expect(restored.id, imported.material.id);
      expect(restored.durationMs, 1_096_000);
      expect(restored.downloadedAt, imported.material.downloadedAt);
      expect(restored.byteLength, 3);
    },
  );

  test(
    'v19 upgrade preserves local audio and the scoped catalog survives reopen',
    () async {
      final root = await Directory.systemTemp.createTemp('elp-catalog-v19-');
      addTearDown(() => root.delete(recursive: true));
      final scope = AccountScope('catalog-owner');
      final storage = AccountDatabaseService(supportDirectory: root);
      var database = await storage.open(scope);
      var repository = SqliteMaterialRepository(
        scope: scope,
        database: database,
      );
      final local =
          (await AudioImportService(
                repository: repository,
                mediaStore: AppMediaStore(storage: storage, scope: scope),
              ).importAudio(
                AudioImportSource(
                  sourceKey: 'old-file',
                  name: 'migration.m4a',
                  openRead: () => Stream.value([1, 2, 3]),
                ),
              ))
              .material;
      await database.customStatement('DROP TABLE cloud_material_catalog');
      await database.customStatement('DROP TABLE offline_download_requests');
      await database.customStatement('PRAGMA user_version = 19');
      await repository.close();

      database = await storage.open(scope);
      repository = SqliteMaterialRepository(scope: scope, database: database);
      final digest = 'a' * 64;
      final cloud = CloudMaterialMetadata(
        materialId: 'cloud-lesson',
        title: 'Cloud lesson',
        assetId: 'cloud-asset',
        sha256: digest,
        byteLength: 10,
        mediaType: 'audio/mp4',
        storagePath: 'users/${scope.ownerId}/assets/cloud-asset/$digest',
        opId: 'publish',
        payloadHash: digest,
      );
      await repository.replaceCloudCatalog([cloud]);
      expect(await repository.pendingOfflineDownloads(), isEmpty);
      await repository.requestOfflineDownload(cloud);
      await repository.close();

      database = await storage.open(scope);
      repository = SqliteMaterialRepository(scope: scope, database: database);
      addTearDown(repository.close);
      final items = await repository.listMaterials();
      expect(
        items.singleWhere((item) => item.id == local.id).hasOfflineAudio,
        isTrue,
      );
      expect(
        items
            .singleWhere((item) => item.id == cloud.materialId)
            .hasOfflineAudio,
        isFalse,
      );
      final other = SqliteMaterialRepository(
        scope: AccountScope('another-account'),
        database: database,
      );
      expect(await other.listMaterials(), isEmpty);
      expect(await other.readCloudMaterial(cloud.materialId), isNull);
      expect(await other.pendingOfflineDownloads(), isEmpty);
      expect(
        (await repository.pendingOfflineDownloads()).single.sha256,
        digest,
      );
      await repository.replaceCloudCatalog([]);
      expect(await repository.pendingOfflineDownloads(), isEmpty);
      expect((await repository.listMaterials()).single.id, local.id);
      expect(
        await database.customSelect('PRAGMA foreign_key_check').get(),
        isEmpty,
      );
    },
  );

  test(
    'schema v15 migration adds standalone SRT storage without data loss',
    () async {
      final root = await Directory.systemTemp.createTemp(
        'elp-srt-v15-migration-',
      );
      final scope = AccountScope('srt-v15-migration');
      final storage = AccountDatabaseService(supportDirectory: root);
      var database = await storage.open(scope);
      var repository = SqliteMaterialRepository(
        scope: scope,
        database: database,
      );
      final material =
          (await AudioImportService(
                repository: repository,
                mediaStore: AppMediaStore(storage: storage, scope: scope),
              ).importAudio(
                AudioImportSource(
                  sourceKey: 'migration-source',
                  name: 'migration.m4a',
                  openRead: () => Stream.value([1, 2, 3]),
                ),
              ))
              .material;

      await database.customStatement('DROP TABLE standalone_subtitle_files');
      await database.customStatement('PRAGMA user_version = 15');
      await repository.close();

      database = await storage.open(scope);
      repository = SqliteMaterialRepository(scope: scope, database: database);
      addTearDown(() async {
        await repository.close();
        await root.delete(recursive: true);
      });

      expect((await repository.listMaterials()).single.id, material.id);
      expect(
        await SqliteStandaloneSubtitleFileStore(
          scope,
          database,
        ).listStandaloneSubtitleFiles(),
        isEmpty,
      );
      expect(
        await database.customSelect('PRAGMA foreign_key_check').get(),
        isEmpty,
      );
    },
  );

  test('schema v14 migration preserves materials and accepts WebM', () async {
    final root = await Directory.systemTemp.createTemp('elp-media-migration-');
    final scope = AccountScope('media-migration-test');
    final storage = AccountDatabaseService(supportDirectory: root);
    var database = await storage.open(scope);
    var repository = SqliteMaterialRepository(scope: scope, database: database);
    final material =
        (await AudioImportService(
              repository: repository,
              mediaStore: AppMediaStore(storage: storage, scope: scope),
            ).importAudio(
              AudioImportSource(
                sourceKey: 'lesson-source',
                name: 'lesson.m4a',
                openRead: () => Stream.value([1, 2, 3]),
              ),
            ))
            .material;

    await database.customStatement('PRAGMA foreign_keys = OFF');
    await database.transaction(() async {
      await database.customStatement('''
        CREATE TABLE media_assets_v14 (
          owner_id TEXT NOT NULL,
          id TEXT NOT NULL,
          sha256 TEXT NOT NULL,
          byte_length INTEGER NOT NULL CHECK (byte_length > 0),
          media_type TEXT NOT NULL CHECK (
            media_type IN ('audio/mpeg', 'audio/mp4')
          ),
          relative_path TEXT NOT NULL,
          created_at_ms INTEGER NOT NULL,
          PRIMARY KEY (owner_id, id),
          UNIQUE (owner_id, sha256)
        )
      ''');
      await database.customStatement('''
        INSERT INTO media_assets_v14
        SELECT owner_id, id, sha256, byte_length, media_type,
               relative_path, created_at_ms
        FROM media_assets
      ''');
      await database.customStatement('DROP TABLE media_assets');
      await database.customStatement(
        'ALTER TABLE media_assets_v14 RENAME TO media_assets',
      );
    });
    await database.customStatement('PRAGMA user_version = 14');
    await database.customStatement('PRAGMA foreign_keys = ON');
    await repository.close();

    database = await storage.open(scope);
    repository = SqliteMaterialRepository(scope: scope, database: database);
    addTearDown(() async {
      await repository.close();
      await root.delete(recursive: true);
    });

    expect((await repository.listMaterials()).single.id, material.id);
    expect(
      await database.customSelect('PRAGMA foreign_key_check').get(),
      isEmpty,
    );
    await database.customStatement(
      '''
      INSERT INTO media_assets
        (owner_id, id, sha256, byte_length, media_type, relative_path,
         created_at_ms)
      VALUES (?, ?, ?, ?, ?, ?, ?)
    ''',
      [
        scope.ownerId,
        'webm-asset',
        'a' * 64,
        4,
        'video/webm',
        'media/${scope.storageKey}/webm-asset.webm',
        1,
      ],
    );
    expect(
      (await database
              .customSelect(
                "SELECT media_type FROM media_assets WHERE id = 'webm-asset'",
              )
              .getSingle())
          .read<String>('media_type'),
      'video/webm',
    );
  });
}
