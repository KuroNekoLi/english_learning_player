import 'package:english_learning_player/features/library/domain/cloud_material_criteria.dart';
import 'package:english_learning_player/features/library/material_repository.dart';
import 'package:drift/native.dart';
import 'package:drift/drift.dart' show Variable;
import 'package:english_learning_player/core/db/account_scope.dart';
import 'package:english_learning_player/core/db/local_database.dart';
import 'package:english_learning_player/core/sync/progress_policy.dart';
import 'package:english_learning_player/core/sync/sync_contracts.dart';
import 'package:english_learning_player/features/progress/domain/progress_models.dart';
import 'package:english_learning_player/features/library/data/sqlite_material_repository.dart';
import 'package:english_learning_player/features/progress/data/sqlite_progress_repository.dart';
import 'package:english_learning_player/features/sync/domain/progress_snapshot.dart';
import 'package:english_learning_player/features/sync/data/sqlite_sync_v2_store.dart';
import 'package:english_learning_player/features/sync/domain/account_snapshot.dart';
import 'package:english_learning_player/features/sync/domain/sync_state.dart';
import 'package:english_learning_player/features/sync/domain/sync_v2_catalog_event.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:english_learning_player/features/sync/domain/sync_v3.dart';
import 'package:english_learning_player/features/sync/data/sqlite_sync_v3_store.dart';

void main() {
  late LocalDatabase database;
  late AccountScope scope;
  late SqliteMaterialRepository repository;
  late SqliteSyncV2Store store;

  setUp(() {
    database = LocalDatabase(NativeDatabase.memory());
    scope = AccountScope('local-profile', cloudUid: 'firebase-owner');
    repository = SqliteMaterialRepository(scope: scope, database: database);
    store = SqliteSyncV2Store(
      database: database,
      scope: scope,
      projectId: 'snapshot-test',
    );
  });

  tearDown(() => database.close());

  AccountSnapshot snapshot() => AccountSnapshot.fromDocument({
    'schemaVersion': 1,
    'epoch': 3,
    'revision': 17,
    'highWater': 17,
    'folders': [
      {
        'id': 'unit-a',
        'name': 'Unit A',
        'parentId': null,
        'libraryFields': {
          'folderName': {'revision': 2, 'opId': 'remote-folder-op'},
        },
      },
    ],
    'materials': [
      {
        'id': 'lesson-1',
        'displayName': 'Lesson One',
        'sourceFileName': 'lesson.m4a',
        'publishedAt': '2026-12-06T12:00:00Z',
        'publishedAtPrecision': 'estimated',
        'sourceChannelId': 'bbc-channel',
        'sourceChannelName': 'BBC News',
        'assetId': 'asset-1',
        'sha256': 'a' * 64,
        'byteLength': 1200,
        'mediaType': 'audio/mp4',
        'revision': 11,
        'folderIds': ['unit-a'],
        'libraryFields': {
          'materialTitle': {'revision': 4, 'opId': 'remote-title-op'},
          'materialFolders': {'revision': 5, 'opId': 'remote-move-op'},
        },
        'subtitleTracks': [
          {
            'languageTag': 'en',
            'sha256': 'b' * 64,
            'byteLength': 220,
            'revision': 2,
            'offsetMs': 0,
            'cueProjection': 'bilingual',
          },
        ],
        'learningManifest': {
          'documentId': 'learning-document',
          'sha256': 'c' * 64,
          'byteLength': 500,
        },
      },
    ],
    'standaloneSubtitles': [],
    'tombstones': [
      {'scope': 'materials', 'id': 'old-lesson', 'revision': 9},
    ],
  });

  test(
    'snapshot metadata and its high-water commit in one transaction',
    () async {
      final before = await store.read();
      expect(before, isNull);

      await repository.applyAccountSnapshot(
        projectId: 'snapshot-test',
        snapshot: snapshot(),
        initializedAtMs: 100,
      );

      final catalog = await repository.cloudCatalog();
      expect(catalog, hasLength(1));
      expect(catalog.single.materialId, 'lesson-1');
      expect(catalog.single.title, 'Lesson One');
      expect(catalog.single.publishedAt, DateTime.utc(2026, 12, 6, 12));
      expect(catalog.single.sourceChannelName, 'BBC News');
      final material = (await repository.listMaterials()).single;
      expect(material.cloudSubtitleLanguages, ['en']);
      expect(material.hasCloudLearning, isTrue);
      expect(material.subtitleTracks, isEmpty);
      expect(
        (await repository.listMaterials()).single.publishedAt,
        DateTime.utc(2026, 12, 6, 12),
      );
      expect(
        catalog.single.storagePath,
        contains('firebase-owner/assets/asset-1'),
      );
      final state = await store.read();
      expect(state?.epoch, 3);
      expect(state?.catalogRevision, 17);
      expect(
        store.matches(
          state!,
          const SyncState(
            epoch: 3,
            catalogRevision: 17,
            progressRevision: 0,
            wordBankRevision: 0,
            catalogReady: true,
            progressReady: true,
          ),
        ),
        isTrue,
      );
      final manifests = await database
          .customSelect(
            'SELECT scope, entity_id FROM sync_v2_manifest_catalog ORDER BY scope',
          )
          .get();
      expect(manifests.map((row) => row.read<String>('scope')), [
        'learning',
        'subtitles',
      ]);
      final tombstones = await database
          .customSelect('SELECT entity_id, revision FROM sync_v2_tombstones')
          .getSingle();
      expect(tombstones.read<String>('entity_id'), 'old-lesson');
      expect(tombstones.read<int>('revision'), 9);
    },
  );

  test('invalid snapshot cannot initialize its cursor', () async {
    expect(
      () => AccountSnapshot.fromDocument({
        'schemaVersion': 1,
        'epoch': 1,
        'revision': 1,
        'highWater': 1,
        'folders': [],
        'materials': [
          {
            'id': 'bad',
            'displayName': 'Bad',
            'sourceFileName': null,
            'assetId': 'asset',
            'sha256': 'invalid',
            'byteLength': 1,
            'mediaType': 'audio/mp4',
            'revision': 1,
            'folderIds': [],
            'subtitleTracks': [],
            'learningManifest': null,
          },
        ],
        'standaloneSubtitles': [],
        'tombstones': [],
      }),
      throwsA(isA<Exception>()),
    );
    expect(await store.read(), isNull);
    expect(await repository.cloudCatalog(), isEmpty);
  });

  test(
    'sparse progress imports only present entries and preserves local outbox',
    () async {
      await repository.applyAccountSnapshot(
        projectId: 'snapshot-test',
        snapshot: snapshot(),
        initializedAtMs: 100,
      );
      final progress = SqliteProgressRepository(scope: scope, db: database);
      await progress.recordCheckpoint(
        stream: (
          ownerId: scope.ownerId,
          materialId: 'lesson-1',
          deviceId: 'local-device',
          sessionId: 'local-session',
        ),
        positionMs: 99,
        state: CheckpointState.paused,
        nowMs: 110,
      );
      final queuedBefore =
          (await database
                  .customSelect(
                    "SELECT COUNT(*) AS count FROM sync_outbox WHERE entity_type = 'progress'",
                  )
                  .getSingle())
              .read<int>('count');
      expect(queuedBefore, 1);

      await progress.applySparseProgressSnapshot(
        projectId: 'snapshot-test',
        epoch: 3,
        snapshot: SparseProgressSnapshot(
          epoch: 3,
          revision: 2,
          entries: [
            CanonicalProgress(
              checkpoint: ProgressCheckpoint(
                stream: (
                  ownerId: scope.cloudUid,
                  materialId: 'lesson-1',
                  deviceId: 'remote-device',
                  sessionId: 'remote-session',
                ),
                positionMs: 800,
                state: CheckpointState.paused,
                sequence: 4,
                baseRevision: 2,
              ),
              revision: 2,
            ),
          ],
        ),
        nowMs: 120,
      );

      expect((await progress.canonical('lesson-1'))?.revision, 2);
      final queuedAfter =
          (await database
                  .customSelect(
                    "SELECT COUNT(*) AS count FROM sync_outbox WHERE entity_type = 'progress'",
                  )
                  .getSingle())
              .read<int>('count');
      expect(queuedAfter, queuedBefore);
      expect((await store.read())?.progressRevision, 2);
    },
  );

  test('new cloud delta and historical missing sync-state are visible in date retrieval', () async {
    await repository.applyAccountSnapshot(
      projectId: 'snapshot-test',
      snapshot: snapshot(),
      initializedAtMs: 100,
    );
    final channel = knownNewsChannels.entries
        .singleWhere((e) => e.value == 'CNN')
        .key;
    final digest = 'd' * 64;
    final entity = CloudMaterialMetadata(
      materialId: 'new-cnn',
      title: 'New CNN lesson',
      assetId: 'asset-cnn',
      sha256: digest,
      byteLength: 1200,
      mediaType: 'audio/mp4',
      storagePath: 'users/firebase-owner/assets/asset-cnn/$digest',
      opId: 'remote-cnn',
      payloadHash: 'e' * 64,
      publishedAt: DateTime.utc(2026, 12, 9, 3, 15),
      sourceChannelId: channel,
      sourceChannelName: 'CNN',
    );
    await repository.applySyncV2CatalogEvent(
      projectId: 'snapshot-test',
      event: SyncV2CatalogEvent(
        eventId: 'e18',
        epoch: 3,
        sequence: 18,
        scope: 'materials',
        entityId: 'new-cnn',
        operation: 'upsert',
        payload: {
          'scope': 'materials',
          'id': 'new-cnn',
          'operation': 'upsert',
          'entity': entity.toFirestoreDocument(scope.cloudUid),
        },
      ),
      nowMs: 200,
    );
    Future<void> visible() async {
      final items = await repository.listMaterials();
      final matches = CloudMaterialCriteria.relative(
        {channel},
        CloudMaterialPeriod.today,
        DateTime.utc(2026, 12, 9, 6),
      ).apply(items, scope.ownerId);
      expect(matches.map((m) => m.id), ['new-cnn']);
      expect(matches.single.status, MaterialStatus.cloudReady);
      expect((await store.read())?.catalogRevision, 18);
    }

    Future<int> stateCount() async =>
        (await database
                .customSelect(
                  "SELECT count(*) AS n FROM material_sync_state WHERE owner_id = ? AND material_id = 'new-cnn' AND state = 'cloudReady'",
                  variables: [Variable.withString(scope.ownerId)],
                )
                .getSingle())
            .read<int>('n');
    expect(await stateCount(), 1);
    await visible();
    // Reproduce the already-acknowledged historical delta bug.
    await database.customStatement(
      "DELETE FROM material_sync_state WHERE owner_id = ? AND material_id = 'new-cnn'",
      [scope.ownerId],
    );
    expect(await stateCount(), 0);
    await visible();
    expect(await stateCount(), 1);
    // Existing local states must not be overwritten.
    await database.customStatement(
      "UPDATE material_sync_state SET state = 'uploading' WHERE owner_id = ? AND material_id = 'new-cnn'",
      [scope.ownerId],
    );
    expect(
      (await repository.listMaterials())
          .singleWhere((m) => m.id == 'new-cnn')
          .status,
      MaterialStatus.uploading,
    );
  });

  test('delete delta preserves local material, advances once, and rejects sequence gaps', () async {
    await repository.applyAccountSnapshot(
      projectId: 'snapshot-test',
      snapshot: snapshot(),
      initializedAtMs: 100,
    );
    const deletion = SyncV2CatalogEvent(
      eventId: 'e18',
      epoch: 3,
      sequence: 18,
      scope: 'materials',
      entityId: 'lesson-1',
      operation: 'delete',
      payload: {'scope': 'materials', 'id': 'lesson-1', 'operation': 'delete'},
    );
    await repository.applySyncV2CatalogEvent(
      projectId: 'snapshot-test',
      event: deletion,
      nowMs: 200,
    );
    expect(await repository.cloudCatalog(), isEmpty);
    final localMaterial = await database
        .customSelect(
          "SELECT id FROM materials WHERE owner_id = ? AND id = 'lesson-1'",
          variables: [Variable.withString(scope.ownerId)],
        )
        .getSingleOrNull();
    expect(localMaterial, isNotNull);
    expect((await store.read())?.catalogRevision, 18);

    expect(
      await repository.applySyncV2CatalogEvent(
        projectId: 'snapshot-test',
        event: deletion,
        nowMs: 210,
      ),
      isNull,
    );
    await expectLater(
      repository.applySyncV2CatalogEvent(
        projectId: 'snapshot-test',
        event: const SyncV2CatalogEvent(
          eventId: 'e20',
          epoch: 3,
          sequence: 20,
          scope: 'materials',
          entityId: 'lesson-2',
          operation: 'delete',
          payload: {
            'scope': 'materials',
            'id': 'lesson-2',
            'operation': 'delete',
          },
        ),
        nowMs: 220,
      ),
      throwsA(isA<Exception>()),
    );
    expect((await store.read())?.catalogRevision, 18);
  });

  test(
    'legacy prefixed library journal entity ID remains replayable',
    () async {
      await repository.applyAccountSnapshot(
        projectId: 'snapshot-test',
        snapshot: snapshot(),
        initializedAtMs: 100,
      );
      await repository.applySyncV2CatalogEvent(
        projectId: 'snapshot-test',
        event: const SyncV2CatalogEvent(
          eventId: 'e18-library-legacy',
          epoch: 3,
          sequence: 18,
          scope: 'library',
          entityId: 'materialFolders_lesson-1',
          operation: 'upsert',
          payload: {
            'scope': 'library',
            'id': 'materialFolders_lesson-1',
            'operation': 'upsert',
            'entity': {
              'field': 'materialFolders',
              'entityId': 'lesson-1',
              'value': '[]',
              'revision': 6,
              'opId': 'legacy-folder-op',
            },
          },
        ),
        nowMs: 200,
      );
      final row = await database
          .customSelect(
            "SELECT value FROM library_changes WHERE field = 'materialFolders' AND entity_id = 'lesson-1'",
          )
          .getSingle();
      expect(row.read<String>('value'), '[]');
      expect((await store.read())?.catalogRevision, 18);
    },
  );

  test(
    'library materialDeleted upsert removes cloud catalog membership',
    () async {
      await repository.applyAccountSnapshot(
        projectId: 'snapshot-test',
        snapshot: snapshot(),
        initializedAtMs: 100,
      );
      await repository.applySyncV2CatalogEvent(
        projectId: 'snapshot-test',
        event: const SyncV2CatalogEvent(
          eventId: 'e18-library-delete',
          epoch: 3,
          sequence: 18,
          scope: 'library',
          entityId: 'lesson-1',
          operation: 'upsert',
          payload: {
            'scope': 'library',
            'entity': {
              'field': 'materialDeleted',
              'entityId': 'lesson-1',
              'value': '1',
              'revision': 18,
              'opId': 'remote-delete-op',
            },
          },
        ),
        nowMs: 200,
      );
      expect(await repository.cloudCatalog(), isEmpty);
      final localMaterial = await database
          .customSelect(
            "SELECT id FROM materials WHERE owner_id = ? AND id = 'lesson-1'",
            variables: [Variable.withString(scope.ownerId)],
          )
          .getSingleOrNull();
      expect(localMaterial, isNotNull);
      expect((await store.read())?.catalogRevision, 18);
    },
  );
  test(
    'legacy composite library keys replay without weakening identity checks',
    () async {
      await repository.applyAccountSnapshot(
        projectId: 'snapshot-test',
        snapshot: snapshot(),
        initializedAtMs: 100,
      );
      SyncV2CatalogEvent change(
        int sequence,
        String eventKey,
        String field,
        String value, {
        String owner = 'firebase-owner',
      }) => SyncV2CatalogEvent(
        eventId: 'e$sequence',
        epoch: 3,
        sequence: sequence,
        scope: 'library',
        entityId: eventKey,
        operation: 'upsert',
        payload: {
          'scope': 'library',
          'id': eventKey,
          'operation': 'upsert',
          'entity': {
            'schemaVersion': 1,
            'ownerId': owner,
            'field': field,
            'entityId': 'lesson-1',
            'value': value,
            'revision': sequence,
            'opId': 'remote-op-$sequence',
          },
        },
      );
      Future<void> apply(SyncV2CatalogEvent event) async {
        await repository.applySyncV2CatalogEvent(
          projectId: 'snapshot-test',
          event: event,
          nowMs: 200,
        );
      }

      await apply(
        change(18, 'materialTitle_lesson-1', 'materialTitle', 'Renamed'),
      );
      await apply(
        change(19, 'materialFolders_lesson-1', 'materialFolders', '["unit-a"]'),
      );
      expect((await store.read())?.catalogRevision, 19);
      for (final invalid in [
        change(20, 'materialTitle_other', 'materialTitle', 'Rejected'),
        change(20, 'materialFolders_lesson-1', 'materialTitle', 'Rejected'),
        change(
          20,
          'materialTitle_lesson-1',
          'materialTitle',
          'Rejected',
          owner: 'another-owner',
        ),
      ]) {
        await expectLater(
          apply(invalid),
          throwsA(
            isA<SyncFailure>().having(
              (e) => e.code,
              'code',
              'invalid_sync_v2_catalog_payload',
            ),
          ),
        );
        expect((await store.read())?.catalogRevision, 19);
      }
      await apply(change(20, 'lesson-1', 'materialTitle', 'Current format'));
      expect((await store.read())?.catalogRevision, 20);
      await apply(change(20, 'lesson-1', 'materialTitle', 'Current format'));
      expect((await store.read())?.catalogRevision, 20);
    },
  );
  test('V3 complete entity replacement and rollback preserve pending edits and local material', () async {
    final v3 = SqliteSyncV3Store(
          database: database,
          scope: scope,
          projectId: 'snapshot-test',
        ),
        snap = snapshot();
    await v3.commit(
      domain: SyncV3Domain.catalog,
      expected: null,
      next: (generation: 3, revision: 17),
      bootstrap: true,
      apply: () => repository.applyV3CatalogBaseline(
        projectId: 'snapshot-test',
        snapshot: snap,
        nowMs: 100,
      ),
    );
    expect(await store.read(), isNull);
    expect(
      await repository.playbackManifests('lesson-1', 'subtitles'),
      hasLength(1),
    );
    await database.customStatement(
      "UPDATE library_changes SET value='Pending title',pending=1,revision=99 WHERE owner_id=? AND field='materialTitle' AND entity_id='lesson-1'",
      [scope.ownerId],
    );
    SyncV3Event event(int seq, String op, Map<String, Object?>? record) =>
        SyncV3Event(
          domain: SyncV3Domain.catalog,
          generation: 3,
          sequence: seq,
          scope: 'materials',
          id: 'lesson-1',
          operation: op,
          payload: {'scope': 'materials', 'id': 'lesson-1', 'record': record},
        );
    final replacement = {
      ...snap.materials.single,
      'displayName': 'Updated',
      'revision': 18,
      'subtitleTracks': <Object?>[],
      'learningManifest': null,
    };
    Future<void> apply(SyncV3Event e, {bool fail = false}) => v3.commit(
      domain: SyncV3Domain.catalog,
      expected: (generation: 3, revision: e.sequence - 1),
      next: (generation: 3, revision: e.sequence),
      bootstrap: false,
      apply: () async {
        await repository.applyV3CatalogEvent(e);
        if (fail) {
          throw StateError('crash');
        }
      },
    );
    await expectLater(
      apply(event(18, 'upsert', replacement), fail: true),
      throwsStateError,
    );
    expect(
      await repository.playbackManifests('lesson-1', 'subtitles'),
      hasLength(1),
    );
    expect(await v3.read(SyncV3Domain.catalog), (generation: 3, revision: 17));
    await apply(event(18, 'upsert', replacement));
    expect(
      await repository.playbackManifests('lesson-1', 'subtitles'),
      isEmpty,
    );
    expect(await repository.playbackManifests('lesson-1', 'learning'), isEmpty);
    expect((await repository.cloudCatalog()).single.title, 'Updated');
    expect(
      (await database
              .customSelect(
                "SELECT value FROM library_changes WHERE field='materialTitle' AND entity_id='lesson-1'",
              )
              .getSingle())
          .read<String>('value'),
      'Pending title',
    );
    await apply(event(19, 'delete', null));
    expect(await repository.cloudCatalog(), isEmpty);
    expect(
      (await database
              .customSelect("SELECT id FROM materials WHERE id='lesson-1'")
              .getSingle())
          .read<String>('id'),
      'lesson-1',
    );
    await apply(event(20, 'upsert', {...replacement, 'revision': 20}));
    expect((await repository.cloudCatalog()).single.materialId, 'lesson-1');
    expect(
      await database
          .customSelect(
            "SELECT * FROM library_changes WHERE field='materialDeleted' AND entity_id='lesson-1'",
          )
          .get(),
      isEmpty,
    );
    expect(await store.read(), isNull);
  });
  test('V3 progress persists before material and drains independently of catalog cursor', () async {
    final p = SqliteProgressRepository(scope: scope, db: database);
    final v3 = SqliteSyncV3Store(
      database: database,
      scope: scope,
      projectId: 'snapshot-test',
    );
    Map<String, Object?> entry(int revision, int position) => {
      'materialId': 'lesson-1',
      'revision': revision,
      'checkpoint': {
        'ownerId': scope.cloudUid,
        'materialId': 'lesson-1',
        'deviceId': 'device',
        'sessionId': 'session',
        'positionMs': position,
        'state': 'paused',
        'sequence': revision,
        'baseRevision': revision - 1,
      },
    };
    final snap = SparseProgressSnapshot.fromDocument({
      'schemaVersion': 1,
      'epoch': 9,
      'revision': 0,
      'highWater': 0,
      'entries': [entry(1, 100)],
    });
    await v3.commit(
      domain: SyncV3Domain.progress,
      expected: null,
      next: (generation: 9, revision: 0),
      bootstrap: true,
      apply: () => p.applyV3ProgressBaseline(
        projectId: 'snapshot-test',
        snapshot: snap,
        nowMs: 100,
      ),
    );
    expect(await p.canonical('lesson-1'), isNull);
    expect(
      await database
          .customSelect('SELECT * FROM sync_v3_deferred_progress')
          .get(),
      hasLength(1),
    );
    final event = SyncV3Event(
      domain: SyncV3Domain.progress,
      generation: 9,
      sequence: 1,
      scope: 'progress',
      id: 'lesson-1',
      operation: 'upsert',
      payload: entry(2, 200),
    );
    await v3.commit(
      domain: SyncV3Domain.progress,
      expected: (generation: 9, revision: 0),
      next: (generation: 9, revision: 1),
      bootstrap: false,
      apply: () =>
          p.applyV3ProgressEvent(event, projectId: 'snapshot-test', nowMs: 200),
    );
    expect(await p.canonical('lesson-1'), isNull);
    await repository.applyV3CatalogBaseline(
      projectId: 'snapshot-test',
      snapshot: snapshot(),
      nowMs: 250,
    );
    await p.drainV3DeferredProgress(projectId: 'snapshot-test', nowMs: 300);
    expect((await p.canonical('lesson-1'))?.checkpoint.positionMs, 200);
    expect(
      await database
          .customSelect('SELECT * FROM sync_v3_deferred_progress')
          .get(),
      isEmpty,
    );
    expect(await v3.read(SyncV3Domain.catalog), isNull);
    expect(await store.read(), isNull);
  });
}
