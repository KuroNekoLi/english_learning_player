import 'package:drift/drift.dart' show Variable;
import 'package:drift/native.dart';
import 'package:english_learning_player/core/account/account_scope.dart';
import 'package:english_learning_player/core/db/local_database.dart';
import 'package:english_learning_player/core/sync/sync_contracts.dart';
import 'package:english_learning_player/features/sync/data/sqlite_sync_v3_store.dart';
import 'package:english_learning_player/features/sync/domain/sync_v3.dart';
import 'package:english_learning_player/features/sync/services/sync_v3_coordinator.dart';
import 'package:flutter_test/flutter_test.dart';

SyncV3State makeState(SyncV3Domain d, int g, int r, {int floor = 0}) =>
    SyncV3State(
      domain: d,
      generation: g,
      revision: r,
      retentionFloor: floor,
      snapshotGeneration: g,
      ready: true,
      partitionCount: 4,
      baselineId: 'a' * 32,
      baselineRevision: floor,
    );

final class FakeTransport implements SyncV3Transport {
  final states = {for (final d in SyncV3Domain.values) d: makeState(d, 1, 0)};
  final baselines = <SyncV3Domain, int>{},
      reads = <SyncV3Domain, int>{},
      queries = <SyncV3Domain, int>{};
  bool active = true, gap = false;
  int manifestReads = 0;
  int? wordBaseline;
  @override
  Future<void> requireActive() async {
    manifestReads++;
    if (!active) {
      throw const SyncFailure(SyncFailureKind.transient, 'sync_v3_not_active');
    }
  }

  @override
  Future<SyncV3State> state(SyncV3Domain d) async {
    reads.update(d, (v) => v + 1, ifAbsent: () => 1);
    return states[d]!;
  }

  @override
  Future<SyncV3Baseline> baseline(SyncV3State s) async {
    baselines.update(s.domain, (v) => v + 1, ifAbsent: () => 1);
    return SyncV3Baseline((
      generation: s.generation,
      revision: s.domain == SyncV3Domain.wordBank
          ? wordBaseline ?? s.revision
          : s.revision,
    ), 'baseline');
  }

  @override
  Future<List<SyncV3Event>> events(
    SyncV3State s,
    int after, {
    int limit = 100,
  }) async {
    queries.update(s.domain, (v) => v + 1, ifAbsent: () => 1);
    if (gap && s.domain == SyncV3Domain.catalog) {
      gap = false;
      gapV3();
    }
    return [
      for (var i = after + 1; i <= s.revision && i <= after + limit; i++)
        SyncV3Event(
          domain: s.domain,
          generation: s.generation,
          sequence: i,
          scope: s.domain.name,
          id: 'record',
          operation: 'upsert',
          payload: {},
        ),
    ];
  }
}

void main() {
  late LocalDatabase db;
  late SqliteSyncV3Store store;
  late FakeTransport remote;
  late SyncV3Coordinator coordinator;
  SyncV3Domain? failDomain;
  bool consent = true;
  Future<int> applied(SyncV3Domain d) async =>
      (await db
              .customSelect(
                'SELECT revision FROM fixture_projection WHERE domain=?',
                variables: [Variable.withString(d.name)],
              )
              .getSingle())
          .read<int>('revision');
  setUp(() async {
    db = LocalDatabase(NativeDatabase.memory());
    await db.customStatement(
      'CREATE TABLE fixture_projection(domain TEXT PRIMARY KEY,revision INTEGER NOT NULL)',
    );
    store = SqliteSyncV3Store(
      database: db,
      scope: AccountScope('local', cloudUid: 'owner'),
      projectId: 'demo',
    );
    remote = FakeTransport();
    failDomain = null;
    consent = true;
    Future<void> write(SyncV3Domain d, int r) async {
      await db.customStatement(
        'INSERT OR REPLACE INTO fixture_projection VALUES(?,?)',
        [d.name, r],
      );
      if (d == failDomain) {
        throw StateError('Injected failure');
      }
    }

    coordinator = SyncV3Coordinator(
      transport: remote,
      store: store,
      checkConsent: () async {
        if (!consent) {
          throw const SyncFailure(
            SyncFailureKind.permissionDenied,
            'consent_required',
          );
        }
      },
      applyBaseline: (d, b) => write(d, b.cursor.revision),
      applyEvents: (d, e) => write(d, e.last.sequence),
    );
  });
  tearDown(() => db.close());
  test('idle and independent generation', () async {
    await coordinator.refresh();
    await coordinator.refresh();
    expect(remote.baselines.values, everyElement(1));
    expect(remote.queries, isEmpty);
    remote.states[SyncV3Domain.progress] = makeState(
      SyncV3Domain.progress,
      2,
      10,
    );
    await coordinator.refresh();
    expect(await store.read(SyncV3Domain.progress), (
      generation: 2,
      revision: 10,
    ));
    expect(await store.read(SyncV3Domain.catalog), (
      generation: 1,
      revision: 0,
    ));
    expect(remote.baselines[SyncV3Domain.wordBank], 1);
  });
  test(
    'retrieval refresh reads only catalog and publishes committed updates',
    () async {
      var published = 0;
      await coordinator.refresh(
        catalogOnly: true,
        onCatalogChanged: () => published++,
      );
      expect(remote.reads, {SyncV3Domain.catalog: 1});
      expect(remote.baselines, {SyncV3Domain.catalog: 1});
      expect(published, 1);
      remote.states[SyncV3Domain.catalog] = makeState(
        SyncV3Domain.catalog,
        1,
        2,
      );
      await coordinator.refresh(
        catalogOnly: true,
        onCatalogChanged: () => published++,
      );
      expect(await applied(SyncV3Domain.catalog), 2);
      expect(await store.read(SyncV3Domain.progress), isNull);
      expect(await store.read(SyncV3Domain.wordBank), isNull);
      expect(published, 2);
      await coordinator.refresh(
        catalogOnly: true,
        onCatalogChanged: () => published++,
      );
      expect(published, 2);
      expect(remote.queries, {SyncV3Domain.catalog: 1});
    },
  );
  test(
    'committed catalog notification survives later domain failure',
    () async {
      await coordinator.refresh();
      remote.states[SyncV3Domain.catalog] = makeState(
        SyncV3Domain.catalog,
        1,
        1,
      );
      remote.states[SyncV3Domain.progress] = makeState(
        SyncV3Domain.progress,
        1,
        1,
      );
      failDomain = SyncV3Domain.progress;
      var published = 0;
      await expectLater(
        coordinator.refresh(onCatalogChanged: () => published++),
        throwsStateError,
      );
      expect(published, 1);
      expect(await applied(SyncV3Domain.catalog), 1);
      expect(await applied(SyncV3Domain.progress), 0);
    },
  );
  test('gap and floor recovery only affect one domain', () async {
    await coordinator.refresh();
    remote.states[SyncV3Domain.catalog] = makeState(SyncV3Domain.catalog, 1, 3);
    remote.gap = true;
    await coordinator.refresh();
    expect(remote.baselines[SyncV3Domain.catalog], 2);
    expect(await applied(SyncV3Domain.catalog), 3);
    remote.states[SyncV3Domain.wordBank] = makeState(
      SyncV3Domain.wordBank,
      1,
      7,
      floor: 5,
    );
    await coordinator.refresh();
    expect(remote.baselines[SyncV3Domain.wordBank], 2);
    expect(remote.baselines[SyncV3Domain.progress], 1);
  });
  test('real transaction rollback and independent progress success', () async {
    await coordinator.refresh();
    remote.states[SyncV3Domain.catalog] = makeState(SyncV3Domain.catalog, 1, 2);
    remote.states[SyncV3Domain.progress] = makeState(
      SyncV3Domain.progress,
      1,
      1,
    );
    failDomain = SyncV3Domain.catalog;
    await expectLater(coordinator.refresh(), throwsStateError);
    expect(await applied(SyncV3Domain.catalog), 0);
    expect(await store.read(SyncV3Domain.catalog), (
      generation: 1,
      revision: 0,
    ));
    expect(await applied(SyncV3Domain.progress), 1);
    failDomain = null;
    await coordinator.refresh();
    expect(await applied(SyncV3Domain.catalog), 2);
  });
  test('bounded word tail and inactive manifest', () async {
    remote.wordBaseline = 0;
    remote.states[SyncV3Domain.wordBank] = makeState(
      SyncV3Domain.wordBank,
      1,
      550,
    );
    await coordinator.refresh();
    expect(await store.read(SyncV3Domain.wordBank), (
      generation: 1,
      revision: 400,
    ));
    await coordinator.refresh();
    expect(await store.read(SyncV3Domain.wordBank), (
      generation: 1,
      revision: 550,
    ));
    expect(remote.baselines[SyncV3Domain.wordBank], 1);
    remote.active = false;
    final old = Map.of(remote.reads);
    await expectLater(coordinator.refresh(), throwsA(isA<SyncFailure>()));
    expect(remote.reads, old);
  });
  test('cursor CAS, isolation and downgrade refusal', () async {
    await coordinator.refresh();
    final other = SqliteSyncV3Store(
      database: db,
      scope: AccountScope('other', cloudUid: 'owner'),
      projectId: 'demo',
    );
    expect(await other.read(SyncV3Domain.catalog), isNull);
    var applied = false;
    await expectLater(
      store.commit(
        domain: SyncV3Domain.catalog,
        expected: null,
        next: (generation: 2, revision: 0),
        bootstrap: true,
        apply: () async {
          applied = true;
        },
      ),
      throwsA(isA<SyncFailure>()),
    );
    expect(applied, false);
    remote.states[SyncV3Domain.catalog] = makeState(SyncV3Domain.catalog, 2, 0);
    await coordinator.refresh();
    remote.states[SyncV3Domain.catalog] = makeState(
      SyncV3Domain.catalog,
      1,
      100,
    );
    await expectLater(coordinator.refresh(), throwsA(isA<SyncFailure>()));
    expect(await store.read(SyncV3Domain.catalog), (
      generation: 2,
      revision: 0,
    ));
  });
  test('narrow refresh cannot satisfy a concurrent full refresh', () async {
    await coordinator.refresh();
    remote.states[SyncV3Domain.wordBank] = makeState(
      SyncV3Domain.wordBank,
      1,
      1,
    );
    final before = remote.manifestReads;
    final narrow = coordinator.refresh(catalogOnly: true);
    final full = coordinator.refresh();
    final duplicate = coordinator.refresh();
    expect(identical(full, duplicate), isTrue);
    final result = await Future.wait([narrow, full, duplicate]);
    expect(result[0].containsKey(SyncV3Domain.wordBank), isFalse);
    expect(result[1][SyncV3Domain.wordBank], isTrue);
    expect((await store.read(SyncV3Domain.wordBank))!.revision, 1);
    expect(remote.manifestReads - before, 2);
  });
  test('failed narrow refresh does not start queued full pass', () async {
    consent = false;
    final narrow = coordinator.refresh(catalogOnly: true);
    final full = coordinator.refresh();
    await Future.wait([
      expectLater(narrow, throwsA(isA<SyncFailure>())),
      expectLater(full, throwsA(isA<SyncFailure>())),
    ]);
    expect(remote.manifestReads, 0);
    consent = true;
    await coordinator.refresh();
    expect(remote.manifestReads, 1);
  });
  test('concurrent pass joins and consent stops read', () async {
    await Future.wait([coordinator.refresh(), coordinator.refresh()]);
    expect(remote.manifestReads, 1);
    consent = false;
    await expectLater(coordinator.refresh(), throwsA(isA<SyncFailure>()));
    expect(remote.manifestReads, 1);
  });
}
