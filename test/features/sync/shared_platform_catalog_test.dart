import 'dart:io';

import 'package:drift/native.dart';
import 'package:english_learning_player/core/account/account_scope.dart';
import 'package:english_learning_player/core/db/local_database.dart';
import 'package:english_learning_player/core/sync/sync_contracts.dart';
import 'package:english_learning_player/features/library/data/sqlite_library_changes.dart';
import 'package:english_learning_player/features/library/data/sqlite_material_repository.dart';
import 'package:english_learning_player/features/sync/data/sqlite_sync_v3_store.dart';
import 'package:english_learning_player/features/sync/data/sync_diagnostics.dart';
import 'package:english_learning_player/features/sync/domain/account_snapshot.dart';
import 'package:english_learning_player/features/sync/domain/sync_v3.dart';
import 'package:english_learning_player/features/sync/services/sync_v3_coordinator.dart';
import 'package:flutter_test/flutter_test.dart';

Map<String, Object?> _materialRecord(
  String id, {
  String title = 'Material',
  String? storagePath,
  int rev = 1,
}) => {
  'id': id,
  'displayName': title,
  'sourceFileName': '$id.mp3',
  'folderIds': const <String>[],
  'assetId': 'asset_$id',
  'sha256': 'a' * 64,
  'byteLength': 1234,
  'mediaType': 'audio/mpeg',
  'storagePath': ?storagePath,
  'revision': rev,
  'subtitleTracks': const <Object?>[],
  'learningManifest': null,
  'libraryFields': {
    'materialTitle': {'revision': rev, 'opId': 'op-title-$id'},
    'materialFolders': {'revision': rev, 'opId': 'op-folders-$id'},
  },
};

final class _FakeDualScopeTransport
    implements SyncV3Transport, DualScopeSyncV3Transport {
  SyncFailure? personalActiveFailure;
  final Map<SyncV3Domain, SyncV3State> states = {};
  final Map<SyncV3Domain, SyncV3Baseline> baselines = {};
  final Map<SyncV3Domain, List<SyncV3Event>> domainEvents = {};
  final List<SyncV3Domain> queriedDomains = [];

  @override
  Future<void> requireActive() async {}

  @override
  Future<void> requirePlatformActive() async {}

  @override
  Future<void> requirePersonalActive() async {
    if (personalActiveFailure != null) {
      throw personalActiveFailure!;
    }
  }

  @override
  Future<SyncV3State> state(SyncV3Domain domain) async {
    queriedDomains.add(domain);
    return states[domain]!;
  }

  @override
  Future<SyncV3Baseline> baseline(SyncV3State state) async =>
      baselines[state.domain]!;

  @override
  Future<List<SyncV3Event>> events(
    SyncV3State state,
    int after, {
    int limit = 100,
  }) async =>
      (domainEvents[state.domain] ?? const [])
          .where((e) => e.sequence > after)
          .take(limit)
          .toList();
}

void main() {
  test('safeSyncCode preserves V3 and shared catalog diagnostics', () {
    for (final code in const [
      'sync_v3_sequence_gap',
      'sync_v3_not_active',
      'sync_v3_domain_not_ready',
      'invalid_sync_v3_record',
      'platform_catalog_not_ready',
      'personal_sync_not_initialized',
      'personal_sync_bootstrap_failed',
      'invalid_playback_url',
      'learning_sync_unavailable',
    ]) {
      expect(safeSyncCode(code), code);
      expect(safeSyncCode(code), isNot('other_sync_error'));
    }
    expect(safeSyncCode('unrecognized_weird_code'), 'other_sync_error');
  });

  test('SyncV3Domain.platformCatalog properties and storagePath validation', () {
    expect(SyncV3Domain.platformCatalog.isPlatform, isTrue);
    expect(SyncV3Domain.platformCatalog.isCatalog, isTrue);
    expect(SyncV3Domain.platformCatalog.wireName, 'catalog');
    expect(SyncV3Domain.platformCatalog.catalogScope, 'platform');
    expect(SyncV3Domain.catalog.isPlatform, isFalse);
    expect(SyncV3Domain.catalog.catalogScope, 'private');

    final sha = 'b' * 64;
    expect(
      CloudMaterialMetadata.isValidPlatformStoragePath(
        'platform/assets/asset_1/$sha',
        'asset_1',
        sha,
      ),
      isTrue,
    );
    expect(
      CloudMaterialMetadata.isValidPlatformStoragePath(
        'users/3S7ARMeYfRQhopFghQKLRUUnbG23/assets/asset_1/$sha',
        'asset_1',
        sha,
      ),
      isTrue,
    );
    expect(
      CloudMaterialMetadata.isValidPlatformStoragePath(
        'users/other/assets/wrong_asset/$sha',
        'asset_1',
        sha,
      ),
      isFalse,
    );

    final snapshot = AccountSnapshot.fromDocument({
      'schemaVersion': 1,
      'epoch': 1,
      'revision': 1,
      'highWater': 1,
      'folders': const <Object?>[],
      'materials': [
        _materialRecord(
          'plat_1',
          storagePath: 'users/legacyUid/assets/asset_plat_1/${'a' * 64}',
        ),
      ],
      'standaloneSubtitles': const <Object?>[],
      'tombstones': const <Object?>[],
    });
    expect(snapshot.materials.single['storagePath'], startsWith('users/'));
  });

  test(
    'v35 migration preserves private scope and isolates platform/private catalog',
    () async {
      final dir = await Directory.systemTemp.createTemp('elp-shared-v35-');
      final dbFile = File('${dir.path}/v35.sqlite');
      LocalDatabase? db;
      LocalDatabase? migrated;
      addTearDown(() async {
        await db?.close();
        await migrated?.close();
        if (dir.existsSync()) {
          await dir.delete(recursive: true);
        }
      });

      db = LocalDatabase(NativeDatabase(dbFile));
      await db.customStatement(
        'ALTER TABLE cloud_material_catalog DROP COLUMN catalog_scope',
      );
      await db.customStatement('DROP TABLE sync_v2_manifest_catalog');
      await db.customStatement('''
        CREATE TABLE sync_v2_manifest_catalog (
          owner_id TEXT NOT NULL,
          scope TEXT NOT NULL,
          entity_id TEXT NOT NULL,
          sha256 TEXT NOT NULL,
          byte_length INTEGER NOT NULL,
          storage_path TEXT NOT NULL,
          revision INTEGER NOT NULL,
          payload_json TEXT NOT NULL,
          PRIMARY KEY (owner_id, scope, entity_id)
        )
      ''');
      await db.customStatement('DROP TABLE sync_v2_tombstones');
      await db.customStatement('''
        CREATE TABLE sync_v2_tombstones (
          owner_id TEXT NOT NULL,
          scope TEXT NOT NULL,
          entity_id TEXT NOT NULL,
          revision INTEGER NOT NULL,
          PRIMARY KEY (owner_id, scope, entity_id)
        )
      ''');
      await db.customStatement('DROP TABLE library_changes');
      await db.customStatement('''
        CREATE TABLE library_changes (
          owner_id TEXT NOT NULL,
          field TEXT NOT NULL,
          entity_id TEXT NOT NULL,
          value TEXT NOT NULL,
          revision INTEGER NOT NULL,
          op_id TEXT NOT NULL,
          pending INTEGER NOT NULL CHECK (pending IN (0, 1)),
          PRIMARY KEY (owner_id, field, entity_id)
        )
      ''');
      await db.customStatement('DROP TABLE sync_v3_domain_cursor');
      await db.customStatement('''
        CREATE TABLE sync_v3_domain_cursor (
          project_id TEXT NOT NULL,
          local_uid TEXT NOT NULL,
          cloud_owner_uid TEXT NOT NULL,
          domain TEXT NOT NULL CHECK (domain IN ('catalog', 'progress', 'wordBank')),
          generation INTEGER NOT NULL,
          revision INTEGER NOT NULL,
          PRIMARY KEY (project_id, local_uid, cloud_owner_uid, domain)
        )
      ''');
      await db.customStatement('''
        INSERT INTO sync_v3_domain_cursor
          (project_id, local_uid, cloud_owner_uid, domain, generation, revision)
        VALUES ('proj', 'acct_b', 'acct_b', 'catalog', 2, 10)
      ''');
      await db.customStatement('''
        INSERT INTO media_assets (owner_id, id, sha256, byte_length, media_type, relative_path, created_at_ms)
        VALUES ('acct_b', 'asset_priv_old', '${'a' * 64}', 1234, 'audio/mpeg', '', 100)
      ''');
      await db.customStatement('''
        INSERT INTO materials (owner_id, id, audio_asset_id, title, status, created_at_ms)
        VALUES ('acct_b', 'priv_old', 'asset_priv_old', 'My Private Audio', 'localReady', 100)
      ''');
      await db.customStatement('''
        INSERT INTO cloud_material_catalog (owner_id, material_id, sha256, payload_json)
        VALUES ('acct_b', 'priv_old', '${'a' * 64}', '{}')
      ''');
      await db.customStatement('''
        INSERT INTO library_changes (owner_id, field, entity_id, value, revision, op_id, pending)
        VALUES ('acct_b', 'materialTitle', 'priv_old', 'My Private Audio', 1, 'op1', 1)
      ''');
      await db.customStatement('PRAGMA user_version = 34');
      await db.close();

      migrated = LocalDatabase(NativeDatabase(dbFile));
      final version = await migrated
          .customSelect('PRAGMA user_version')
          .getSingle();
      expect(version.read<int>('user_version'), 36);

      final catRows = await migrated
          .customSelect(
            "SELECT material_id, catalog_scope FROM cloud_material_catalog WHERE owner_id = 'acct_b'",
          )
          .get();
      expect(catRows.single.read<String>('material_id'), 'priv_old');
      expect(catRows.single.read<String>('catalog_scope'), 'private');

      final repo = SqliteMaterialRepository(
        scope: AccountScope('acct_b'),
        database: migrated,
      );

      final platformSnapshot = AccountSnapshot.fromDocument({
        'schemaVersion': 1,
        'epoch': 1,
        'revision': 2,
        'highWater': 2,
        'folders': const <Object?>[],
        'materials': [
          _materialRecord(
            'bbc_1',
            title: 'BBC Shared Report',
            storagePath: 'platform/assets/asset_bbc_1/${'a' * 64}',
          ),
        ],
        'standaloneSubtitles': const <Object?>[],
        'tombstones': const <Object?>[],
      });
      await repo.applyV3CatalogBaseline(
        projectId: 'proj',
        snapshot: platformSnapshot,
        nowMs: 1000,
        catalogScope: 'platform',
      );

      final privateSnapshot = AccountSnapshot.fromDocument({
        'schemaVersion': 1,
        'epoch': 1,
        'revision': 1,
        'highWater': 1,
        'folders': const <Object?>[],
        'materials': [
          _materialRecord(
            'priv_new',
            title: 'User Private Recording',
          ),
        ],
        'standaloneSubtitles': const <Object?>[],
        'tombstones': const <Object?>[],
      });
      await repo.applyV3CatalogBaseline(
        projectId: 'proj',
        snapshot: privateSnapshot,
        nowMs: 1001,
        catalogScope: 'private',
      );

      final list = await repo.listMaterials();
      final byId = {for (final m in list) m.id: m};
      expect(byId['bbc_1']?.isPlatform, isTrue);
      expect(byId['priv_new']?.isPlatform, isFalse);

      // Re-applying empty private snapshot must NOT wipe platform catalog.
      await repo.applyV3CatalogBaseline(
        projectId: 'proj',
        snapshot: AccountSnapshot.fromDocument({
          'schemaVersion': 1,
          'epoch': 1,
          'revision': 2,
          'highWater': 2,
          'folders': const <Object?>[],
          'materials': const <Object?>[],
          'standaloneSubtitles': const <Object?>[],
          'tombstones': const <Object?>[],
        }),
        nowMs: 1002,
        catalogScope: 'private',
      );
      final afterPrivateClear = await repo.listMaterials();
      expect(afterPrivateClear.any((m) => m.id == 'bbc_1' && m.isPlatform), isTrue);

      final changes = SqliteLibraryChanges(migrated, 'acct_b');
      final pending = await changes.read(pendingOnly: true);
      expect(pending.map((c) => c.id), isNot(contains('bbc_1')));
      expect(pending.map((c) => c.id), contains('priv_old'));

      final v3Store = SqliteSyncV3Store(
        database: migrated,
        scope: AccountScope('acct_b'),
        projectId: 'proj',
      );
      await v3Store.commit(
        domain: SyncV3Domain.platformCatalog,
        expected: null,
        next: (generation: 1, revision: 2),
        bootstrap: true,
        apply: () async {},
      );
      expect(await v3Store.read(SyncV3Domain.platformCatalog), (
        generation: 1,
        revision: 2,
      ));
    },
  );

  test(
    'SyncV3Coordinator syncs platformCatalog even when personal bootstrap is not ready',
    () async {
      final db = LocalDatabase(NativeDatabase.memory());
      addTearDown(db.close);
      final store = SqliteSyncV3Store(
        database: db,
        scope: AccountScope('acct_new'),
        projectId: 'proj',
      );
      final transport = _FakeDualScopeTransport()
        ..personalActiveFailure = const SyncFailure(
          SyncFailureKind.transient,
          'personal_sync_not_initialized',
        )
        ..states[SyncV3Domain.platformCatalog] = const SyncV3State(
          domain: SyncV3Domain.platformCatalog,
          generation: 1,
          revision: 5,
          retentionFloor: 0,
          snapshotGeneration: 1,
          ready: true,
          partitionCount: 1,
        )
        ..baselines[SyncV3Domain.platformCatalog] = const SyncV3Baseline(
          (generation: 1, revision: 5),
          {'platform': true},
        );

      var catalogNotified = 0;
      var appliedPlatform = false;
      final coordinator = SyncV3Coordinator(
        transport: transport,
        store: store,
        checkConsent: () async {},
        applyBaseline: (domain, baseline) async {
          if (domain == SyncV3Domain.platformCatalog) {
            appliedPlatform = true;
          }
        },
        applyEvents: (domain, events) async {},
      );

      final refreshed = await coordinator.refresh(
        catalogOnly: true,
        onCatalogChanged: () => catalogNotified++,
      );
      expect(refreshed, {
        SyncV3Domain.platformCatalog: true,
        SyncV3Domain.catalog: false,
      });
      expect(appliedPlatform, isTrue);
      expect(catalogNotified, 1);
      expect(await store.read(SyncV3Domain.platformCatalog), (
        generation: 1,
        revision: 5,
      ));
      expect(transport.queriedDomains, [SyncV3Domain.platformCatalog]);
    },
  );
}
