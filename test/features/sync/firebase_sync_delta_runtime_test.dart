import 'dart:async';
import 'dart:convert';

import 'package:drift/native.dart';
import 'package:english_learning_player/core/db/account_scope.dart';
import 'package:english_learning_player/core/db/local_database.dart';
import 'package:english_learning_player/core/files/media_store.dart';
import 'package:english_learning_player/core/firebase/firebase_endpoint.dart';
import 'package:english_learning_player/core/sync/sync_contracts.dart';
import 'package:english_learning_player/core/sync/sync_delta_event.dart';
import 'package:english_learning_player/features/auth/data/firebase_identity_session.dart';
import 'package:english_learning_player/features/library/data/sqlite_material_repository.dart';
import 'package:english_learning_player/features/library/material_repository.dart';
import 'package:english_learning_player/features/progress/data/progress_repository.dart';
import 'package:english_learning_player/features/sync/data/firebase_material_transport.dart';
import 'package:english_learning_player/features/sync/data/firebase_subtitle_sync.dart';
import 'package:english_learning_player/features/sync/data/sqlite_sync_delta_store.dart';
import 'package:english_learning_player/features/sync/services/cloud_material_download_service.dart';
import 'package:english_learning_player/features/sync/services/firebase_sync_runtime.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  late LocalDatabase database;
  late SqliteSyncDeltaStore deltaStore;
  late _EmptyHttp http;
  late FirebaseSyncRuntime runtime;
  const project = 'demo-delta-runtime-test';
  const localUid = 'local-reader';
  const ownerUid = 'cloud-owner';

  setUp(() async {
    database = LocalDatabase(NativeDatabase.memory());
    deltaStore = SqliteSyncDeltaStore(database);
    final session = _Session();
    final endpoint = FirebaseEndpoint(
      project: project,
      bucket: '$project.appspot.com',
      apiKey: 'test-key',
      emulatorHost: '127.0.0.1',
    );
    http = _EmptyHttp();
    final transport = FirebaseMaterialTransport(endpoint, session, http);
    final account = AccountScope(localUid, cloudUid: ownerUid);
    final repository = SqliteMaterialRepository(
      scope: account,
      database: database,
    );
    const consent = _Consent();
    final subtitles = FirebaseSubtitleSync(
      uid: ownerUid,
      localOwnerUid: localUid,
      documents: transport.documents,
      objects: transport.objects,
      repository: _SubtitleCache(),
      consent: consent,
    );
    runtime = FirebaseSyncRuntime(
      uid: ownerUid,
      scopeId: localUid,
      isReadOnly: true,
      deltaStore: deltaStore,
      useIncrementalSync: true,
      hasDueMedia: (_) async => false,
      transport: transport,
      coordinator: null,
      downloader: CloudMaterialDownloadService(
        scope: account,
        remoteOwnerUid: ownerUid,
        identityProvider: session,
        consentProvider: consent,
        transport: transport,
        repository: _MaterialCache(),
        mediaStore: _UnusedMediaStore(),
      ),
      consent: consent,
      repository: repository,
      subtitles: subtitles,
      learning: null,
      standaloneSubtitles: null,
      progress: _UnusedProgressRepository(),
      progressTransport: null,
      progressCoordinator: null,
    );

    for (final entityScope in const [
      'materials',
      'subtitles',
      'learning',
      'progress',
      'library',
      'standaloneSubtitles',
      'wordBank',
      'wordContexts',
    ]) {
      await deltaStore.initializeScope(
        SyncDeltaScope(
          projectId: project,
          localUid: localUid,
          cloudOwnerUid: ownerUid,
          entityScope: entityScope,
        ),
        highWater: null,
        initializedAtMs: DateTime.now().millisecondsSinceEpoch,
      );
    }
  });

  tearDown(() async => database.close());

  test(
    'uninitialized word bank scopes do not force a full catalog retry',
    () async {
      await database.customStatement(
        "DELETE FROM sync_delta_state WHERE entity_scope IN ('wordBank', 'wordContexts')",
      );
      expect(await runtime.requiresWordBankFullRefresh(), isTrue);

      final refreshed = await runtime.refresh();

      expect(refreshed, isEmpty);
      expect(http.requests, hasLength(6));
      expect(
        http.requests.every(
          (request) =>
              request.$1 == 'POST' &&
              request.$2.pathSegments.last.endsWith(':runQuery'),
        ),
        isTrue,
      );
      expect(await runtime.requiresWordBankFullRefresh(), isTrue);

      await runtime.markWordBankFullRefreshSuccessful();
      expect(await runtime.requiresWordBankFullRefresh(), isFalse);
    },
  );

  test(
    'empty delta refresh performs one query per scope and no catalog writes',
    () async {
      final publishedCatalogs = <bool>[];
      final hydration = <(int, int)>[];

      final changed = await runtime.refresh(
        onCatalog: () => publishedCatalogs.add(true),
        onHydration: (done, total) => hydration.add((done, total)),
        triggerSource: 'automatic',
      );

      expect(changed, isEmpty);
      expect(http.requests, hasLength(8));
      expect(
        http.requests.every(
          (request) =>
              request.$1 == 'POST' &&
              request.$2.pathSegments.last.endsWith(':runQuery'),
        ),
        isTrue,
      );
      expect(publishedCatalogs, isEmpty);
      expect(hydration, [(0, 0)]);
      expect(await runtime.repository.readCloudMaterial('missing'), isNull);
    },
  );

  test('no-change work stays bounded from 100 to 10000 catalog rows', () async {
    var inserted = 0;
    for (final size in [100, 500, 1000, 5000, 10000]) {
      await _insertCatalogRows(database, inserted, size);
      inserted = size;
      final durations = <int>[];
      var requestsPerRun = 0;
      var requestBytesPerRun = 0;
      var responseBytesPerRun = 0;
      var writesPerRun = 0;
      for (var run = 0; run < 3; run++) {
        http.resetCounters();
        final writesBefore = await _sqliteTotalChanges(database);
        final stopwatch = Stopwatch()..start();
        final changed = await runtime.refresh();
        stopwatch.stop();
        durations.add(stopwatch.elapsedMilliseconds);
        requestsPerRun += http.requests.length;
        requestBytesPerRun += http.requestBytes;
        responseBytesPerRun += http.responseBytes;
        writesPerRun += await _sqliteTotalChanges(database) - writesBefore;
        expect(changed, isEmpty);
      }
      durations.sort();
      final median = durations[1];
      final p95 = durations[2];
      expect(requestsPerRun ~/ 3, 8);
      expect(writesPerRun, 0);
      // ignore: avoid_print
      print(
        'WP33_DELTA size=$size requests=${requestsPerRun ~/ 3} '
        'storage=0 requestBytes=${requestBytesPerRun ~/ 3} '
        'responseBytes=${responseBytesPerRun ~/ 3} sqliteRowChanges=0 '
        'medianMs=$median p95Ms=$p95',
      );
    }
  });

  test('material delta hydrates source then persists its cursor', () async {
    http.includeMaterialEvent = true;
    final publishedCatalogs = <bool>[];

    final changed = await runtime.refresh(
      onCatalog: () => publishedCatalogs.add(true),
    );

    expect(changed.map((item) => item.materialId), ['material-1']);
    expect(publishedCatalogs, [true]);
    expect(
      (await runtime.repository.readCloudMaterial('material-1'))?.title,
      'Delta material',
    );
    final cursor = await deltaStore.readCursor(
      const SyncDeltaScope(
        projectId: project,
        localUid: localUid,
        cloudOwnerUid: ownerUid,
        entityScope: 'materials',
      ),
    );
    expect(cursor?.createdAt, '2026-12-04T00:00:01.000Z');
    expect(http.requests, hasLength(9)); // 8 feed queries + 1 source read.
  });

  test('expired reconciliation runs a full catalog refresh then resumes delta', () async {
    final lastReconciledAt = DateTime.now()
        .subtract(const Duration(days: 2))
        .millisecondsSinceEpoch;
    await database.customStatement(
      'UPDATE sync_delta_state SET last_reconciled_at_ms = ?',
      [lastReconciledAt],
    );

    final reconciledCatalog = await runtime.refresh();
    expect(reconciledCatalog, isEmpty);
    expect(http.requests, hasLength(1));
    expect(http.requests.single.$1, 'GET');
    expect(
      http.requests.single.$2.path,
      endsWith('/users/cloud-owner/materials'),
    );

    final refreshedAt =
        (await database
                .customSelect(
                  'SELECT last_reconciled_at_ms FROM sync_delta_state LIMIT 1',
                )
                .getSingle())
            .read<int>('last_reconciled_at_ms');
    expect(refreshedAt, greaterThan(lastReconciledAt));

    http.resetCounters();
    await runtime.refresh();
    expect(http.requests, hasLength(8));
    expect(http.requests.every((request) => request.$1 == 'POST'), isTrue);
  });

  test('disallowed reconciliation keeps its deadline pending', () async {
    final lastReconciledAt = DateTime.now()
        .subtract(const Duration(days: 2))
        .millisecondsSinceEpoch;
    await database.customStatement(
      'UPDATE sync_delta_state SET last_reconciled_at_ms = ?',
      [lastReconciledAt],
    );

    await runtime.refresh(allowReconciliation: false);

    expect(http.requests, hasLength(8));
    final persistedAt =
        (await database
                .customSelect(
                  'SELECT last_reconciled_at_ms FROM sync_delta_state LIMIT 1',
                )
                .getSingle())
            .read<int>('last_reconciled_at_ms');
    expect(persistedAt, lastReconciledAt);
  });

  test(
    'failed material hydration leaves the staged event and cursor replayable',
    () async {
      http.includeMaterialEvent = true;
      http.invalidMaterialDocument = true;

      await expectLater(runtime.refresh(), throwsA(isA<SyncFailure>()));

      const scope = SyncDeltaScope(
        projectId: project,
        localUid: localUid,
        cloudOwnerUid: ownerUid,
        entityScope: 'materials',
      );
      expect(await deltaStore.readCursor(scope), isNull);
      expect(await deltaStore.pendingEvents(scope), hasLength(1));
    },
  );
}

final class _Session implements FirebaseIdentitySession {
  @override
  String get uid => 'local-reader';
  @override
  String get cloudUid => 'cloud-owner';
  @override
  bool get isReadOnly => true;
  @override
  Future<SyncIdentity?> currentIdentity() async => SyncIdentity(uid);
  @override
  Future<String> tokenFor(String expectedUid) async => 'fake-token';
}

final class _Consent implements SyncConsentProvider {
  const _Consent();
  @override
  Future<bool> isCloudSyncEnabled(String uid) async => true;
}

final class _EmptyHttp extends FirebaseHttp {
  _EmptyHttp() : super.platform();
  final requests = <(String, Uri)>[];
  bool includeMaterialEvent = false;
  bool invalidMaterialDocument = false;
  bool _materialEventReturned = false;
  int requestBytes = 0;
  int responseBytes = 0;

  void resetCounters() {
    requests.clear();
    requestBytes = 0;
    responseBytes = 0;
  }

  @override
  Future<FirebaseResponse> send(
    String method,
    Uri uri, {
    Future<String> Function()? authorization,
    String? contentType,
    Map<String, String> headers = const {},
    List<int>? bytes,
    Stream<List<int>>? body,
    int? length,
  }) async {
    requests.add((method, uri));
    requestBytes += bytes?.length ?? 0;
    if (uri.pathSegments.last.endsWith(':runQuery')) {
      if (includeMaterialEvent &&
          !_materialEventReturned &&
          uri.path.endsWith('/syncChanges/materials:runQuery')) {
        _materialEventReturned = true;
        return _response(_materialEventPage());
      }
      return _response('[]');
    }
    if (method == 'GET' && uri.path.endsWith('/users/cloud-owner/materials')) {
      return _response('{"documents":[]}');
    }
    if (uri.path.endsWith('/materials/material-1')) {
      return _response(_materialDocument(invalid: invalidMaterialDocument));
    }
    if (method == 'GET') return _response('', statusCode: 404);
    return _response('[]');
  }

  FirebaseResponse _response(String value, {int statusCode = 200}) {
    final bytes = utf8.encode(value);
    responseBytes += bytes.length;
    return FirebaseResponse(statusCode, Stream.value(bytes));
  }

  @override
  void close() {}
}

String _materialEventPage() => jsonEncode([
  {
    'document': {
      'name': 'projects/demo-delta-runtime-test/databases/(default)/documents/users/cloud-owner/syncChanges/materials/events/event-1',
      'fields': {
        'protocolVersion': {'integerValue': '1'},
        'ownerId': {'stringValue': 'cloud-owner'},
        'eventId': {'stringValue': 'source-event-1'},
        'entityScope': {'stringValue': 'materials'},
        'entityId': {'stringValue': 'material-1'},
        'operation': {'stringValue': 'create'},
        'sourcePath': {'stringValue': 'users/cloud-owner/materials/material-1'},
        'sourceUpdateTime': {'stringValue': '2026-12-04T00:00:00.000Z'},
        'materialId': {'stringValue': 'material-1'},
        'createdAt': {'timestampValue': '2026-12-04T00:00:01.000Z'},
      },
    },
  },
  {'done': true},
]);

String _materialDocument({bool invalid = false}) => jsonEncode({
  'name': 'projects/demo-delta-runtime-test/databases/(default)/documents/users/cloud-owner/materials/material-1',
  'fields': {
    'schemaVersion': {'integerValue': '1'},
    'ownerId': {'stringValue': 'cloud-owner'},
    'status': {'stringValue': invalid ? 'notReady' : 'cloudReady'},
    'materialId': {'stringValue': 'material-1'},
    'title': {'stringValue': 'Delta material'},
    'audioAssetId': {'stringValue': 'asset-1'},
    'assetSha256': {'stringValue': 'a' * 64},
    'byteLength': {'integerValue': '10'},
    'mediaType': {'stringValue': 'audio/mp4'},
    'storagePath': {
      'stringValue': 'users/cloud-owner/assets/asset-1/${'a' * 64}',
    },
    'opId': {'stringValue': 'op-1'},
    'payloadHash': {'stringValue': 'b' * 64},
  },
});

Future<void> _insertCatalogRows(LocalDatabase database, int start, int end) =>
    database.transaction(() async {
      for (var index = start; index < end; index++) {
        final materialId = 'material-$index';
        final assetId = 'asset-$index';
        final sha256 = index.toRadixString(16).padLeft(64, '0');
        final item = CloudMaterialMetadata(
          materialId: materialId,
          title: 'Synthetic $index',
          assetId: assetId,
          sha256: sha256,
          byteLength: 10,
          mediaType: 'audio/mp4',
          storagePath: 'users/cloud-owner/assets/$assetId/$sha256',
          opId: 'op-$index',
          payloadHash: 'b' * 64,
        );
        await database.customStatement(
          '''INSERT INTO media_assets
        (owner_id, id, sha256, byte_length, media_type, relative_path, created_at_ms)
        VALUES (?, ?, ?, 10, 'audio/mp4', '', 1)''',
          ['local-reader', assetId, sha256],
        );
        await database.customStatement(
          '''INSERT INTO materials
        (owner_id, id, audio_asset_id, title, status, created_at_ms)
        VALUES (?, ?, ?, ?, 'localReady', 1)''',
          ['local-reader', materialId, assetId, item.title],
        );
        await database.customStatement(
          '''INSERT INTO material_sync_state
        (owner_id, material_id, state, last_synced_at_ms)
        VALUES (?, ?, 'cloudReady', 1)''',
          ['local-reader', materialId],
        );
        await database.customStatement(
          '''INSERT INTO cloud_material_catalog
        (owner_id, material_id, sha256, payload_json)
        VALUES (?, ?, ?, ?)''',
          [
            'local-reader',
            materialId,
            sha256,
            jsonEncode(item.toFirestoreDocument('cloud-owner')),
          ],
        );
      }
    });

Future<int> _sqliteTotalChanges(LocalDatabase database) async =>
    (await database.customSelect('SELECT total_changes() AS total').getSingle())
        .read<int>('total');

final class _SubtitleCache implements CloudSubtitleCacheRepository {
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

final class _MaterialCache implements CloudMaterialCacheRepository {
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

final class _UnusedMediaStore implements MediaStore {
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

final class _UnusedProgressRepository implements ProgressRepository {
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}
