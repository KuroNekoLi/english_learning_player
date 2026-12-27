import 'package:drift/native.dart';
import 'package:english_learning_player/core/account/account_scope.dart';
import 'package:english_learning_player/core/db/local_database.dart';
import 'package:english_learning_player/features/sync/data/sync_diagnostics.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  late LocalDatabase db;
  late SyncDiagnosticsStore store;
  final now = DateTime.utc(2026, 12, 3, 0, 0);
  final nowMs = now.millisecondsSinceEpoch;

  setUp(() {
    db = LocalDatabase(NativeDatabase.memory());
    store = SyncDiagnosticsStore(AccountScope('owner'), db);
  });
  tearDown(() async => db.close());

  Future<void> job(
    String id,
    String kind,
    String state, {
    String owner = 'owner',
    String? error,
    int attempts = 0,
    int retryDelay = 60,
    int updatedDelay = 0,
  }) => db.customStatement(
    """
    INSERT INTO sync_outbox (owner_id,op_id,entity_type,entity_id,operation,payload_version,payload_json,payload_hash,attempts,next_retry_at_ms,lease_until_ms,state,last_error,created_at_ms,updated_at_ms)
    VALUES (?,?,?,?,?,1,?,?,?,?,?,?,?,?,?)
    """,
    [
      owner,
      id,
      kind,
      'entity-$id',
      'fixture',
      '{"fixture":"$id"}',
      'hash-$id',
      attempts,
      nowMs + retryDelay * 1000,
      state == 'leased' ? nowMs + 60000 : null,
      state,
      error,
      nowMs - 60000,
      nowMs + updatedDelay * 1000,
    ],
  );

  test('groups only current account non-completed outbox and auxiliary pending operations', () async {
    await job(
      'p1',
      'progress',
      'queued',
      error: 'network_unavailable',
      attempts: 2,
      retryDelay: 60,
    );
    await job(
      'p2',
      'progress',
      'queued',
      error: 'network_unavailable',
      attempts: 4,
      retryDelay: 30,
    );
    await job(
      'p3',
      'progress',
      'needsAttention',
      error: 'firebase_http_403',
      attempts: 0,
    );
    await job('p4', 'progress', 'waitingForAuth', error: 'unauthenticated');
    await job('l1', 'learning', 'leased');
    await job(
      's1',
      'subtitle',
      'queued',
      error: 'private server response should never appear',
    );
    await job('done', 'material', 'completed', updatedDelay: -10);
    await job(
      'otherDone',
      'material',
      'completed',
      owner: 'other',
      updatedDelay: 50,
    );
    await job(
      'otherJob',
      'material',
      'needsAttention',
      owner: 'other',
      error: 'network_timeout',
    );
    await db.customStatement(
      "INSERT INTO library_changes (owner_id,field,entity_id,value,revision,op_id,pending) VALUES ('owner','title','m','test',1,'c1',1),('other','title','m','test',1,'c2',1),('owner','title','n','test',1,'c3',0)",
    );
    await db.customStatement(
      "INSERT INTO dictionary_saved_words (word,payload_json,saved_at_ms,pending) VALUES ('fixture','{}',1,2),('completed','{}',2,0)",
    );
    await db.customStatement(
      "INSERT INTO dictionary_word_contexts (owner_id,word,context_id,payload_json,pending,created_at_ms) VALUES ('owner','fixture','a','{}',1,1),('other','fixture','b','{}',1,1)",
    );
    final snapshot = await store.read(now);
    expect(snapshot.pending, 9);
    expect(snapshot.count('queued'), 6);
    expect(snapshot.count('leased'), 1);
    expect(snapshot.count('waitingForAuth'), 1);
    expect(snapshot.count('needsAttention'), 1);
    expect(snapshot.lastCompletedAt!.millisecondsSinceEpoch, nowMs - 10000);
    final group = snapshot.groups.singleWhere(
      (g) => g.kind == 'progress' && g.state == 'queued',
    );
    expect(group.count, 2);
    expect(group.attempts, 4);
    expect(group.errorCode, 'network_unavailable');
    expect(group.nextRetryAt!.millisecondsSinceEpoch, nowMs + 30000);
    expect(
      snapshot.groups.singleWhere((g) => g.kind == 'subtitle').errorCode,
      'other_sync_error',
    );
    expect(snapshot.groups.singleWhere((g) => g.kind == 'wordBank').count, 2);
    expect(snapshot.groups.singleWhere((g) => g.kind == 'library').count, 1);
    expect(snapshot.groups.any((g) => g.kind == 'material'), isFalse);
    expect(
      (await db
              .customSelect('SELECT COUNT(*) AS n FROM sync_outbox')
              .getSingle())
          .read<int>('n'),
      9,
    );
  });

  test('explicit retry rearms only exhausted transient progress, preserving operation identity and payload', () async {
    await job(
      'net',
      'progress',
      'needsAttention',
      error: 'network_unavailable',
      attempts: 8,
    );
    await job(
      'http',
      'progress',
      'needsAttention',
      error: 'firebase_http_503',
      attempts: 9,
    );
    await job(
      'permission',
      'progress',
      'needsAttention',
      error: 'firebase_http_403',
      attempts: 8,
    );
    await job(
      'bad',
      'progress',
      'needsAttention',
      error: 'invalid_progress_response',
      attempts: 8,
    );
    await job(
      'notExhausted',
      'progress',
      'needsAttention',
      error: 'network_timeout',
      attempts: 2,
    );
    await job(
      'active',
      'progress',
      'leased',
      error: 'network_timeout',
      attempts: 8,
    );
    await job(
      'queued',
      'progress',
      'queued',
      error: 'network_timeout',
      attempts: 6,
    );
    await job(
      'learning',
      'learning',
      'needsAttention',
      error: 'network_timeout',
      attempts: 8,
    );
    await job(
      'other',
      'progress',
      'needsAttention',
      owner: 'other',
      error: 'network_unavailable',
      attempts: 8,
    );
    final before = await db
        .customSelect(
          'SELECT owner_id,op_id,payload_json,payload_hash FROM sync_outbox ORDER BY op_id',
        )
        .get();
    expect(await store.retryTransientProgress(now), 2);
    expect(await store.retryTransientProgress(now), 0);
    final after = await db
        .customSelect(
          'SELECT owner_id,op_id,payload_json,payload_hash FROM sync_outbox ORDER BY op_id',
        )
        .get();
    expect(
      after.map((r) => r.data).toList(),
      equals(before.map((r) => r.data).toList()),
    );
    final rows = await db
        .customSelect(
          'SELECT op_id,state,attempts,last_error,next_retry_at_ms FROM sync_outbox',
        )
        .get();
    for (final row in rows.where(
      (r) => ['net', 'http'].contains(r.read<String>('op_id')),
    )) {
      expect(row.read<String>('state'), 'queued');
      expect(row.read<int>('attempts'), 0);
      expect(row.readNullable<String>('last_error'), isNull);
      expect(row.read<int>('next_retry_at_ms'), nowMs);
    }
    expect(
      rows
          .singleWhere((r) => r.read<String>('op_id') == 'active')
          .read<String>('state'),
      'leased',
    );
    expect(
      rows
          .singleWhere((r) => r.read<String>('op_id') == 'queued')
          .read<int>('attempts'),
      6,
    );
    expect(
      rows.where((r) => r.read<String>('state') == 'needsAttention'),
      hasLength(5),
    );
  });

  test(
    'empty account is distinguishable from unavailable diagnostics',
    () async {
      final snapshot = await store.read(now);
      expect(snapshot.pending, 0);
      expect(snapshot.groups, isEmpty);
      expect(snapshot.lastCompletedAt, isNull);
      expect(snapshot.observedAt, now);
      expect(safeSyncCode('firebase_http_429'), 'firebase_http_429');
      expect(
        safeSyncCode('https://private.example/token=secret'),
        'other_sync_error',
      );
    },
  );
}
