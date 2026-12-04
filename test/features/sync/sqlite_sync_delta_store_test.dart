import 'dart:io';

import 'package:drift/drift.dart' show driftRuntimeOptions;
import 'package:drift/native.dart';
import 'package:english_learning_player/core/db/local_database.dart';
import 'package:english_learning_player/core/sync/sync_delta_event.dart';
import 'package:english_learning_player/features/sync/data/sqlite_sync_delta_store.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;
  late LocalDatabase database;
  late SqliteSyncDeltaStore store;
  const scope = SyncDeltaScope(
    projectId: 'elp-test',
    localUid: 'reader-local',
    cloudOwnerUid: 'google-owner',
    entityScope: 'materials',
  );

  setUp(() {
    database = LocalDatabase(NativeDatabase.memory());
    store = SqliteSyncDeltaStore(database);
  });

  tearDown(() => database.close());

  SyncDeltaEvent event(String id, String timestamp, String name) =>
      SyncDeltaEvent(
        eventId: id,
        entityScope: 'materials',
        entityId: 'material-$id',
        operation: 'update',
        position: SyncDeltaPosition(createdAt: timestamp, documentName: name),
        documentName: name,
        materialId: 'material-$id',
      );

  test(
    'cursor scope isolates project, local UID, owner, entity and protocol',
    () async {
      final first = event(
        'one',
        '2026-12-04T10:00:00.123456789Z',
        'events/one',
      );
      await store.stageEvents(scope, [first]);
      await store.applyAndAdvance(
        scope,
        first,
        applyLocal: () async {},
        appliedAtMs: 100,
      );

      expect(await store.readCursor(scope), first.position);
      expect(
        await store.readCursor(
          const SyncDeltaScope(
            projectId: 'another-project',
            localUid: 'reader-local',
            cloudOwnerUid: 'google-owner',
            entityScope: 'materials',
          ),
        ),
        isNull,
      );
      expect(
        await store.readCursor(
          const SyncDeltaScope(
            projectId: 'elp-test',
            localUid: 'owner-local',
            cloudOwnerUid: 'google-owner',
            entityScope: 'materials',
          ),
        ),
        isNull,
      );
      expect(
        await store.readCursor(
          const SyncDeltaScope(
            projectId: 'elp-test',
            localUid: 'reader-local',
            cloudOwnerUid: 'another-owner',
            entityScope: 'materials',
          ),
        ),
        isNull,
      );
      expect(
        await store.readCursor(
          const SyncDeltaScope(
            projectId: 'elp-test',
            localUid: 'reader-local',
            cloudOwnerUid: 'google-owner',
            entityScope: 'subtitles',
          ),
        ),
        isNull,
      );
      expect(
        await store.readCursor(
          const SyncDeltaScope(
            projectId: 'elp-test',
            localUid: 'reader-local',
            cloudOwnerUid: 'google-owner',
            entityScope: 'materials',
            protocolVersion: 2,
          ),
        ),
        isNull,
      );
    },
  );

  test(
    'staging is replayable and does not advance the applied cursor',
    () async {
      final first = event('one', '2026-12-04T10:00:00Z', 'events/one');
      await store.stageEvents(scope, [first, first]);

      expect(await store.readCursor(scope), isNull);
      expect(await store.pendingEvents(scope), [first]);
    },
  );

  test(
    'empty initial feed can be marked initialized without inventing a cursor',
    () async {
      expect(await store.isInitialized(scope), isFalse);
      await store.initializeScope(scope, highWater: null, initializedAtMs: 100);
      expect(await store.isInitialized(scope), isTrue);
      expect(await store.readCursor(scope), isNull);
    },
  );

  test('reconciliation is due only after its persistent interval', () async {
    await store.initializeScope(scope, highWater: null, initializedAtMs: 100);

    expect(
      await store.reconciliationDue([scope], nowMs: 199, intervalMs: 100),
      isFalse,
    );
    expect(
      await store.reconciliationDue([scope], nowMs: 200, intervalMs: 100),
      isTrue,
    );

    await store.markReconciled([scope], reconciledAtMs: 200);
    expect(
      await store.reconciliationDue([scope], nowMs: 299, intervalMs: 100),
      isFalse,
    );
    expect(
      await store.reconciliationDue([scope], nowMs: 300, intervalMs: 100),
      isTrue,
    );
  });

  test('marking unknown reconciliation scopes rolls back as one transaction', () async {
    const missingScope = SyncDeltaScope(
      projectId: 'elp-test',
      localUid: 'reader-local',
      cloudOwnerUid: 'google-owner',
      entityScope: 'subtitles',
    );
    await store.initializeScope(scope, highWater: null, initializedAtMs: 100);

    await expectLater(
      store.markReconciled([scope, missingScope], reconciledAtMs: 200),
      throwsStateError,
    );
    final time =
        (await database
                .customSelect(
                  'SELECT last_reconciled_at_ms FROM sync_delta_state LIMIT 1',
                )
                .getSingle())
            .read<int>('last_reconciled_at_ms');
    expect(time, 100);
  });

  test(
    'bootstrap high-water is stored without replacing a later cursor',
    () async {
      final high = event(
        'high',
        '2026-12-04T10:00:00.100000000Z',
        'events/high',
      );
      await store.initializeScope(
        scope,
        highWater: high.position,
        initializedAtMs: 100,
      );
      expect(await store.isInitialized(scope), isTrue);
      expect(await store.readCursor(scope), high.position);

      final next = event(
        'next',
        '2026-12-04T10:00:00.200000000Z',
        'events/next',
      );
      await store.stageEvents(scope, [next]);
      await store.applyAndAdvance(
        scope,
        next,
        applyLocal: () async {},
        appliedAtMs: 200,
      );
      await store.initializeScope(
        scope,
        highWater: high.position,
        initializedAtMs: 300,
      );
      expect(await store.readCursor(scope), next.position);
    },
  );

  test(
    'failed local apply rolls back both cursor and inbox acknowledgement',
    () async {
      final first = event('one', '2026-12-04T10:00:00Z', 'events/one');
      await store.stageEvents(scope, [first]);

      await expectLater(
        store.applyAndAdvance(
          scope,
          first,
          applyLocal: () async {
            await database.customStatement(
              'INSERT INTO dictionary_words(word, payload_json, cached_at_ms, '
              'last_lookup_at_ms) VALUES (?, ?, ?, ?)',
              ['partial', '{}', 1, 1],
            );
            throw StateError('simulate local apply failure');
          },
          appliedAtMs: 100,
        ),
        throwsStateError,
      );

      expect(await store.readCursor(scope), isNull);
      expect(await store.pendingEvents(scope), [first]);
      final partial = await database
          .customSelect(
            "SELECT COUNT(*) AS count FROM dictionary_words WHERE word = 'partial'",
          )
          .getSingle();
      expect(partial.read<int>('count'), 0);
    },
  );

  test('local apply and cursor acknowledgement commit together', () async {
    final first = event('one', '2026-12-04T10:00:00.123456789Z', 'events/one');
    await store.stageEvents(scope, [first]);

    await store.applyAndAdvance(
      scope,
      first,
      applyLocal: () => database.customStatement(
        'INSERT INTO dictionary_words(word, payload_json, cached_at_ms, '
        'last_lookup_at_ms) VALUES (?, ?, ?, ?)',
        ['applied', '{}', 1, 1],
      ),
      appliedAtMs: 200,
    );

    expect(await store.readCursor(scope), first.position);
    expect(await store.pendingEvents(scope), isEmpty);
  });

  test('out-of-order replay cannot move an applied cursor backwards', () async {
    final first = event('first', '2026-12-04T10:00:00.100000000Z', 'events/a');
    final second = event(
      'second',
      '2026-12-04T10:00:00.200000000Z',
      'events/b',
    );
    await store.stageEvents(scope, [first, second]);
    await store.applyAndAdvance(
      scope,
      second,
      applyLocal: () async {},
      appliedAtMs: 200,
    );

    await expectLater(
      store.applyAndAdvance(
        scope,
        first,
        applyLocal: () async {},
        appliedAtMs: 300,
      ),
      throwsStateError,
    );
    expect(await store.readCursor(scope), second.position);
    expect(await store.pendingEvents(scope), [first]);
  });

  test(
    'v24 migration adds delta tables without discarding existing sync data',
    () async {
      final directory = await Directory.systemTemp.createTemp('elp-delta-v24-');
      addTearDown(() => directory.delete(recursive: true));
      final file = File('${directory.path}/sync.sqlite');
      var old = LocalDatabase(NativeDatabase(file));
      await old.customStatement(
        '''INSERT INTO sync_outbox (
        owner_id, op_id, entity_type, entity_id, operation, payload_version,
        payload_json, payload_hash, attempts, next_retry_at_ms, state,
        created_at_ms, updated_at_ms
      ) VALUES ('owner', 'op', 'material', 'm1', 'publish', 1, '{}', ?, 0, 1,
        'queued', 1, 1)''',
        ['a' * 64],
      );
      await old.customStatement(
        '''
        INSERT INTO sync_outbox (
          owner_id, op_id, entity_type, entity_id, operation, payload_version,
          payload_json, payload_hash, attempts, next_retry_at_ms, state,
          created_at_ms, updated_at_ms
        ) VALUES ('owner', 'progress-op', 'progress', 'm1', 'writeProgress',
          1, '{}', ?, 0, 2, 'queued', 2, 2)
      ''',
        ['b' * 64],
      );
      await old.customStatement('DROP TABLE sync_delta_inbox');
      await old.customStatement('DROP TABLE sync_delta_cursor');
      await old.customStatement('PRAGMA user_version = 24');
      await old.close();

      final upgraded = LocalDatabase(NativeDatabase(file));
      addTearDown(upgraded.close);
      final rows = await upgraded
          .customSelect(
            'SELECT op_id, first_dispatched_at_ms FROM sync_outbox WHERE op_id = \'progress-op\'',
          )
          .get();
      final version = await upgraded
          .customSelect('PRAGMA user_version')
          .getSingle();
      expect(rows.single.read<String>('op_id'), 'progress-op');
      expect(rows.single.read<int>('first_dispatched_at_ms'), 2);
      expect(version.read<int>('user_version'), 30);
      await upgraded.customSelect('SELECT * FROM sync_delta_cursor').get();
      await upgraded.customSelect('SELECT * FROM sync_delta_inbox').get();
      await upgraded.customSelect('SELECT * FROM sync_delta_state').get();
    },
  );

  test(
    'v26 migration adds reconciliation time while preserving state',
    () async {
      final directory = await Directory.systemTemp.createTemp('elp-delta-v26-');
      addTearDown(() => directory.delete(recursive: true));
      final file = File('${directory.path}/sync.sqlite');
      final old = LocalDatabase(NativeDatabase(file));
      await old.customStatement(
        'ALTER TABLE sync_delta_state DROP COLUMN last_reconciled_at_ms',
      );
      await old.customStatement('''
      INSERT INTO sync_delta_state (
        project_id, local_uid, cloud_owner_uid, entity_scope,
        protocol_version, initialized_at_ms
      ) VALUES ('elp-test', 'reader', 'owner', 'materials', 1, 123)
    ''');
      await old.customStatement('PRAGMA user_version = 26');
      await old.close();

      final upgraded = LocalDatabase(NativeDatabase(file));
      addTearDown(upgraded.close);
      final row = await upgraded
          .customSelect(
            'SELECT initialized_at_ms, last_reconciled_at_ms FROM sync_delta_state',
          )
          .getSingle();
      expect(row.read<int>('initialized_at_ms'), 123);
      expect(row.readNullable<int>('last_reconciled_at_ms'), isNull);
    },
  );
}
