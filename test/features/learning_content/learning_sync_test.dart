import 'dart:convert';

import 'package:crypto/crypto.dart';
import 'package:english_learning_player/features/learning_content/domain/learning_document_codec.dart';

import 'dart:io';

import 'package:drift/drift.dart' show driftRuntimeOptions;
import 'package:drift/native.dart';
import 'package:english_learning_player/core/account/account_scope.dart';
import 'package:english_learning_player/core/db/local_database.dart';
import 'package:english_learning_player/core/sync/sqlite_sync_outbox.dart';
import 'package:english_learning_player/core/sync/sync_contracts.dart';
import 'package:english_learning_player/features/learning_content/data/sqlite_learning_content_repository.dart';
import 'package:english_learning_player/features/learning_content/domain/learning_document.dart';
import 'package:english_learning_player/features/learning_content/services/learning_sidecar_importer.dart';
import 'package:flutter_test/flutter_test.dart';

import 'learning_repository_test.dart'
    show seed, original, revised, count, scope;

void main() {
  driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;
  late LocalDatabase db;
  late SqliteLearningContentRepository repo;
  setUp(() async {
    db = LocalDatabase(NativeDatabase.memory());
    repo = SqliteLearningContentRepository(
      scope: scope,
      database: db,
      nowMs: () => 100,
    );
    await seed(db, scope, 'm');
  });
  tearDown(() async => db.close());

  test(
    'T-LC-04 exact basename and relative-directory match; ambiguous rejects',
    () {
      const targets = <LearningSidecarTarget>[
        (materialId: 'a', mediaPath: 'A/News.mp3'),
        (materialId: 'b', mediaPath: 'B/News.m4a'),
      ];
      expect(matchLearningSidecar('A/news.learning.json', targets), 'a');
      expect(matchLearningSidecar('B/News.learning.json', targets), 'b');
      expect(matchLearningSidecar('News.learning.json', targets), isNull);
      expect(matchLearningSidecar('A/News2.learning.json', targets), isNull);
      expect(matchLearningSidecar('A/News.json', targets), isNull);
      expect(
        matchLearningSidecar('A/News.learning.json', [
          ...targets,
          (materialId: 'c', mediaPath: 'A/News.m4a'),
        ]),
        isNull,
      );
    },
  );

  test(
    'T-LC-04 import stream bounds and enqueues exactly one durable job',
    () async {
      final importer = LearningSidecarImporter(repo);
      final bytes = original();
      Future<void> import() => importer.importForMaterial(
        materialId: 'm',
        sourceName: 'm.learning.json',
        bytes: Stream.value(bytes),
        byteLength: bytes.length,
      );
      await import();
      await import();
      expect(await count(db, 'learning_documents'), 1);
      expect(await count(db, 'sync_outbox'), 1);
      final outbox = SqliteSyncOutbox(scope: scope, db: db);
      final now = DateTime.fromMillisecondsSinceEpoch(1000);
      final operation = (await outbox.claimNext(scope.ownerId, now))!;
      expect(operation.kind, SyncOperationKind.learning);
      expect(operation.entityId, 'm');
      expect(await outbox.claimNext(scope.ownerId, now), isNull);
      await outbox.fail(
        ownerId: scope.ownerId,
        opId: operation.opId,
        code: 'firebase_http_503',
        retryable: true,
        now: now,
        retryAt: now.add(const Duration(seconds: 10)),
      );
      expect(await outbox.claimNext(scope.ownerId, now), isNull);
      final retry = (await outbox.claimNext(
        scope.ownerId,
        now.add(const Duration(seconds: 11)),
      ))!;
      expect(retry.opId, operation.opId);
      expect(retry.payloadHash, operation.payloadHash);
      await outbox.complete(scope.ownerId, retry.opId, now);
      expect(await outbox.claimNext(scope.ownerId, now), isNull);
      await expectLater(
        importer.importForMaterial(
          materialId: 'm',
          sourceName: 'm.learning.json',
          bytes: Stream.value(bytes),
          byteLength: bytes.length + 1,
        ),
        throwsA(isA<LearningValidationException>()),
      );
      await expectLater(
        importer.importForMaterial(
          materialId: 'm',
          sourceName: 'm.learning.json',
          bytes: Stream.value(List<int>.filled(maxLearningBytes + 1, 65)),
        ),
        throwsA(isA<LearningValidationException>()),
      );
      expect(await count(db, 'learning_documents'), 1);
      expect(await count(db, 'sync_outbox'), 1);
    },
  );

  test(
    'T-LC-04 outbox enqueue failure rolls back the whole publication',
    () async {
      await db.customStatement("""
      CREATE TRIGGER fail_learning BEFORE INSERT ON sync_outbox
      WHEN NEW.entity_type='learning' BEGIN SELECT RAISE(ABORT,'test rollback'); END
    """);
      await expectLater(repo.publish('m', original()), throwsA(anything));
      expect(await count(db, 'learning_documents'), 0);
      expect(await count(db, 'learning_items'), 0);
      expect(await count(db, 'learning_current'), 0);
    },
  );

  test(
    'T-LC-04 material/subtitle upload must finish before learning job',
    () async {
      await repo.publish('m', original());
      await SqliteSyncOutbox.enqueueMaterialInTransaction(
        db: db,
        ownerId: scope.ownerId,
        materialId: 'm',
        payloadJson: '{}',
        nowMs: 200,
      );
      final outbox = SqliteSyncOutbox(scope: scope, db: db);
      final now = DateTime.fromMillisecondsSinceEpoch(1000);
      final parent = (await outbox.claimNext(scope.ownerId, now))!;
      expect(parent.kind, SyncOperationKind.material);
      expect(await outbox.claimNext(scope.ownerId, now), isNull);
      await outbox.complete(scope.ownerId, parent.opId, now);
      expect(
        (await outbox.claimNext(scope.ownerId, now))!.kind,
        SyncOperationKind.learning,
      );
    },
  );

  test(
    'T-LC-04 reader cache pending survives reopen and never queues upload',
    () async {
      final origin = await repo.publish('m', original());
      final payload = (await repo.exportRevision('m', origin.documentId))!;
      final dir = await Directory.systemTemp.createTemp(
        'elp-learning-pending-',
      );
      final file = File('${dir.path}/reader.sqlite');
      var disk = LocalDatabase(NativeDatabase(file));
      addTearDown(() async {
        await disk.close();
        await dir.delete(recursive: true);
      });
      final reader = AccountScope('reader', cloudUid: scope.ownerId);
      await seed(disk, reader, 'm');
      await disk.customStatement(
        'DELETE FROM subtitle_tracks WHERE owner_id=?',
        [reader.ownerId],
      );
      var cache = SqliteLearningContentRepository(
        scope: reader,
        database: disk,
      );
      Future<bool> allowed() async => true;
      await expectLater(
        cache.cacheRemote(
          'm',
          payload,
          expectedDocumentId: origin.documentId,
          selectIfEmpty: false,
          authorized: allowed,
        ),
        throwsA(
          isA<LearningValidationException>().having(
            (e) => e.code,
            'code',
            'missingSubtitle',
          ),
        ),
      );
      await cache.rememberRemotePending(
        'm',
        payload,
        documentId: origin.documentId,
        reason: 'missingSubtitle',
        authorized: allowed,
      );
      expect(await cache.current('m'), isNull);
      expect(await count(disk, 'learning_remote_pending'), 1);
      expect(await count(disk, 'sync_outbox'), 0);
      await disk.close();
      disk = LocalDatabase(NativeDatabase(file));
      cache = SqliteLearningContentRepository(scope: reader, database: disk);
      expect(await cache.pendingRemoteBytes('m', origin.documentId), payload);
      await seed(disk, reader, 'm');
      await cache.cacheRemote(
        'm',
        payload,
        expectedDocumentId: origin.documentId,
        selectIfEmpty: false,
        authorized: allowed,
      );
      await cache.selectInitialRemoteRevision('m', [
        origin.documentId,
      ], authorized: allowed);
      expect(await count(disk, 'learning_remote_pending'), 0);
      expect(await count(disk, 'sync_outbox'), 0);
      expect(
        (await cache.current('m'))!.revision.documentId,
        origin.documentId,
      );
      await expectLater(cache.publish('m', original()), throwsStateError);
      expect(await db.customSelect('PRAGMA foreign_key_check').get(), isEmpty);
    },
  );

  test('verified remote JSON formatting preserves canonical identity and a single revision', () async {
    final first = await repo.publish('m', original());
    final canonical = (await repo.exportRevision('m', first.documentId))!;
    final formatted = utf8.encode(
      const JsonEncoder.withIndent('  ')
          .convert(jsonDecode(utf8.decode(canonical))),
    );
    expect(formatted, isNot(canonical));
    final digest = sha256.convert(formatted).toString();
    List<int> normalized(String id) => normalizeVerifiedLearningBytes(
      formatted,
      documentId: id,
      sha256Digest: digest,
      byteLength: formatted.length,
    );
    final receiver = AccountScope(
      'formatted-receiver',
      cloudUid: scope.ownerId,
    );
    await seed(db, receiver, 'm');
    final local = SqliteLearningContentRepository(
      scope: receiver,
      database: db,
    );
    await local.cacheRemote(
      'm',
      canonical,
      expectedDocumentId: first.documentId,
      selectIfEmpty: true,
      authorized: () async => true,
    );
    await local.cacheRemote(
      'm',
      normalized(first.documentId),
      expectedDocumentId: first.documentId,
      selectIfEmpty: true,
      authorized: () async => true,
    );
    expect(await local.exportRevision('m', first.documentId), canonical);
    expect((await local.history('m')).length, 1);
    expect((await local.current('m'))!.revision.documentId, first.documentId);
    await expectLater(
      local.cacheRemote(
        'm',
        formatted,
        expectedDocumentId: 'f' * 64,
        selectIfEmpty: true,
        authorized: () async => true,
      ),
      throwsA(
        isA<LearningValidationException>().having(
          (e) => e.code,
          'code',
          'documentIdMismatch',
        ),
      ),
    );
    expect(await local.exportRevision('m', first.documentId), canonical);
    expect(await repo.exportRevision('m', first.documentId), canonical);
  });

  test('T-LC-04 cache does not override selected revision; revoked consent rolls back', () async {
    final first = await repo.publish('m', original());
    final second = await repo.publish('m', revised());
    final bytes = (await repo.exportRevision('m', second.documentId))!;
    final receiver = AccountScope('receiver', cloudUid: scope.ownerId);
    await seed(db, receiver, 'm');
    final local = SqliteLearningContentRepository(
      scope: receiver,
      database: db,
    );
    final firstBytes = (await repo.exportRevision('m', first.documentId))!;
    await local.cacheRemote(
      'm',
      firstBytes,
      expectedDocumentId: first.documentId,
      selectIfEmpty: true,
      authorized: () async => true,
    );
    var checks = 0;
    await expectLater(
      local.cacheRemote(
        'm',
        bytes,
        expectedDocumentId: second.documentId,
        selectIfEmpty: true,
        authorized: () async => ++checks == 1,
      ),
      throwsA(isA<SyncFailure>()),
    );
    expect((await local.history('m')).length, 1);
    await local.cacheRemote(
      'm',
      bytes,
      expectedDocumentId: second.documentId,
      selectIfEmpty: true,
      authorized: () async => true,
    );
    await local.selectInitialRemoteRevision('m', [
      first.documentId,
      second.documentId,
    ], authorized: () async => true);
    expect((await local.current('m'))!.revision.documentId, first.documentId);
    expect((await local.history('m')).length, 2);
    expect(await count(db, 'sync_outbox'), 2);
  });

  test(
    'WP-32.3.1 current pointer protects unsent local edits and remote delete',
    () async {
      final first = await repo.publish('m', original());
      final second = await repo.publish('m', revised());
      Future<bool> allowed() async => true;
      await repo.selectCloudCurrent('m', first.documentId, authorized: allowed);
      expect((await repo.current('m'))!.revision.documentId, second.documentId);
      final outbox = SqliteSyncOutbox(scope: scope, db: db);
      final now = DateTime.fromMillisecondsSinceEpoch(1000);
      final job = (await outbox.claimNext(scope.ownerId, now))!;
      // No parallel lease for the same material, even with distinct revisions.
      expect(await outbox.claimNext(scope.ownerId, now), isNull);
      await outbox.complete(scope.ownerId, job.opId, now);
      final other = (await outbox.claimNext(scope.ownerId, now))!;
      await outbox.complete(scope.ownerId, other.opId, now);
      await repo.selectCloudCurrent('m', first.documentId, authorized: allowed);
      expect((await repo.current('m'))!.revision.documentId, first.documentId);
      await repo.observeCloudCurrentMissing('m', authorized: allowed);
      expect(await repo.current('m'), isNull);
      expect((await repo.history('m')).length, 2);
      expect(await count(db, 'learning_cloud_current'), 0);
      final restored = await repo.publish('m', original());
      expect(restored.isSelected, isTrue);
      expect(await outbox.claimNext(scope.ownerId, now), isNotNull);
    },
  );

  test(
    'WP-32.3.1 v23 migration preserves current and creates observation table',
    () async {
      final dir = await Directory.systemTemp.createTemp('elp-v23-current-');
      final file = File('${dir.path}/library.sqlite');
      var disk = LocalDatabase(NativeDatabase(file));
      addTearDown(() async {
        await disk.close();
        await dir.delete(recursive: true);
      });
      await seed(disk, scope, 'm');
      var cache = SqliteLearningContentRepository(scope: scope, database: disk);
      final doc = await cache.publish('m', original());
      await disk.customStatement('DROP TABLE learning_cloud_current');
      await disk.customStatement('PRAGMA user_version=23');
      await disk.close();
      disk = LocalDatabase(NativeDatabase(file));
      cache = SqliteLearningContentRepository(scope: scope, database: disk);
      expect((await cache.current('m'))!.revision.documentId, doc.documentId);
      expect(await count(disk, 'learning_cloud_current'), 0);
      expect(await count(disk, 'sync_outbox'), 1);
      expect(
        await disk.customSelect('PRAGMA foreign_key_check').get(),
        isEmpty,
      );
    },
  );

  test(
    'T-LC-04 v19 upgrade backfills an existing local revision only once',
    () async {
      final dir = await Directory.systemTemp.createTemp('elp-learning-v19-');
      final file = File('${dir.path}/library.sqlite');
      var disk = LocalDatabase(NativeDatabase(file));
      addTearDown(() async {
        await disk.close();
        await dir.delete(recursive: true);
      });
      await seed(disk, scope, 'm');
      final legacy = SqliteLearningContentRepository(
        scope: scope,
        database: disk,
      );
      final doc = await legacy.publish('m', original());
      await disk.customStatement(
        "DELETE FROM sync_outbox WHERE entity_type='learning'",
      );
      await disk.customStatement('DROP TABLE learning_remote_pending');
      await disk.customStatement('PRAGMA user_version=19');
      await disk.close();
      disk = LocalDatabase(NativeDatabase(file));
      expect(
        (await disk.customSelect('PRAGMA user_version').getSingle()).read<int>(
          'user_version',
        ),
        disk.schemaVersion,
      );
      final upgraded = SqliteLearningContentRepository(
        scope: scope,
        database: disk,
      );
      expect(
        (await upgraded.current('m'))!.revision.documentId,
        doc.documentId,
      );
      expect(await count(disk, 'sync_outbox'), 1);
      expect(await count(disk, 'learning_remote_pending'), 0);
      await disk.close();
      disk = LocalDatabase(NativeDatabase(file));
      expect(await count(disk, 'sync_outbox'), 1);
      expect(
        await disk.customSelect('PRAGMA foreign_key_check').get(),
        isEmpty,
      );
    },
  );
}
