import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:drift/drift.dart' show driftRuntimeOptions;
import 'package:english_learning_player/core/db/account_database_service.dart';
import 'package:english_learning_player/core/db/account_scope.dart';
import 'package:english_learning_player/features/library/data/sqlite_material_repository.dart';
import 'package:english_learning_player/features/subtitles/domain/standalone_subtitle_file.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;

  test(
    'SRT source files are path-scoped, idempotent, and account isolated',
    () async {
      final root = await Directory.systemTemp.createTemp('elp-standalone-srt-');
      final storage = AccountDatabaseService(supportDirectory: root);
      final scopeA = AccountScope('srt-owner-a');
      final scopeB = AccountScope('srt-owner-b');
      final dbA = await storage.open(scopeA);
      final dbB = await storage.open(scopeB);
      final a = SqliteMaterialRepository(scope: scopeA, database: dbA);
      final b = SqliteMaterialRepository(scope: scopeB, database: dbB);
      addTearDown(() async {
        await a.close();
        await b.close();
        await root.delete(recursive: true);
      });

      final firstBytes = [1, 2, 3];
      final first = await a.importFolderSubtitle(
        bindingId: 'binding-a',
        relativePath: 'Week 1/lesson.srt',
        bytes: firstBytes,
        sha256: sha256.convert(firstBytes).toString(),
        nowMs: 100,
      );
      final repeated = await a.importFolderSubtitle(
        bindingId: 'binding-a',
        relativePath: 'Week 1/lesson.srt',
        bytes: firstBytes,
        sha256: sha256.convert(firstBytes).toString(),
        nowMs: 200,
      );
      final sameNameElsewhere = await a.importFolderSubtitle(
        bindingId: 'binding-a',
        relativePath: 'Week 2/lesson.srt',
        bytes: firstBytes,
        sha256: sha256.convert(firstBytes).toString(),
        nowMs: 200,
      );
      expect(repeated.id, first.id);
      expect(sameNameElsewhere.id, isNot(first.id));
      expect(await b.listStandaloneSubtitleFiles(), isEmpty);
      expect(await a.listStandaloneSubtitleFiles(), hasLength(2));

      final secondBytes = [4, 5, 6];
      final updated = await a.importFolderSubtitle(
        bindingId: 'binding-a',
        relativePath: 'Week 1/lesson.srt',
        bytes: secondBytes,
        sha256: sha256.convert(secondBytes).toString(),
        nowMs: 300,
      );
      expect(updated.id, first.id);
      expect(updated.revision, 2);
      expect(updated.originalBytes, secondBytes);
      expect(updated.isSource, isTrue);
      expect(
        await dbA
            .customSelect(
              "SELECT state FROM sync_outbox WHERE entity_type = 'standaloneSubtitle' ORDER BY created_at_ms",
            )
            .get(),
        hasLength(2),
      );
    },
  );

  test('local SRT source resists remote replacement and promotes over newer cloud revision', () async {
    final root = await Directory.systemTemp.createTemp('elp-source-srt-');
    final storage = AccountDatabaseService(supportDirectory: root);
    final scope = AccountScope('srt-owner');
    final repository = SqliteMaterialRepository(
      scope: scope,
      database: await storage.open(scope),
    );
    addTearDown(() async {
      await repository.close();
      await root.delete(recursive: true);
    });
    final localBytes = [1, 2, 3];
    final local = await repository.importFolderSubtitle(
      bindingId: 'icloud-binding',
      relativePath: 'Week 1/lesson.srt',
      bytes: localBytes,
      sha256: sha256.convert(localBytes).toString(),
      nowMs: 100,
    );
    final remoteBytes = [8, 8, 8];
    await repository.saveDownloadedStandaloneSubtitle(
      StandaloneSubtitleFile(
        ownerId: scope.ownerId,
        id: local.id,
        bindingId: local.bindingId,
        relativePath: local.relativePath,
        sha256: sha256.convert(remoteBytes).toString(),
        revision: 8,
        createdAtMs: 100,
        updatedAtMs: 800,
        originalBytes: remoteBytes,
      ),
    );
    final promoted = await repository.promoteLocalSourceVersion(
      local.id,
      minimumRevision: 9,
      updatedAtMs: 900,
    );
    expect(promoted!.revision, 9);
    expect(promoted.originalBytes, localBytes);
    expect(promoted.isSource, isTrue);
    final current = await repository.getStandaloneSubtitleFile(local.id);
    expect(current!.sha256, local.sha256);
    expect(current.revision, 9);
  });

  test(
    'schema v30 adds the local source marker without losing SRT rows',
    () async {
      final root = await Directory.systemTemp.createTemp('elp-srt-v30-');
      final storage = AccountDatabaseService(supportDirectory: root);
      final scope = AccountScope('srt-v30-owner');
      var database = await storage.open(scope);
      var repository = SqliteMaterialRepository(
        scope: scope,
        database: database,
      );
      final bytes = [1, 2, 3];
      final existing = await repository.importFolderSubtitle(
        bindingId: 'icloud-binding',
        relativePath: 'lesson.srt',
        bytes: bytes,
        sha256: sha256.convert(bytes).toString(),
        nowMs: 100,
      );
      await database.customStatement(
        '''INSERT INTO playlists
         (owner_id, id, title, source_binding_id, created_at_ms)
         VALUES (?, ?, ?, ?, ?)''',
        [scope.ownerId, 'source-playlist', 'iCloud', 'icloud-binding', 100],
      );
      await database.customStatement(
        'ALTER TABLE standalone_subtitle_files DROP COLUMN is_source',
      );
      await database.customStatement('PRAGMA user_version = 30');
      await repository.close();

      database = await storage.open(scope);
      repository = SqliteMaterialRepository(scope: scope, database: database);
      addTearDown(() async {
        await repository.close();
        await root.delete(recursive: true);
      });
      final migrated = await repository.getStandaloneSubtitleFile(existing.id);
      expect(migrated!.originalBytes, bytes);
      expect(migrated.isSource, isTrue);
      expect(
        (await database
                .customSelect('PRAGMA table_info(standalone_subtitle_files)')
                .get())
            .any((row) => row.read<String>('name') == 'is_source'),
        isTrue,
      );
    },
  );
}
