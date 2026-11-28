import 'dart:io';

import 'package:drift/drift.dart' show driftRuntimeOptions;
import 'package:english_learning_player/core/db/account_database_service.dart';
import 'package:english_learning_player/core/db/account_scope.dart';
import 'package:english_learning_player/core/files/app_media_store.dart';
import 'package:english_learning_player/features/library/data/sqlite_material_repository.dart';
import 'package:english_learning_player/features/library/domain/audio_import_source.dart';
import 'package:english_learning_player/features/library/services/audio_import_service.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;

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
      expect(await repository.listStandaloneSubtitleFiles(), isEmpty);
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
