import 'dart:async';
import 'dart:convert';

import 'package:drift/native.dart';
import 'package:crypto/crypto.dart';
import 'package:english_learning_player/features/learning_content/data/sqlite_learning_content_repository.dart';
import 'package:english_learning_player/features/sync/data/firebase_learning_sync.dart';

import '../learning_content/learning_repository_test.dart' show seed, original;

import 'package:english_learning_player/features/subtitles/domain/srt_parser.dart';
import 'package:english_learning_player/features/subtitles/domain/subtitle_models.dart';
import 'package:english_learning_player/core/db/account_scope.dart';
import 'package:english_learning_player/core/db/local_database.dart';
import 'package:english_learning_player/core/files/media_store.dart';
import 'package:english_learning_player/core/firebase/firebase_endpoint.dart';
import 'package:english_learning_player/core/sync/sync_contracts.dart';
import 'package:english_learning_player/core/sync/sync_delta_event.dart';
import 'package:english_learning_player/core/sync/sqlite_sync_outbox.dart';
import 'package:english_learning_player/core/sync/progress_policy.dart';
import 'package:english_learning_player/features/auth/data/firebase_identity_session.dart';
import 'package:english_learning_player/features/library/data/sqlite_material_repository.dart';
import 'package:english_learning_player/features/dictionary/data/firebase_word_bank_sync.dart';
import 'package:english_learning_player/features/dictionary/data/word_bank_repository.dart';
import 'package:english_learning_player/features/dictionary/domain/word.dart';
import 'package:english_learning_player/features/dictionary/domain/original_word_context.dart';
import 'package:english_learning_player/features/library/material_repository.dart';
import 'package:english_learning_player/features/progress/data/progress_repository.dart';
import 'package:english_learning_player/features/progress/data/sqlite_progress_repository.dart';
import 'package:english_learning_player/features/progress/services/progress_sync_coordinator.dart';
import 'package:english_learning_player/features/progress/domain/progress_models.dart';
import 'package:english_learning_player/features/sync/data/firebase_material_transport.dart';
import 'package:english_learning_player/features/sync/data/firebase_documents.dart';
import 'package:english_learning_player/features/sync/data/sync_diagnostics.dart';
import 'package:english_learning_player/features/sync/data/firebase_subtitle_sync.dart';
import 'package:english_learning_player/features/sync/data/firebase_sync_state_transport.dart';
import 'package:english_learning_player/features/sync/data/firebase_sync_v2_catalog_transport.dart';
import 'package:english_learning_player/features/sync/data/firebase_progress_snapshot_transport.dart';
import 'package:english_learning_player/features/sync/data/sqlite_sync_delta_store.dart';
import 'package:english_learning_player/features/sync/data/sqlite_sync_v2_store.dart';
import 'package:english_learning_player/features/sync/domain/account_snapshot.dart';
import 'package:english_learning_player/features/sync/services/cloud_material_download_service.dart';
import 'package:english_learning_player/features/sync/services/cloud_sync_coordinator.dart';
import 'package:english_learning_player/features/sync/services/firebase_sync_runtime.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:english_learning_player/features/sync/data/sqlite_sync_v3_store.dart';
import 'package:english_learning_player/features/sync/domain/sync_v3.dart';
import 'package:english_learning_player/features/sync/services/sync_v3_coordinator.dart';

import 'sync_v3_coordinator_test.dart' show FakeTransport, makeState;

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

  test('runtime queues full refresh behind retrieval-only pass', () async {
    final account = AccountScope(localUid, cloudUid: ownerUid);
    final store = SqliteSyncV3Store(
      database: database,
      scope: account,
      projectId: project,
    );
    final remote = FakeTransport();
    final v3 = SyncV3Coordinator(
      transport: remote,
      store: store,
      checkConsent: () async {},
      applyBaseline: (_, _) async {},
      applyEvents: (_, _) async {},
    );
    var deferredDrains = 0;
    final v3Runtime = FirebaseSyncRuntime(
      uid: ownerUid,
      scopeId: localUid,
      isReadOnly: true,
      syncV3Coordinator: v3,
      drainV3DeferredProgress: () async {
        deferredDrains++;
      },
      hasDueMedia: (_) async => false,
      transport: runtime.transport,
      downloader: runtime.downloader,
      consent: runtime.consent,
      repository: runtime.repository,
      subtitles: runtime.subtitles,
      progress: runtime.progress,
      progressTransport: null,
      progressCoordinator: null,
    );
    await v3Runtime.refresh();
    remote.states[SyncV3Domain.wordBank] = makeState(
      SyncV3Domain.wordBank,
      1,
      1,
    );
    final narrow = v3Runtime.refresh(triggerSource: 'feed_visible');
    final full = v3Runtime.refresh(triggerSource: 'automatic');
    final duplicate = v3Runtime.refresh(triggerSource: 'automatic');
    expect(identical(full, duplicate), isTrue);
    await Future.wait([narrow, full, duplicate]);
    expect((await store.read(SyncV3Domain.wordBank))!.revision, 1);
    expect(v3Runtime.wordBankChanged, isTrue);
    expect(deferredDrains, 2);
    expect(remote.manifestReads, 3);
  });

  test(
    'lazy word bank pulls only on entry, not periodic catalog refresh',
    () async {
      final account = AccountScope(localUid, cloudUid: ownerUid);
      final store = SqliteSyncV3Store(
        database: database,
        scope: account,
        projectId: project,
      );
      final remote = FakeTransport();
      final v3 = SyncV3Coordinator(
        transport: remote,
        store: store,
        checkConsent: () async {},
        applyBaseline: (_, _) async {},
        applyEvents: (_, _) async {},
      );
      var deferredDrains = 0;
      final v3Runtime = FirebaseSyncRuntime(
        uid: ownerUid,
        scopeId: localUid,
        isReadOnly: true,
        syncV3Coordinator: v3,
        lazyWordBankPull: true,
        drainV3DeferredProgress: () async {
          deferredDrains++;
        },
        hasDueMedia: (_) async => false,
        transport: runtime.transport,
        downloader: runtime.downloader,
        consent: runtime.consent,
        repository: runtime.repository,
        subtitles: runtime.subtitles,
        progress: runtime.progress,
        progressTransport: null,
        progressCoordinator: null,
      );
      await v3Runtime.refresh(triggerSource: 'automatic');
      expect(remote.reads[SyncV3Domain.wordBank], isNull);
      expect(await store.read(SyncV3Domain.wordBank), isNull);
      final catalogReads = remote.reads[SyncV3Domain.catalog];
      final progressReads = remote.reads[SyncV3Domain.progress];
      expect(await v3Runtime.refreshWordBankOnDemand(), isTrue);
      expect(remote.reads[SyncV3Domain.wordBank], 1);
      expect(remote.reads[SyncV3Domain.catalog], catalogReads);
      expect(remote.reads[SyncV3Domain.progress], progressReads);
      remote.states[SyncV3Domain.wordBank] = makeState(
        SyncV3Domain.wordBank,
        1,
        1,
      );
      await v3Runtime.refresh(triggerSource: 'automatic');
      expect((await store.read(SyncV3Domain.wordBank))!.revision, 0);
      await v3Runtime.refreshWordBankOnDemand();
      expect((await store.read(SyncV3Domain.wordBank))!.revision, 1);
      expect(remote.reads[SyncV3Domain.wordBank], 2);
      expect(deferredDrains, 2);
    },
  );

  test(
    'deferred context discovery makes idle background word queue local only',
    () async {
      final bank = WordBankRepository(database, ownerId: localUid);
      await database.customStatement(
        'INSERT INTO dictionary_context_scan_state(owner_id,source_revision,processed_revision) VALUES (?,1,0)',
        [localUid],
      );
      expect(await bank.hasDirtyContextScan(), isTrue);
      final sync = FirebaseWordBankSync(
        uid: ownerUid,
        documents: runtime.transport.documents,
        local: bank,
        consent: runtime.consent,
        readOnly: false,
        deferContextDiscovery: true,
      );
      final before = http.requests.length;
      expect(await sync.run(refresh: false), isFalse);
      expect(http.requests.length, before);
      expect(await bank.hasDirtyContextScan(), isTrue);
    },
  );

  test('lazy context policy still uploads explicit save and removal without page pull', () async {
    final bank = WordBankRepository(database, ownerId: localUid);
    http.acceptAuditWordCommit = true;
    final sync = FirebaseWordBankSync(
      uid: ownerUid,
      documents: runtime.transport.documents,
      local: bank,
      consent: runtime.consent,
      readOnly: false,
      deferContextDiscovery: true,
    );
    await bank.save(
      const Word(
        word: 'auditword',
        pronunciations: WordPronunciations(),
        entries: [],
      ),
    );
    await sync.run(refresh: false);
    expect(await bank.pending(), isEmpty);
    expect(http.auditWord!['revision'], 1);
    expect(http.auditWord!['payload'], isNotEmpty);
    await bank.remove('auditword');
    await sync.run(refresh: false);
    expect(await bank.pending(), isEmpty);
    expect(http.auditWord!['revision'], 2);
    expect(http.auditWord!['payload'], '');
    expect(
      http.requests
          .where(
            (r) => r.$1 == 'POST' && r.$2.path.endsWith('/documents:commit'),
          )
          .length,
      2,
    );
    expect(
      http.requests.where(
        (r) =>
            r.$1 == 'GET' &&
            (r.$2.path.endsWith('/wordBank') ||
                r.$2.path.endsWith('/wordContexts')),
      ),
      isEmpty,
    );
  });

  test('word queue reports point read attempts on conflict', () async {
    final bank = WordBankRepository(database, ownerId: localUid);
    await bank.save(
      const Word(
        word: 'auditword',
        pronunciations: WordPronunciations(),
        entries: [],
      ),
    );
    final pending = (await bank.pending()).single.change;
    http.auditWord = {
      'schemaVersion': 1,
      'ownerId': ownerUid,
      'word': 'auditword',
      'payload': '',
      'savedAtMs': 100,
      'opId': 'remote-delete',
      'revision': pending.revision + 1,
    };
    final metrics = <FirebaseWordBankSyncMetrics>[];
    final sync = FirebaseWordBankSync(
      uid: ownerUid,
      documents: runtime.transport.documents,
      local: bank,
      consent: runtime.consent,
      readOnly: false,
      onMetrics: metrics.add,
    );
    await sync.run(refresh: false);
    expect(metrics.single.targetedDocumentReads, 1);
    expect((await bank.conflicts.list()).single.local, pending);
    expect(await bank.list(), isEmpty);
    expect(await bank.pending(), isEmpty);
    expect(
      http.requests
          .where(
            (r) => r.$1 == 'GET' && r.$2.path.endsWith('/wordBank/auditword'),
          )
          .length,
      1,
    );
  });

  test(
    'idle manual media pass skips the Firestore collection access query',
    () async {
      final account = AccountScope(localUid, cloudUid: ownerUid);
      final outbox = SqliteSyncOutbox(scope: account, db: database);
      final coordinator = CloudSyncCoordinator(
        scope: account,
        identityProvider: _Session(),
        consentProvider: runtime.consent,
        outbox: outbox,
        materials: runtime.repository,
        mediaStore: _UnusedMediaStore(),
        transport: runtime.transport,
      );
      var due = false;
      final writableRuntime = FirebaseSyncRuntime(
        uid: ownerUid,
        scopeId: localUid,
        isReadOnly: false,
        hasDueMedia: (_) async => due,
        transport: runtime.transport,
        coordinator: coordinator,
        downloader: runtime.downloader,
        consent: runtime.consent,
        repository: runtime.repository,
        subtitles: runtime.subtitles,
        progress: runtime.progress,
        progressTransport: null,
        progressCoordinator: null,
      );

      expect(await writableRuntime.sync(mediaOnly: true), SyncRunResult.idle);
      expect(http.requests, isEmpty);

      due = true;
      expect(await writableRuntime.sync(mediaOnly: true), SyncRunResult.idle);
      expect(http.requests, hasLength(1));
      expect(
        http.requests.single.$2.path,
        endsWith('/users/cloud-owner/materials'),
      );
      expect(http.requests.single.$2.queryParameters['pageSize'], '1');
    },
  );

  test('word context collision repairs exact pending legacy row and resumes after transient failure', () async {
    final bank = WordBankRepository(database, ownerId: localUid);
    const context = OriginalWordContext(
      materialId: 'lesson',
      materialTitle: 'Lesson',
      startMs: 100,
      endMs: 900,
      english: 'We refine and review.',
      translations: ['我們精進與複習。'],
    );
    final payload = jsonEncode(context.toJson());
    final legacy = WordBankRepository.contextIdForPayload(payload);
    final newId = WordBankRepository.contextIdForPayload(
      payload,
      word: 'review',
    );
    expect(newId, isNot(legacy));
    expect(
      newId,
      isNot(WordBankRepository.contextIdForPayload(payload, word: 'refine')),
    );
    final remote = {
      'schemaVersion': 1,
      'ownerId': ownerUid,
      'word': 'refine',
      'contextId': legacy,
      'payload': payload,
    };
    http.contextRecords[legacy] = remote;
    await database.customStatement(
      'INSERT INTO dictionary_word_contexts (owner_id,word,context_id,payload_json,pending,created_at_ms) VALUES (?,?,?,?,?,?)',
      [localUid, 'review', legacy, payload, 1, 100],
    );
    FirebaseWordBankSync sync() => FirebaseWordBankSync(
      uid: ownerUid,
      documents: runtime.transport.documents,
      local: bank,
      consent: runtime.consent,
      readOnly: false,
    );
    http.failContextWrite = true;
    await expectLater(
      sync().run(refresh: false),
      throwsA(
        isA<SyncFailure>().having((e) => e.code, 'code', 'firebase_http_503'),
      ),
    );
    expect(http.contextRecords[legacy], remote);
    expect(http.contextRecords.containsKey(newId), isFalse);
    expect((await bank.pendingContexts()).single.contextId, newId);
    expect((await bank.pendingContexts()).single.payload, payload);
    http.failContextWrite = false;
    expect(await sync().run(refresh: false), isTrue);
    expect(await bank.pendingContexts(), isEmpty);
    expect(http.contextRecords[legacy], remote);
    expect(http.contextRecords[newId]?['word'], 'review');
    expect(http.contextRecords[newId]?['payload'], payload);
    expect(
      await bank.mergeContexts([
        (word: 'refine', contextId: legacy, payload: payload),
        (word: 'review', contextId: newId, payload: payload),
      ]),
      isTrue,
    );
    expect(
      (await bank.acknowledgedIdentities()).contexts,
      containsAll([legacy, newId]),
    );
    expect(
      safeSyncCode('word_context_id_collision'),
      'word_context_id_collision',
    );
  });

  test(
    'V2 word bank bootstrap, idle, delta, retry and pending protection',
    () async {
      final account = AccountScope(localUid, cloudUid: ownerUid);
      final store = SqliteSyncV2Store(
        database: database,
        scope: account,
        projectId: project,
      );
      final bank = WordBankRepository(database, ownerId: localUid);
      final sync = FirebaseWordBankSync(
        uid: ownerUid,
        documents: runtime.transport.documents,
        local: bank,
        consent: runtime.consent,
        readOnly: true,
      );
      final v2 = FirebaseSyncRuntime(
        uid: ownerUid,
        scopeId: localUid,
        isReadOnly: true,
        deltaStore: deltaStore,
        accountSnapshotTransport: _SnapshotTransport(),
        syncStateTransport: FirebaseSyncStateTransport(
          runtime.transport.documents,
        ),
        syncV2Store: store,
        syncV2CatalogTransport: FirebaseSyncV2CatalogTransport(
          runtime.transport.documents,
        ),
        wordBank: sync,
        hasDueMedia: (_) async => false,
        transport: runtime.transport,
        downloader: runtime.downloader,
        consent: runtime.consent,
        repository: runtime.repository,
        subtitles: runtime.subtitles,
        progress: runtime.progress,
        progressTransport: null,
        progressCoordinator: null,
      );
      const word = Word(
        word: 'example',
        pronunciations: WordPronunciations(),
        entries: [],
      );
      Map<String, Object?> record(int revision, {bool removed = false}) => {
        'schemaVersion': 1,
        'ownerId': ownerUid,
        'word': 'example',
        'payload': removed
            ? ''
            : jsonEncode({
                'word': 'example',
                'pronunciations': {},
                'entries': [],
              }),
        'savedAtMs': 100,
        'revision': revision,
        'opId': 'remote-$revision',
      };
      Map<String, Object?> event(
        int sequence,
        Map<String, Object?> value, {
        String scope = 'wordBank',
        String id = 'example',
      }) => {
        'protocolVersion': 2,
        'epoch': 3,
        'sequence': sequence,
        'entityScope': scope,
        'entityId': id,
        'operation': 'upsert',
        'payload': {
          'scope': scope,
          'id': id,
          'operation': 'upsert',
          'record': value,
        },
      };
      http.syncStateWordBankReady = true;
      final generation = 'a' * 32;
      http.wordBankSnapshotManifest = {
        'schemaVersion': 1,
        'ownerId': ownerUid,
        'revision': 0,
        'generation': generation,
        'chunkCount': 1,
        'entryCount': 1,
      };
      http.wordBankSnapshotChunks = [
        {
          'schemaVersion': 1,
          'ownerId': ownerUid,
          'revision': 0,
          'generation': generation,
          'index': 0,
          'entries': [
            {'scope': 'wordBank', 'id': 'example', 'record': record(1)},
          ],
        },
      ];
      http.failWordBankChunk = true;
      expect((await v2.refresh()).single.materialId, 'snapshot-material');
      expect(v2.wordBankV2Issue, isNotNull);
      expect(await bank.list(), isEmpty);
      http.failWordBankChunk = false;
      http.resetCounters();
      await v2.refresh();
      expect(http.requests, hasLength(3));
      expect(
        http.requests.any(
          (request) => request.$2.path.contains('/wordBankChunks/'),
        ),
        isTrue,
      );
      expect(v2.wordBankV2Issue, isNull);
      expect((await bank.list()).single.key, 'example');
      expect(v2.wordBankChanged, isTrue);

      http.resetCounters();
      await v2.refresh();
      expect(http.requests.single.$2.path, endsWith('/syncV2/state'));

      const context = OriginalWordContext(
        materialId: 'snapshot-material',
        materialTitle: 'Lesson',
        startMs: 0,
        endMs: 1000,
        english: 'An example.',
        translations: ['Example translation'],
      );
      final contextPayload = jsonEncode(context.toJson());
      final contextId = WordBankRepository.contextIdForPayload(contextPayload);
      http.wordBankEvents = [
        event(
          1,
          {
            'schemaVersion': 1,
            'ownerId': ownerUid,
            'word': 'example',
            'contextId': contextId,
            'payload': contextPayload,
          },
          scope: 'wordContexts',
          id: contextId,
        ),
      ];
      http.syncStateWordBankRevision = 1;
      http.failWordBankDelta = true;
      await v2.refresh();
      expect(v2.wordBankV2Issue, isNotNull);
      expect((await store.read())!.wordBankRevision, 0);
      http.failWordBankDelta = false;
      http.resetCounters();
      await v2.refresh();
      expect(http.requests, hasLength(2));
      expect((await store.read())!.wordBankRevision, 1);
      expect((await bank.list()).single.originalContexts, hasLength(1));

      http.wordBankEvents.add(event(2, record(2, removed: true)));
      http.syncStateWordBankRevision = 2;
      await v2.refresh();
      expect(await bank.list(), isEmpty);
      expect((await store.read())!.wordBankRevision, 2);
      await bank.save(word);
      http.wordBankEvents.add(event(3, record(3, removed: true)));
      http.syncStateWordBankRevision = 3;
      await v2.refresh();
      expect((await bank.list()).single.key, 'example');
      expect(await bank.pending(), hasLength(1));
      expect((await store.read())!.wordBankRevision, 3);

      http.wordBankEvents.clear();
      http.wordBankBaseline = [record(4, removed: true)];
      http.wordContextBaseline = [];
      http.syncStateWordBankRevision = 5;
      await v2.refresh();
      expect(v2.wordBankV2Issue, isNull);
      expect((await store.read())!.wordBankRevision, 5);
      expect(await bank.pending(), hasLength(1));
      expect((await bank.list()).single.key, 'example');

      // A device offline across compaction recovers from the new generation,
      // not from the removed event prefix or a full canonical collection scan.
      http.syncStateWordBankRevision = 110;
      http.wordBankSnapshotManifest = {
        ...http.wordBankSnapshotManifest!,
        'revision': 110,
        'generation': 'b' * 32,
      };
      http.wordBankSnapshotChunks = [
        {
          ...http.wordBankSnapshotChunks.single,
          'revision': 110,
          'generation': 'b' * 32,
          'entries': [
            {
              'scope': 'wordBank',
              'id': 'example',
              'record': record(5, removed: true),
            },
          ],
        },
      ];
      http.failWordBankBaseline = true;
      http.resetCounters();
      await v2.refresh();
      expect(v2.wordBankV2Issue, isNull);
      expect((await store.read())!.wordBankRevision, 110);
      expect(await bank.pending(), hasLength(1));
      expect((await bank.list()).single.key, 'example');
      expect(
        http.requests.any(
          (request) => request.$2.path.contains('/wordBankChunks/'),
        ),
        isTrue,
      );

      // A backlog is consumed in bounded pages with a durable cursor.
      http.wordBankEvents = [
        for (var seq = 111; seq <= 235; seq++)
          event(seq, record(seq, removed: true)),
      ];
      http.syncStateWordBankRevision = 235;
      http.resetCounters();
      await v2.refresh();
      expect((await store.read())!.wordBankRevision, 210);
      expect(
        http.requests.where(
          (request) => request.$2.path.endsWith('/wordBankEvents:runQuery'),
        ),
        hasLength(4),
      );
      http.resetCounters();
      await v2.refresh();
      expect((await store.read())!.wordBankRevision, 235);
      expect(
        http.requests.where(
          (request) => request.$2.path.endsWith('/wordBankEvents:runQuery'),
        ),
        hasLength(1),
      );
      expect(await bank.pending(), hasLength(1));
    },
  );

  test('playback reuses verified local subtitle manifest; changed or forced fetch reads cloud', () async {
    final account = AccountScope(localUid, cloudUid: ownerUid);
    final store = SqliteSyncV2Store(
      database: database,
      scope: account,
      projectId: project,
    );
    final repository = runtime.repository;
    await repository.applyAccountSnapshot(
      projectId: project,
      snapshot: await _SnapshotTransport().fetch(ownerUid),
      initializedAtMs: 1,
    );
    final bytes = utf8.encode('1\n00:00:00,000 --> 00:00:01,000\nHello\n');
    final manifest = <String, Object?>{
      'languageTag': 'en',
      'sha256': sha256.convert(bytes).toString(),
      'byteLength': bytes.length,
      'revision': 1,
      'offsetMs': 0,
      'cueProjection': 'original',
    };
    await database.customStatement(
      'INSERT INTO sync_v2_manifest_catalog (owner_id, scope, entity_id, payload_json) VALUES (?, ?, ?, ?)',
      [localUid, 'subtitles', 'snapshot-material:en', jsonEncode(manifest)],
    );
    await repository.saveDownloadedSubtitleTrack(
      SubtitleTrack(
        id: '2a9f4d41-f8e1-5f62-8c4a-9ab54a331206',
        ownerId: localUid,
        materialId: 'snapshot-material',
        languageTag: 'en',
        sourceName: 'cloud-en.srt',
        originalBytes: bytes,
        revision: 1,
        offsetMs: 0,
        selectionMode: SubtitleSelectionMode.automatic,
        isSelected: true,
        cues: const SrtParser().parse(bytes).cues,
      ),
    );
    final playback = FirebaseSyncRuntime(
      uid: ownerUid,
      scopeId: localUid,
      syncV2Store: store,
      hasDueMedia: (_) async => false,
      transport: runtime.transport,
      downloader: runtime.downloader,
      consent: runtime.consent,
      repository: repository,
      subtitles: FirebaseSubtitleSync(
        uid: ownerUid,
        localOwnerUid: localUid,
        documents: runtime.transport.documents,
        objects: runtime.transport.objects,
        repository: repository,
        consent: runtime.consent,
      ),
      progress: runtime.progress,
      progressTransport: null,
      progressCoordinator: null,
    );
    http.resetCounters();
    for (var i = 0; i < 10; i++) {
      await playback.preparePlaybackSubtitles(
        'snapshot-material',
        onDownload: () {},
      );
    }
    expect(http.requests, isEmpty);
    await playback.preparePlaybackSubtitles(
      'snapshot-material',
      onDownload: () {},
      force: true,
    );
    expect(http.requests, hasLength(1));
    http.resetCounters();
    manifest['sha256'] = 'b' * 64;
    await database.customStatement(
      'UPDATE sync_v2_manifest_catalog SET payload_json = ? WHERE owner_id = ? AND scope = ? AND entity_id = ?',
      [jsonEncode(manifest), localUid, 'subtitles', 'snapshot-material:en'],
    );
    await playback.preparePlaybackSubtitles(
      'snapshot-material',
      onDownload: () {},
    );
    expect(http.requests, hasLength(1));
  });

  test('playback reuses verified selected learning revision', () async {
    final account = AccountScope(localUid, cloudUid: ownerUid);
    final store = SqliteSyncV2Store(
      database: database,
      scope: account,
      projectId: project,
    );
    final repository = runtime.repository;
    await repository.applyAccountSnapshot(
      projectId: project,
      snapshot: await _SnapshotTransport().fetch(ownerUid),
      initializedAtMs: 1,
    );
    await seed(database, account, 'snapshot-material');
    final writer = SqliteLearningContentRepository(
      scope: AccountScope(localUid),
      database: database,
    );
    final rev = await writer.publish('snapshot-material', original());
    final bytes = (await writer.exportRevision(
      'snapshot-material',
      rev.documentId,
    ))!;
    await database.customStatement(
      'INSERT INTO sync_v2_manifest_catalog (owner_id, scope, entity_id, payload_json) VALUES (?, ?, ?, ?)',
      [
        localUid,
        'learning',
        'snapshot-material',
        jsonEncode({
          'documentId': rev.documentId,
          'sha256': sha256.convert(bytes).toString(),
          'byteLength': bytes.length,
        }),
      ],
    );
    final reader = SqliteLearningContentRepository(
      scope: account,
      database: database,
    );
    expect((await reader.current('snapshot-material'))?.canLocate, true);
    final playback = FirebaseSyncRuntime(
      uid: ownerUid,
      scopeId: localUid,
      syncV2Store: store,
      hasDueMedia: (_) async => false,
      transport: runtime.transport,
      downloader: runtime.downloader,
      consent: runtime.consent,
      repository: repository,
      subtitles: runtime.subtitles,
      learning: FirebaseLearningSync(
        uid: ownerUid,
        documents: runtime.transport.documents,
        objects: runtime.transport.objects,
        repository: reader,
        consent: runtime.consent,
        readOnly: true,
      ),
      progress: runtime.progress,
      progressTransport: null,
      progressCoordinator: null,
    );
    http.resetCounters();
    for (var i = 0; i < 10; i++) {
      await playback.preparePlaybackLearning('snapshot-material');
    }
    expect(http.requests, isEmpty);
  });

  test('snapshot bootstrap avoids legacy reads and ten idle polls each issue one Sync State GET', () async {
    final account = AccountScope(localUid, cloudUid: ownerUid);
    final v2Store = SqliteSyncV2Store(
      database: database,
      scope: account,
      projectId: project,
    );
    final snapshotTransport = _SnapshotTransport()..fail = true;
    final progressRepository = SqliteProgressRepository(
      scope: account,
      db: database,
    );
    final v2Runtime = FirebaseSyncRuntime(
      uid: ownerUid,
      scopeId: localUid,
      isReadOnly: true,
      deltaStore: deltaStore,
      accountSnapshotTransport: snapshotTransport,
      syncStateTransport: FirebaseSyncStateTransport(
        runtime.transport.documents,
      ),
      syncV2Store: v2Store,
      syncV2CatalogTransport: FirebaseSyncV2CatalogTransport(
        runtime.transport.documents,
      ),
      progressSnapshotTransport: FirebaseProgressSnapshotTransport(
        documents: runtime.transport.documents,
        session: _Session(),
      ),
      hasDueMedia: (_) async => false,
      transport: runtime.transport,
      downloader: runtime.downloader,
      consent: runtime.consent,
      repository: runtime.repository,
      subtitles: runtime.subtitles,
      progress: progressRepository,
      progressTransport: null,
      progressCoordinator: null,
    );

    await expectLater(
      v2Runtime.refresh(),
      throwsA(
        isA<SyncFailure>().having(
          (error) => error.code,
          'code',
          'account_snapshot_not_ready',
        ),
      ),
    );
    expect(http.requests, isEmpty);
    expect(await v2Store.read(), isNull);
    snapshotTransport.fail = false;
    http.syncStateProgressRevision = 2;
    final initial = await v2Runtime.refresh();
    expect(initial.map((item) => item.materialId), ['snapshot-material']);
    expect(http.requests, hasLength(2));
    expect(http.requests[0].$2.path, endsWith('/syncV2/state'));
    expect(http.requests[1].$2.path, endsWith('/snapshots/progress'));
    expect(await v2Store.read(), isNotNull);
    expect(await progressRepository.canonical('snapshot-material'), isNotNull);
    expect((await v2Store.read())?.progressRevision, 2);

    http.resetCounters();
    for (var round = 0; round < 10; round++) {
      final catalog = await v2Runtime.refresh(triggerSource: 'automatic');
      expect(catalog.map((item) => item.materialId), ['snapshot-material']);
      expect(http.requests, hasLength(round + 1));
      final request = http.requests.last;
      expect(request.$1, 'GET');
      expect(request.$2.pathSegments, [
        'v1',
        'projects',
        project,
        'databases',
        '(default)',
        'documents',
        'users',
        ownerUid,
        'syncV2',
        'state',
      ]);
    }
    expect(http.requests, hasLength(10));

    http.resetCounters();
    http.syncStateCatalogRevision = 18;
    http.includeV2CatalogEvent = true;
    final changed = await v2Runtime.refresh(triggerSource: 'automatic');
    expect(changed, hasLength(1));
    expect(changed.single.title, 'Updated from payload');
    expect((await v2Store.read())?.catalogRevision, 18);
    expect(http.requests, hasLength(2));
    expect(http.requests[0].$1, 'GET');
    expect(http.requests[1].$1, 'POST');
    expect(http.requests[1].$2.path, endsWith('/catalogEvents:runQuery'));
    expect(
      http.requests.any(
        (request) => request.$2.path.endsWith('/materials/snapshot-material'),
      ),
      isFalse,
    );

    http.resetCounters();
    http.syncStateProgressRevision = 3;
    http.includeV2CatalogEvent = false;
    await v2Runtime.refresh(triggerSource: 'automatic');
    expect(http.requests, hasLength(2));
    expect(http.requests[0].$2.path, endsWith('/syncV2/state'));
    expect(http.requests[1].$2.path, endsWith('/snapshots/progress'));
    expect(
      await (v2Runtime.progress as SqliteProgressRepository).canonical(
        'snapshot-material',
      ),
      isNotNull,
    );
    expect((await v2Store.read())?.progressRevision, 3);

    // A compacted prefix can leave no events, or a page that starts later.
    http.syncStateCatalogRevision = 20;
    snapshotTransport.revision = 20;
    await v2Runtime.refresh(triggerSource: 'automatic');
    expect((await v2Store.read())?.catalogRevision, 20);
    expect((await v2Store.read())?.progressRevision, 3);

    http.syncStateCatalogRevision = 22;
    http.v2EventSequence = 22;
    http.includeV2CatalogEvent = true;
    snapshotTransport.revision = 22;
    await v2Runtime.refresh(triggerSource: 'automatic');
    expect((await v2Store.read())?.catalogRevision, 22);

    http.syncStateCatalogRevision = 24;
    http.includeV2CatalogEvent = false;
    await expectLater(
      v2Runtime.refresh(triggerSource: 'automatic'),
      throwsA(
        isA<SyncFailure>().having(
          (error) => error.code,
          'code',
          'sync_v2_snapshot_stale',
        ),
      ),
    );
    expect((await v2Store.read())?.catalogRevision, 22);
    snapshotTransport.revision = 24;
    snapshotTransport.epoch = 4;
    await expectLater(
      v2Runtime.refresh(triggerSource: 'automatic'),
      throwsA(
        isA<SyncFailure>().having(
          (error) => error.code,
          'code',
          'sync_v2_snapshot_stale',
        ),
      ),
    );
    expect((await v2Store.read())?.catalogRevision, 22);

    // Invalid historical envelopes and payloads must recover once from
    // a current validated snapshot, not silently skip or advance the cursor.
    snapshotTransport.epoch = 3;
    http.syncStateCatalogRevision = 23;
    snapshotTransport.revision = 23;
    http.includeV2CatalogEvent = true;
    http.v2EventSequence = 23;
    http.invalidV2Envelope = true;
    await v2Runtime.refresh();
    expect((await v2Store.read())?.catalogRevision, 23);
    http.invalidV2Envelope = false;
    http.invalidV2Payload = true;
    http.v2EventSequence = 24;
    http.syncStateCatalogRevision = 24;
    snapshotTransport.revision = 23;
    await expectLater(
      v2Runtime.refresh(),
      throwsA(
        isA<SyncFailure>().having(
          (e) => e.code,
          'code',
          'sync_v2_snapshot_stale',
        ),
      ),
    );
    expect((await v2Store.read())?.catalogRevision, 23);
    snapshotTransport.revision = 24;
    await v2Runtime.refresh();
    expect((await v2Store.read())?.catalogRevision, 24);
    http.invalidV2Payload = false;
    http.includeV2CatalogEvent = false;
    snapshotTransport.epoch = 4;

    // A new epoch must bootstrap without losing an offline progress write.
    await progressRepository.recordCheckpoint(
      stream: (
        ownerId: account.ownerId,
        materialId: 'snapshot-material',
        deviceId: 'offline-device',
        sessionId: 'offline-session',
      ),
      positionMs: 1200,
      state: CheckpointState.paused,
      nowMs: 200,
    );
    final queuedBefore =
        (await database
                .customSelect(
                  "SELECT COUNT(*) AS count FROM sync_outbox WHERE entity_type = 'progress'",
                )
                .getSingle())
            .read<int>('count');
    expect(queuedBefore, 1);
    http.syncStateEpoch = 4;
    await v2Runtime.refresh(triggerSource: 'automatic');
    expect((await v2Store.read())?.epoch, 4);
    expect((await v2Store.read())?.catalogRevision, 24);
    expect((await v2Store.read())?.progressRevision, 3);
    final queuedAfter =
        (await database
                .customSelect(
                  "SELECT COUNT(*) AS count FROM sync_outbox WHERE entity_type = 'progress'",
                )
                .getSingle())
            .read<int>('count');
    expect(queuedAfter, queuedBefore);

    // A long-offline device uses the validated snapshot instead of replaying
    // a large catalog journal. No runQuery or per-material GET is necessary.
    http.resetCounters();
    http.syncStateCatalogRevision = 1024;
    snapshotTransport.revision = 1024;
    await v2Runtime.refresh(triggerSource: 'automatic');
    expect((await v2Store.read())?.catalogRevision, 1024);
    expect(
      http.requests.any(
        (request) => request.$2.path.endsWith('/catalogEvents:runQuery'),
      ),
      isFalse,
    );
    expect(http.requests.length, lessThanOrEqualTo(3));
  });

  for (final offline in [false, true]) {
    test('40-minute progress benchmark offline=$offline', () async {
      final scope = AccountScope(localUid, cloudUid: ownerUid);
      await database.customStatement(
        '''INSERT INTO media_assets
      (owner_id, id, sha256, byte_length, media_type, relative_path, created_at_ms)
      VALUES (?, 'progress-asset', ?, 1, 'audio/mp4', 'progress.m4a', 1)''',
        [localUid, 'a' * 64],
      );
      await database.customStatement(
        '''INSERT INTO materials
      (owner_id, id, audio_asset_id, title, status, created_at_ms)
      VALUES (?, 'progress-lesson', 'progress-asset', 'Progress', 'localReady', 1)''',
        [localUid],
      );
      final localProgress = SqliteProgressRepository(
        scope: scope,
        db: database,
      );
      final remote = _CountingProgressTransport();
      var syncClock = DateTime.utc(2026, 12, 4);
      final coordinator = ProgressSyncCoordinator(
        scope: scope,
        repository: localProgress,
        identityProvider: _Session(),
        consentProvider: const _Consent(),
        transport: remote,
        clock: () => syncClock,
        random: () => 0.5,
      );
      final progressRuntime = FirebaseSyncRuntime(
        uid: ownerUid,
        scopeId: localUid,
        isReadOnly: false,
        hasDueMedia: (_) async => false,
        transport: runtime.transport,
        coordinator: null,
        downloader: runtime.downloader,
        consent: runtime.consent,
        repository: runtime.repository,
        subtitles: runtime.subtitles,
        progress: localProgress,
        progressTransport: null,
        progressCoordinator: coordinator,
        clock: () => syncClock,
      );
      final stream = (
        ownerId: localUid,
        materialId: 'progress-lesson',
        deviceId: 'device',
        sessionId: 'session',
      );

      if (!offline) await progressRuntime.syncProgress(periodic: true);
      for (var i = 1; i <= 160; i++) {
        syncClock = syncClock.add(const Duration(seconds: 15));
        await localProgress.recordCheckpoint(
          stream: stream,
          positionMs: i * 15000,
          state: CheckpointState.playing,
          nowMs: syncClock.millisecondsSinceEpoch,
        );
        if (!offline) await progressRuntime.syncProgress(periodic: true);
      }
      final queued =
          (await database
                  .customSelect(
                    "SELECT COUNT(*) AS n FROM sync_outbox WHERE entity_type='progress' AND state='queued'",
                  )
                  .getSingle())
              .read<int>('n');
      final beforeFlush = remote.calls;
      expect(beforeFlush, offline ? 0 : 20);
      expect(queued, offline ? 1 : 0);
      await progressRuntime.syncProgress(force: true);
      expect(remote.calls, offline ? 1 : 20);
      // ignore: avoid_print
      print(
        'PHASE3_PROGRESS_BENCHMARK offline=$offline checkpoints=160 queued=$queued beforeFlush=$beforeFlush totalCommits=${remote.calls}',
      );
    });
  }

  test('automatic progress uploads are throttled to 120 seconds and priority flush bypasses the delay', () async {
    final scope = AccountScope(localUid, cloudUid: ownerUid);
    await database.customStatement(
      '''INSERT INTO media_assets
      (owner_id, id, sha256, byte_length, media_type, relative_path, created_at_ms)
      VALUES (?, 'progress-asset', ?, 1, 'audio/mp4', 'progress.m4a', 1)''',
      [localUid, 'a' * 64],
    );
    await database.customStatement(
      '''INSERT INTO materials
      (owner_id, id, audio_asset_id, title, status, created_at_ms)
      VALUES (?, 'progress-lesson', 'progress-asset', 'Progress', 'localReady', 1)''',
      [localUid],
    );
    final localProgress = SqliteProgressRepository(scope: scope, db: database);
    final remote = _CountingProgressTransport();
    var syncClock = DateTime.utc(2026, 12, 4);
    final coordinator = ProgressSyncCoordinator(
      scope: scope,
      repository: localProgress,
      identityProvider: _Session(),
      consentProvider: const _Consent(),
      transport: remote,
      clock: () => syncClock,
      random: () => 0.5,
    );
    final progressRuntime = FirebaseSyncRuntime(
      uid: ownerUid,
      scopeId: localUid,
      isReadOnly: false,
      hasDueMedia: (_) async => false,
      transport: runtime.transport,
      coordinator: null,
      downloader: runtime.downloader,
      consent: runtime.consent,
      repository: runtime.repository,
      subtitles: runtime.subtitles,
      progress: localProgress,
      progressTransport: null,
      progressCoordinator: coordinator,
      clock: () => syncClock,
    );
    final time = DateTime.utc(2026, 12, 4).millisecondsSinceEpoch;
    final stream = (
      ownerId: localUid,
      materialId: 'progress-lesson',
      deviceId: 'device',
      sessionId: 'session',
    );
    await localProgress.recordCheckpoint(
      stream: stream,
      positionMs: 15000,
      state: CheckpointState.playing,
      nowMs: time,
    );
    expect(await progressRuntime.syncProgress(), SyncRunResult.uploaded);
    expect(remote.calls, 1);
    await localProgress.recordCheckpoint(
      stream: stream,
      positionMs: 30000,
      state: CheckpointState.playing,
      nowMs: time + 15000,
    );
    syncClock = syncClock.add(const Duration(seconds: 15));
    expect(await progressRuntime.syncProgress(), SyncRunResult.idle);
    expect(remote.calls, 1);
    expect(
      await progressRuntime.syncProgress(force: true),
      SyncRunResult.uploaded,
    );
    expect(remote.calls, 2);

    syncClock = syncClock.add(const Duration(seconds: 119));
    await localProgress.recordCheckpoint(
      stream: stream,
      positionMs: 45000,
      state: CheckpointState.playing,
      nowMs: syncClock.millisecondsSinceEpoch,
    );
    expect(await progressRuntime.syncProgress(), SyncRunResult.idle);
    expect(remote.calls, 2);
    syncClock = syncClock.add(const Duration(seconds: 1));
    expect(await progressRuntime.syncProgress(), SyncRunResult.uploaded);
    expect(remote.calls, 3);

    final periodicRuntime = FirebaseSyncRuntime(
      uid: ownerUid,
      scopeId: localUid,
      isReadOnly: false,
      hasDueMedia: (_) async => false,
      transport: runtime.transport,
      coordinator: null,
      downloader: runtime.downloader,
      consent: runtime.consent,
      repository: runtime.repository,
      subtitles: runtime.subtitles,
      progress: localProgress,
      progressTransport: null,
      progressCoordinator: coordinator,
      clock: () => syncClock,
    );
    syncClock = syncClock.add(const Duration(seconds: 15));
    await localProgress.recordCheckpoint(
      stream: stream,
      positionMs: 60000,
      state: CheckpointState.playing,
      nowMs: syncClock.millisecondsSinceEpoch,
    );
    expect(
      await periodicRuntime.syncProgress(periodic: true),
      SyncRunResult.idle,
    );
    expect(remote.calls, 3);
    syncClock = syncClock.add(const Duration(seconds: 119));
    expect(
      await periodicRuntime.syncProgress(periodic: true),
      SyncRunResult.idle,
    );
    expect(remote.calls, 3);
    syncClock = syncClock.add(const Duration(seconds: 1));
    expect(
      await periodicRuntime.syncProgress(periodic: true),
      SyncRunResult.uploaded,
    );
    expect(remote.calls, 4);
  });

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

      await runtime.markWordBankFullRefreshSuccessful(
        highWater: {'wordBank': null, 'wordContexts': null},
      );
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
  bool includeV2CatalogEvent = false;
  bool invalidV2Envelope = false;
  bool invalidV2Payload = false;
  int v2EventSequence = 18;
  int syncStateEpoch = 3;
  int syncStateCatalogRevision = 17;
  int syncStateProgressRevision = 0;
  int syncStateWordBankRevision = 0;
  bool syncStateWordBankReady = false;
  List<Map<String, Object?>> wordBankBaseline = [];
  List<Map<String, Object?>> wordContextBaseline = [];
  List<Map<String, Object?>> wordBankEvents = [];
  bool failWordBankBaseline = false;
  bool failWordBankDelta = false;
  Map<String, Object?>? wordBankSnapshotManifest;
  List<Map<String, Object?>> wordBankSnapshotChunks = [];
  bool failWordBankChunk = false;
  final contextRecords = <String, Map<String, Object?>>{};
  Map<String, Object?>? auditWord;
  bool acceptAuditWordCommit = false;
  bool failContextWrite = false;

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
    if (method == 'GET' &&
        uri.path.endsWith('/wordBank/auditword') &&
        (auditWord != null || acceptAuditWordCommit)) {
      if (auditWord == null) return _response('', statusCode: 404);
      return _response(
        jsonEncode({
          'fields': _structuredFields(auditWord!),
          'updateTime': '2026-12-12T00:00:00Z',
        }),
      );
    }
    if (acceptAuditWordCommit &&
        method == 'POST' &&
        uri.path.endsWith('/documents:commit')) {
      final writes = jsonDecode(utf8.decode(bytes!))['writes'] as List;
      final update = writes.single['update'] as Map;
      expect(update['name'], endsWith('/wordBank/auditword'));
      final precondition = writes.single['currentDocument'] as Map;
      if (auditWord == null) {
        expect(precondition['exists'], false);
      } else {
        expect(precondition['updateTime'], '2026-12-12T00:00:00Z');
      }
      auditWord = FirebaseDocuments.decodeStructuredFields(
        update['fields'] as Map<String, dynamic>,
      );
      return _response('{}');
    }
    requestBytes += bytes?.length ?? 0;
    if (method == 'POST' && uri.path.endsWith('/catalogEvents:runQuery')) {
      final query = jsonDecode(utf8.decode(bytes!))['structuredQuery'];
      final filters = query['where']['compositeFilter']['filters'] as List;
      expect(filters[0]['fieldFilter']['op'], 'GREATER_THAN');
      expect(filters[1]['fieldFilter']['op'], 'LESS_THAN_OR_EQUAL');
      expect(
        int.parse(filters[1]['fieldFilter']['value']['integerValue'] as String),
        syncStateCatalogRevision,
      );
      return _response(
        includeV2CatalogEvent
            ? _v2CatalogEvent(
                v2EventSequence,
                invalidEnvelope: invalidV2Envelope,
                invalidPayload: invalidV2Payload,
              )
            : '[]',
      );
    }
    if (method == 'POST' && uri.path.endsWith('/wordBankEvents:runQuery')) {
      if (failWordBankDelta) return _response('', statusCode: 503);
      final query = jsonDecode(utf8.decode(bytes!))['structuredQuery'];
      final filters = query['where']['compositeFilter']['filters'] as List;
      final revision = int.parse(
        filters[0]['fieldFilter']['value']['integerValue'] as String,
      );
      final throughRevision = int.parse(
        filters[1]['fieldFilter']['value']['integerValue'] as String,
      );
      expect(filters[0]['fieldFilter']['op'], 'GREATER_THAN');
      expect(filters[1]['fieldFilter']['op'], 'LESS_THAN_OR_EQUAL');
      return _response(
        jsonEncode([
          for (final event
              in wordBankEvents
                  .where(
                    (event) =>
                        (event['sequence'] as int) > revision &&
                        (event['sequence'] as int) <= throughRevision,
                  )
                  .take(query['limit'] as int))
            {
              'document': {
                'name': '${uri.path}/e${event['sequence']}',
                'fields': _structuredFields(event),
              },
            },
        ]),
      );
    }
    if (method == 'GET' && uri.path.endsWith('/snapshots/wordBank')) {
      final manifest = wordBankSnapshotManifest;
      return manifest == null
          ? _response('', statusCode: 404)
          : _response(jsonEncode({'fields': _structuredFields(manifest)}));
    }
    if (method == 'GET' && uri.path.contains('/wordBankChunks/')) {
      if (failWordBankChunk) return _response('', statusCode: 503);
      final index = int.parse(uri.pathSegments.last.split('-').last);
      return _response(
        jsonEncode({
          'fields': _structuredFields(wordBankSnapshotChunks[index]),
        }),
      );
    }
    if (method == 'GET' &&
        (uri.path.endsWith('/wordBank') ||
            uri.path.endsWith('/wordContexts'))) {
      if (failWordBankBaseline) return _response('', statusCode: 503);
      return _response(
        jsonEncode({
          'documents': [
            for (final item
                in uri.path.endsWith('/wordBank')
                    ? wordBankBaseline
                    : wordContextBaseline)
              {'fields': _structuredFields(item)},
          ],
        }),
      );
    }
    if (uri.pathSegments.last.endsWith(':runQuery')) {
      if (includeMaterialEvent &&
          !_materialEventReturned &&
          uri.path.endsWith('/syncChanges/materials:runQuery')) {
        _materialEventReturned = true;
        return _response(_materialEventPage());
      }
      return _response('[]');
    }
    if (uri.path.contains('/wordContexts/')) {
      final id = uri.pathSegments.last;
      if (method == 'GET') {
        final existing = contextRecords[id];
        return existing == null
            ? _response('', statusCode: 404)
            : _response(jsonEncode({'fields': _structuredFields(existing)}));
      }
      if (method == 'PATCH') {
        if (failContextWrite) return _response('', statusCode: 503);
        if (contextRecords.containsKey(id)) {
          return _response('', statusCode: 409);
        }
        contextRecords[id] = FirebaseDocuments.decodeStructuredFields(
          jsonDecode(utf8.decode(bytes!))['fields'] as Map<String, dynamic>,
        );
        return _response('{}');
      }
    }
    if (method == 'GET' &&
        uri.path.endsWith('/users/cloud-owner/syncV2/state')) {
      return _response(
        jsonEncode({
          'fields': {
            'epoch': {'integerValue': '$syncStateEpoch'},
            'catalogRevision': {'integerValue': '$syncStateCatalogRevision'},
            'progressRevision': {'integerValue': '$syncStateProgressRevision'},
            'wordBankRevision': {'integerValue': '$syncStateWordBankRevision'},
            'wordBankReady': {'booleanValue': syncStateWordBankReady},
            'catalogReady': {'booleanValue': true},
            'progressReady': {'booleanValue': true},
          },
        }),
      );
    }
    if (method == 'GET' &&
        uri.path.endsWith('/users/cloud-owner/snapshots/progress')) {
      return _response(
        jsonEncode({
          'fields': _structuredFields({
            'schemaVersion': 1,
            'epoch': syncStateEpoch,
            'revision': syncStateProgressRevision,
            'highWater': syncStateProgressRevision,
            'entries': [
              {
                'materialId': 'snapshot-material',
                'revision': syncStateProgressRevision,
                'checkpoint': {
                  'ownerId': 'cloud-owner',
                  'materialId': 'snapshot-material',
                  'deviceId': 'cloud-device',
                  'sessionId': 'cloud-session',
                  'positionMs': 812,
                  'state': 'paused',
                  'sequence': 3,
                  'baseRevision': 1,
                },
              },
            ],
          }),
        }),
      );
    }
    if (method == 'GET' &&
        (uri.path.endsWith('/users/cloud-owner/materials') ||
            uri.path.endsWith('/materials/snapshot-material/subtitleTracks'))) {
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

final class _SnapshotTransport implements AccountSnapshotTransport {
  int calls = 0;
  bool fail = false;
  int revision = 17;
  int epoch = 3;

  @override
  Future<AccountSnapshot> fetch(String uid) async {
    calls++;
    if (fail) {
      throw const SyncFailure(
        SyncFailureKind.transient,
        'account_snapshot_not_ready',
      );
    }
    if (uid != 'cloud-owner') throw StateError('Unexpected account UID.');
    return AccountSnapshot.fromDocument({
      'schemaVersion': 1,
      'epoch': epoch,
      'revision': revision,
      'highWater': revision,
      'folders': [],
      'materials': [
        {
          'id': 'snapshot-material',
          'displayName': 'Snapshot material',
          'sourceFileName': null,
          'assetId': 'snapshot-asset',
          'sha256': 'a' * 64,
          'byteLength': 10,
          'mediaType': 'audio/mp4',
          'revision': revision,
          'folderIds': [],
          'subtitleTracks': [],
          'learningManifest': null,
        },
      ],
      'standaloneSubtitles': [],
      'tombstones': [],
    });
  }
}

String _v2CatalogEvent(
  int sequence, {
  bool invalidEnvelope = false,
  bool invalidPayload = false,
}) {
  final hash = 'a' * 64;
  final mutation = <String, Object?>{
    'scope': 'materials',
    'id': 'snapshot-material',
    'operation': 'upsert',
    'entity': <String, Object?>{
      'schemaVersion': 1,
      'ownerId': 'cloud-owner',
      'status': invalidPayload ? 'invalid' : 'cloudReady',
      'materialId': 'snapshot-material',
      'title': 'Updated from payload',
      'audioAssetId': 'snapshot-asset',
      'assetSha256': hash,
      'byteLength': 10,
      'mediaType': 'audio/mp4',
      'storagePath': 'users/cloud-owner/assets/snapshot-asset/$hash',
      'opId': 'publisher-operation',
      'payloadHash': 'b' * 64,
    },
  };
  return jsonEncode([
    {
      'document': {
        'name':
            'projects/demo-delta-runtime-test/databases/(default)/documents/users/cloud-owner/syncV2/catalogEvents/items/e${sequence.toString().padLeft(16, '0')}',
        'fields': {
          'createdAt': {'timestampValue': '2026-12-09T06:00:00.123456789Z'},
          ..._structuredFields({
            'protocolVersion': invalidEnvelope ? 99 : 2,
            'epoch': 3,
            'sequence': sequence,
            'entityScope': 'materials',
            'entityId': 'snapshot-material',
            'operation': 'upsert',
            'payload': mutation,
          }),
        },
      },
    },
    {'done': true},
  ]);
}

Map<String, Object?> _structuredFields(Map<String, Object?> fields) => {
  for (final entry in fields.entries) entry.key: _structuredValue(entry.value),
};

Map<String, Object?> _structuredValue(Object? value) {
  if (value == null) return {'nullValue': null};
  if (value is String) return {'stringValue': value};
  if (value is int) return {'integerValue': '$value'};
  if (value is bool) return {'booleanValue': value};
  if (value is List) {
    return {
      'arrayValue': {'values': value.map(_structuredValue).toList()},
    };
  }
  if (value is Map<String, Object?>) {
    return {
      'mapValue': {'fields': _structuredFields(value)},
    };
  }
  throw ArgumentError.value(value);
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

final class _CountingProgressTransport implements ProgressSyncTransport {
  int calls = 0;

  @override
  Future<ProgressCommitResult> commit({
    required String uid,
    required String opId,
    required String payloadHash,
    required ProgressCheckpoint checkpoint,
    ProgressResolution? resolution,
  }) async {
    calls++;
    return ProgressCommitResult(
      status: ProgressCommitStatus.accepted,
      canonicalRevision: checkpoint.baseRevision + 1,
      canonicalCheckpoint: checkpoint,
    );
  }
}
