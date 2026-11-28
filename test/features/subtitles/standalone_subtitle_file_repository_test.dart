import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:drift/drift.dart' show driftRuntimeOptions;
import 'package:english_learning_player/core/db/account_database_service.dart';
import 'package:english_learning_player/core/db/account_scope.dart';
import 'package:english_learning_player/features/library/data/sqlite_material_repository.dart';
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
}
