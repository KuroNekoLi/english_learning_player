import 'dart:convert';
import 'dart:io';

import 'package:drift/drift.dart' show driftRuntimeOptions, Variable;
import 'package:drift/native.dart';
import 'package:crypto/crypto.dart';
import 'package:english_learning_player/core/db/local_database.dart';
import 'package:english_learning_player/features/dictionary/data/firebase_word_bank_sync.dart';
import 'package:english_learning_player/features/dictionary/data/word_bank_repository.dart';
import 'package:english_learning_player/features/dictionary/domain/word.dart';
import 'package:english_learning_player/features/dictionary/domain/original_word_context.dart';
import 'package:english_learning_player/features/library/data/sqlite_library_folder_repository.dart';
import 'package:english_learning_player/features/library/data/sqlite_library_changes.dart';
import 'package:english_learning_player/features/library/material_repository.dart';
import 'package:english_learning_player/features/sync/data/firebase_documents.dart';
import 'package:english_learning_player/features/sync/data/firebase_account_snapshot_transport.dart';
import 'package:english_learning_player/features/sync/data/firebase_sync_state_transport.dart';
import 'package:english_learning_player/features/sync/data/firebase_sync_v2_catalog_transport.dart';
import 'package:english_learning_player/features/sync/data/firebase_progress_snapshot_transport.dart';
import 'package:english_learning_player/features/sync/data/sqlite_sync_v2_store.dart';
import 'package:english_learning_player/features/sync/data/firebase_library_sync.dart';
import 'package:english_learning_player/core/db/account_database_service.dart';
import 'package:english_learning_player/core/db/account_scope.dart';
import 'package:english_learning_player/core/files/app_media_store.dart';
import 'package:english_learning_player/core/sync/sqlite_sync_outbox.dart';
import 'package:english_learning_player/core/sync/progress_policy.dart';
import 'package:english_learning_player/core/sync/sync_contracts.dart';
import 'package:english_learning_player/features/auth/social_sign_in.dart';
import 'package:english_learning_player/features/library/data/sqlite_material_repository.dart';
import 'package:english_learning_player/features/library/domain/audio_import_source.dart';
import 'package:english_learning_player/features/library/services/audio_import_service.dart';
import 'package:english_learning_player/features/progress/data/sqlite_progress_repository.dart';
import 'package:english_learning_player/features/progress/services/progress_sync_coordinator.dart';
import 'package:english_learning_player/features/sync/data/firebase_progress_transport.dart';
import 'package:english_learning_player/features/sync/data/firebase_subtitle_sync.dart';
import 'package:english_learning_player/features/sync/data/firebase_standalone_subtitle_sync.dart';
import 'package:english_learning_player/features/subtitles/services/subtitle_import_service.dart';
import 'package:english_learning_player/features/auth/data/firebase_account_session.dart';
import 'package:english_learning_player/core/firebase/firebase_endpoint.dart';
import 'package:english_learning_player/features/sync/data/firebase_material_transport.dart';
import 'package:english_learning_player/features/sync/services/cloud_material_download_service.dart';
import 'package:english_learning_player/features/sync/services/cloud_sync_coordinator.dart';
import 'package:english_learning_player/core/db/account_database_providers.dart';
import 'package:english_learning_player/features/sync/firebase_sync_dependencies.dart';
import 'package:english_learning_player/features/sync/firebase_sync_view_model.dart';
import 'package:english_learning_player/features/sync/data/sync_diagnostics.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import '../../fakes/fake_cloud_sync.dart';

void main() {
  test('Firebase Emulator Runtime: missing snapshot is one GET and never falls back to full catalog reads', () async {
    final endpoint = FirebaseEndpoint(
      project: 'demo-english-learning-player',
      bucket: 'demo-english-learning-player.appspot.com',
      apiKey: 'fake-api-key',
      emulatorHost: '127.0.0.1',
    );
    final http = _RecordingFirebaseHttp();
    addTearDown(http.close);
    final session = FirebaseAccountSession(endpoint, http);
    final credential = ProviderIdToken(
      jsonEncode({
        'sub': 'snapshot-not-ready-${DateTime.now().microsecondsSinceEpoch}',
        'email': 'snapshot-not-ready@example.test',
        'email_verified': true,
      }),
    );
    final uid = (await session.signInWithProvider(
      SocialProvider.google,
      () async => credential,
    ))!;
    final scope = AccountScope(uid);
    final database = LocalDatabase(NativeDatabase.memory());
    addTearDown(database.close);
    final repository = SqliteMaterialRepository(
      scope: scope,
      database: database,
    );
    final consent = FakeSyncConsentProvider();
    final transport = FirebaseMaterialTransport(endpoint, session, http);
    final supportDirectory = await Directory.systemTemp.createTemp(
      'elp-snapshot-runtime-',
    );
    final files = AccountDatabaseService(supportDirectory: supportDirectory);
    addTearDown(() => supportDirectory.delete(recursive: true));
    final progress = SqliteProgressRepository(scope: scope, db: database);
    final runtime = FirebaseSyncRuntime(
      uid: uid,
      scopeId: uid,
      isReadOnly: true,
      hasDueMedia: (_) async => false,
      transport: transport,
      downloader: CloudMaterialDownloadService(
        scope: scope,
        identityProvider: session,
        consentProvider: consent,
        transport: transport,
        repository: repository,
        mediaStore: AppMediaStore(storage: files, scope: scope),
      ),
      consent: consent,
      repository: repository,
      subtitles: FirebaseSubtitleSync(
        uid: uid,
        localOwnerUid: uid,
        documents: transport.documents,
        objects: transport.objects,
        repository: repository,
        consent: consent,
      ),
      progress: progress,
      progressTransport: null,
      progressCoordinator: null,
      accountSnapshotTransport: FirestoreAccountSnapshotTransport(
        documents: transport.documents,
        session: session,
      ),
      syncStateTransport: FirebaseSyncStateTransport(transport.documents),
      syncV2Store: SqliteSyncV2Store(
        database: database,
        scope: scope,
        projectId: endpoint.project,
      ),
      syncV2CatalogTransport: FirebaseSyncV2CatalogTransport(
        transport.documents,
      ),
      progressSnapshotTransport: FirebaseProgressSnapshotTransport(
        documents: transport.documents,
        session: session,
      ),
    );

    http.reset();
    await expectLater(
      runtime.refresh(triggerSource: 'startup'),
      throwsA(
        isA<SyncFailure>().having(
          (error) => error.code,
          'code',
          'account_snapshot_not_ready',
        ),
      ),
    );
    expect(http.requests, hasLength(1));
    expect(http.requests.single.$1, 'GET');
    expect(
      http.requests.single.$2.path,
      endsWith('/users/$uid/snapshots/catalog'),
    );
    expect(
      http.requests.any((request) => request.$2.path.endsWith(':runQuery')),
      isFalse,
    );
    expect(
      http.requests.any(
        (request) => request.$2.host == 'firebasestorage.googleapis.com',
      ),
      isFalse,
    );
    final cursor = await database
        .customSelect('SELECT * FROM sync_v2_account_state')
        .get();
    expect(cursor, isEmpty);
  }, skip: Platform.environment['ELP_RUN_FIREBASE_TEST'] != '1');

  test('Firebase emulator: word bank converges across devices and preserves a removal', () async {
    final endpoint = FirebaseEndpoint(
      project: 'demo-english-learning-player',
      bucket: 'demo-english-learning-player.appspot.com',
      apiKey: 'fake-api-key',
      emulatorHost: '127.0.0.1',
    );
    final http = FirebaseHttp();
    addTearDown(http.close);
    final first = FirebaseAccountSession(endpoint, http);
    final second = FirebaseAccountSession(endpoint, http);
    final credential = ProviderIdToken(
      jsonEncode({
        'sub': 'word-bank-${DateTime.now().microsecondsSinceEpoch}',
        'email': 'word-bank@example.test',
        'email_verified': true,
      }),
    );
    final uid = (await first.signInWithProvider(
      SocialProvider.google,
      () async => credential,
    ))!;
    expect(
      await second.signInWithProvider(
        SocialProvider.google,
        () async => credential,
      ),
      uid,
    );
    final dbA = LocalDatabase(NativeDatabase.memory());
    final dbB = LocalDatabase(NativeDatabase.memory());
    addTearDown(dbA.close);
    addTearDown(dbB.close);
    final a = WordBankRepository(dbA);
    final b = WordBankRepository(dbB);
    FirebaseWordBankSync sync(
      WordBankRepository local,
      FirebaseAccountSession session, {
      FirebaseWordBankMetricsSink? onMetrics,
    }) => FirebaseWordBankSync(
      uid: uid,
      documents: FirebaseDocuments(endpoint, session, http),
      local: local,
      consent: FakeSyncConsentProvider(),
      readOnly: false,
      onMetrics: onMetrics,
    );
    final syncA = sync(a, first);
    final syncMetrics = <FirebaseWordBankSyncMetrics>[];
    final syncB = sync(b, second, onMetrics: syncMetrics.add);
    const word = Word(
      word: 'refine',
      pronunciations: WordPronunciations(),
      entries: [],
    );
    const originalContext = OriginalWordContext(
      materialId: 'lesson-1',
      materialTitle: 'Example lesson',
      startMs: 45000,
      endMs: 48000,
      english: 'It looks murky.',
      translations: ['看起來很模糊。'],
    );
    const secondOriginalContext = OriginalWordContext(
      materialId: 'lesson-2',
      materialTitle: 'Another example lesson',
      startMs: 125000,
      endMs: 128000,
      english: 'The surface looks murky.',
      translations: ['表面看起來很混濁。'],
    );
    await a.save(word, context: originalContext);
    expect(await a.attachContext('refine', secondOriginalContext), isTrue);
    expect((await a.list()).single.word.word, 'refine');
    expect(await b.list(), isEmpty);
    await syncA.run(refresh: false);
    expect(await a.pending(), isEmpty);
    await syncB.syncDeltaEvent(entityScope: 'wordBank', entityId: 'refine');
    expect((await b.list()).single.word.word, 'refine');
    expect(syncMetrics.single.mode, 'delta_event');
    expect(syncMetrics.single.targetedDocumentReads, 1);
    await _insertBackfillSubtitleFixture(dbB);
    expect(await syncB.run(refresh: true), isTrue);
    expect((await b.list()).single.word.word, 'refine');
    final contexts = (await b.list()).single.originalContexts;
    expect(contexts, hasLength(4));
    expect(contexts.map((context) => context.materialId), contains('lesson-1'));
    expect(contexts.map((context) => context.materialId), contains('lesson-2'));
    expect(
      contexts.map((context) => context.materialId),
      contains('local-subtitles'),
    );
    expect(await b.pendingContexts(), isEmpty);
    await syncA.run(refresh: true);
    expect((await a.list()).single.originalContexts, hasLength(4));
    await a.remove('refine');
    await b.save(
      word,
    ); // Another edit still based on the first remote revision.
    await syncA.run(refresh: false);
    await syncB.run(refresh: true);
    expect(await b.list(), isEmpty);
    expect(await b.pending(), isEmpty);
    await syncA.run(refresh: true);
    expect(await a.list(), isEmpty);
    await b.save(word);
    await syncB.run(refresh: false);
    await syncA.run(refresh: true);
    expect((await a.list()).single.word.word, 'refine');
  }, skip: Platform.environment['ELP_RUN_FIREBASE_TEST'] != '1');

  test('Firebase emulator: Google and Apple exchange mock credentials for isolated UIDs', () async {
    final http = FirebaseHttp();
    addTearDown(http.close);
    final endpoint = FirebaseEndpoint(
      project: 'demo-english-learning-player',
      bucket: 'demo-english-learning-player.appspot.com',
      apiKey: 'fake-api-key',
      emulatorHost: '127.0.0.1',
    );
    final stamp = DateTime.now().microsecondsSinceEpoch;
    final uids = <String, String>{};
    for (final provider in SocialProvider.values) {
      final session = FirebaseAccountSession(endpoint, http);
      final mockCredential = ProviderIdToken(
        jsonEncode({
          'sub': '${provider.name}-$stamp',
          'email': '${provider.name}-$stamp@example.test',
          'email_verified': true,
        }),
        rawNonce: provider == SocialProvider.apple
            ? 'emulator-only-nonce'
            : null,
      );
      Future<SocialSignInResult?> authorize() async => mockCredential;
      final uid = await session.signInWithProvider(provider, authorize);
      expect(uid, isNotNull);
      expect(await session.tokenFor(uid!), isNotEmpty);
      uids[provider.name] = uid;
      session.signOut();
      await expectLater(session.tokenFor(uid), throwsA(isA<SyncFailure>()));
      expect(await session.signInWithProvider(provider, authorize), uid);
    }
    expect(uids.values.toSet(), hasLength(2));
  }, skip: Platform.environment['ELP_RUN_FIREBASE_TEST'] != '1');

  test(
    'Firebase emulator: two authenticated clients upload, download, and isolate accounts',
    () async {
      driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;
      final root = await Directory.systemTemp.createTemp('elp-firebase-');
      addTearDown(() => root.delete(recursive: true));
      final http = FirebaseHttp();
      addTearDown(http.close);
      final endpoint = FirebaseEndpoint(
        project: 'demo-english-learning-player',
        bucket: 'demo-english-learning-player.appspot.com',
        apiKey: 'fake-api-key',
        emulatorHost: '127.0.0.1',
        progressRegion: 'us-central1',
      );
      final stamp = DateTime.now().microsecondsSinceEpoch;
      const password = 'emulator-fixture-only';

      Future<String> register(String email) async {
        final response = await http.send(
          'POST',
          endpoint.auth('signUp'),
          contentType: 'application/json',
          bytes: FirebaseHttp.encode({
            'email': email,
            'password': password,
            'returnSecureToken': true,
          }),
        );
        await http.requireSuccess(response);
        return (await http.json(response))['localId'] as String;
      }

      final ownerEmail =
          Platform.environment['ELP_SMOKE_EMAIL'] ??
          'stage3-$stamp@example.test';
      final uid = await register(ownerEmail);
      final sender = FirebaseAccountSession(endpoint, http);
      final receiver = FirebaseAccountSession(endpoint, http);
      expect(await sender.signIn(ownerEmail, password), uid);
      expect(await receiver.signIn(ownerEmail, password), uid);
      final scope = AccountScope(uid);
      final consent = FakeSyncConsentProvider();
      final senderFiles = AccountDatabaseService(
        supportDirectory: Directory('${root.path}/sender'),
      );
      final receiverFiles = AccountDatabaseService(
        supportDirectory: Directory('${root.path}/receiver'),
      );
      final senderDb = await senderFiles.open(scope);
      final receiverDb = await receiverFiles.open(scope);
      addTearDown(senderDb.close);
      addTearDown(receiverDb.close);
      final senderRepository = SqliteMaterialRepository(
        scope: scope,
        database: senderDb,
      );
      final receiverRepository = SqliteMaterialRepository(
        scope: scope,
        database: receiverDb,
      );
      final importer = AudioImportService(
        repository: senderRepository,
        mediaStore: AppMediaStore(storage: senderFiles, scope: scope),
      );
      final smokeMedia = Platform.environment['ELP_SMOKE_M4A'];
      final bytes = smokeMedia == null
          ? [1, 5, 9, 23]
          : await File(smokeMedia).readAsBytes();
      final first = await importer.importAudio(
        AudioImportSource(
          sourceKey: 'one',
          name: 'firebase-lesson.m4a',
          openRead: () => Stream.value(bytes),
        ),
      );
      final second = await importer.importAudio(
        AudioImportSource(
          sourceKey: 'two',
          name: 'firebase-duplicate.m4a',
          openRead: () => Stream.value(bytes),
        ),
      );
      final sending = FirebaseMaterialTransport(endpoint, sender, http);
      final publishingSubtitles = FirebaseSubtitleSync(
        uid: uid,
        documents: sending.documents,
        objects: sending.objects,
        repository: senderRepository,
        consent: consent,
      );
      final publishingStandalone = FirebaseStandaloneSubtitleSync(
        uid: uid,
        localOwnerUid: scope.ownerId,
        documents: sending.documents,
        objects: sending.objects,
        repository: senderRepository,
        consent: consent,
      );
      final senderOutbox = SqliteSyncOutbox(scope: scope, db: senderDb);
      final coordinator = CloudSyncCoordinator(
        scope: scope,
        identityProvider: sender,
        consentProvider: consent,
        outbox: senderOutbox,
        materials: senderRepository,
        mediaStore: AppMediaStore(storage: senderFiles, scope: scope),
        transport: sending,
        publishSubtitles: publishingSubtitles.publish,
        publishStandaloneSubtitle: publishingStandalone.publish,
      );
      expect(
        await coordinator.runOne(),
        SyncRunResult.uploaded,
        reason: 'Storage write, read-back and Firestore publish',
      );
      expect(
        await coordinator.runOne(),
        SyncRunResult.uploaded,
        reason: 'Second material reuses an immutable remote asset',
      );
      final receiving = FirebaseMaterialTransport(endpoint, receiver, http);
      final unauthenticatedPlayback = await http.send(
        'POST',
        endpoint.mediaPlaybackFunction,
        contentType: 'application/json',
        bytes: FirebaseHttp.encode({'data': {}}),
      );
      expect(unauthenticatedPlayback.statusCode, 401);
      await http.read(unauthenticatedPlayback).drain<void>();
      final catalog = await receiving.listMaterials(uid);
      final stalePlayback = await http.send(
        'POST',
        endpoint.mediaPlaybackFunction,
        authorization: () async => 'Bearer ${await receiver.tokenFor(uid)}',
        contentType: 'application/json',
        bytes: FirebaseHttp.encode({
          'data': {'materialId': catalog.first.materialId, 'sha256': '0' * 64},
        }),
      );
      expect(stalePlayback.statusCode, 400);
      expect(
        (await http.json(stalePlayback))['error'],
        containsPair('status', 'FAILED_PRECONDITION'),
      );
      expect(
        catalog.map((entry) => entry.materialId),
        unorderedEquals([first.material.id, second.material.id]),
      );
      final receiverDownloader = CloudMaterialDownloadService(
        scope: scope,
        identityProvider: receiver,
        consentProvider: consent,
        transport: receiving,
        repository: receiverRepository,
        mediaStore: AppMediaStore(storage: receiverFiles, scope: scope),
      );
      final materialId = catalog.first.materialId;
      expect(
        await receiverDb.customSelect('SELECT * FROM sync_outbox').get(),
        isEmpty,
      );

      final subtitleImport = SubtitleImportService(
        repository: senderRepository,
      );
      final bilingualBytes = utf8.encode(
        '1\n00:00:00,300 --> 00:00:03,500\nCloud sentence\n雲端字幕\n',
      );
      final imported = await subtitleImport.importBilingualBytes(
        ownerId: uid,
        materialId: materialId,
        sourceName: 'synthetic-bilingual.srt',
        bytes: bilingualBytes,
        manual: true,
        offsetMs: 100,
      );
      expect(imported, hasLength(2));
      final librarySending = FirebaseLibrarySync(
        uid: uid,
        documents: sending.documents,
        local: SqliteLibraryChanges(senderDb, uid),
        consent: consent,
      );
      final sendingFolders = SqliteLibraryFolderRepository(scope, senderDb);
      await sendingFolders.createFolder('Parent', id: 'parent-folder');
      await sendingFolders.createFolder(
        'Lessons',
        id: 'lesson-folder',
        parentId: 'parent-folder',
      );
      await sendingFolders.addMaterial('lesson-folder', materialId);
      final sendingProgress = SqliteProgressRepository(
        scope: scope,
        db: senderDb,
      );
      final sendingProgressTransport = FirebaseProgressTransport(
        endpoint,
        sender,
        http,
        sending.documents,
      );
      final sendingRuntime = FirebaseSyncRuntime(
        diagnostics: SyncDiagnosticsStore(scope, senderDb),
        library: librarySending,
        uid: uid,
        hasDueMedia: (now) async =>
            await senderOutbox.hasDueMedia(now) ||
            await librarySending.hasDue(now),
        transport: sending,
        coordinator: coordinator,
        downloader: CloudMaterialDownloadService(
          scope: scope,
          identityProvider: sender,
          consentProvider: consent,
          transport: sending,
          repository: senderRepository,
          mediaStore: AppMediaStore(storage: senderFiles, scope: scope),
        ),
        consent: consent,
        repository: senderRepository,
        subtitles: publishingSubtitles,
        standaloneSubtitles: publishingStandalone,
        progress: sendingProgress,
        progressTransport: sendingProgressTransport,
        progressCoordinator: ProgressSyncCoordinator(
          scope: scope,
          repository: sendingProgress,
          identityProvider: sender,
          consentProvider: consent,
          transport: sendingProgressTransport,
          clock: DateTime.now,
          random: () => 0.5,
        ),
      );
      final container = ProviderContainer(
        overrides: [
          accountScopeProvider.overrideWithValue(scope),
          firebaseSyncRuntimeProvider.overrideWith(
            (ref) async => sendingRuntime,
          ),
        ],
      );
      addTearDown(container.dispose);
      final observedPhases = <SyncPhase>[];
      container.listen(firebaseSyncViewModelProvider, (_, next) {
        if (next.phase != null) observedPhases.add(next.phase!);
      });
      final sync = container.read(firebaseSyncViewModelProvider.notifier);
      expect(await senderOutbox.hasDueMedia(DateTime.now()), isTrue);
      consent.enabled = false;
      await sync.syncAutomatically(refreshCatalog: false);
      expect(await senderOutbox.hasDueMedia(DateTime.now()), isTrue);
      consent.enabled = true;
      await sync.syncAutomatically(refreshCatalog: false);
      expect(await senderOutbox.hasDueMedia(DateTime.now()), isFalse);
      final subtitleOperation = await senderDb
          .customSelect(
            "SELECT state FROM sync_outbox WHERE entity_type = 'subtitle'",
          )
          .getSingle();
      expect(subtitleOperation.read<String>('state'), 'completed');
      expect(observedPhases, contains(SyncPhase.subtitles));
      expect(container.read(firebaseSyncViewModelProvider).queue, isNotNull);
      expect(container.read(firebaseSyncViewModelProvider).phase, isNull);
      final orphanBytes = utf8.encode(
        '1\n00:00:00,000 --> 00:00:01,000\nStandalone source subtitle\n',
      );
      final orphan = await senderRepository.importFolderSubtitle(
        bindingId: 'icloud-library',
        relativePath: 'lectures/extra/orphan.srt',
        bytes: orphanBytes,
        sha256: sha256.convert(orphanBytes).toString(),
        nowMs: DateTime.now().millisecondsSinceEpoch,
      );
      expect(await coordinator.runOne(), SyncRunResult.uploaded);
      await sendingProgress.recordCheckpoint(
        stream: (
          ownerId: uid,
          materialId: materialId,
          deviceId: 'automatic-sync-device',
          sessionId: 'automatic-sync-session',
        ),
        positionMs: 123000,
        state: CheckpointState.paused,
        nowMs: DateTime.now().millisecondsSinceEpoch,
      );
      await sync.syncAutomatically(
        refreshCatalog: false,
        triggerSource: 'network_restored',
      );
      expect(
        (await sendingProgressTransport.canonical(
          uid,
          materialId,
        ))?.checkpoint.positionMs,
        123000,
      );
      expect(observedPhases, contains(SyncPhase.progress));
      expect(
        container
            .read(firebaseSyncViewModelProvider)
            .queue!
            .groups
            .where((g) => g.kind == 'progress'),
        isEmpty,
      );
      expect(
        container.read(firebaseSyncViewModelProvider).status,
        contains('同步播放進度'),
      );
      // Emulate a committed remote operation whose local acknowledgment was
      // lost after retry exhaustion. Explicit retry must replay its original
      // receipt, never create a duplicate canonical revision.
      final progressRow = await senderDb
          .customSelect(
            "SELECT op_id,payload_hash,payload_json FROM sync_outbox WHERE entity_type='progress' AND state='completed'",
          )
          .getSingle();
      final originalOpId = progressRow.read<String>('op_id');
      final originalHash = progressRow.read<String>('payload_hash');
      final originalPayload = progressRow.read<String>('payload_json');
      await senderDb.customStatement(
        "UPDATE sync_outbox SET state='needsAttention', attempts=8, last_error='network_unavailable' WHERE owner_id=? AND op_id=?",
        [uid, originalOpId],
      );
      await sync.syncAutomatically(refreshCatalog: false);
      final pendingProgress = container
          .read(firebaseSyncViewModelProvider)
          .queue!
          .groups
          .singleWhere((g) => g.kind == 'progress');
      expect(pendingProgress.state, 'needsAttention');
      expect(pendingProgress.errorCode, 'network_unavailable');
      await sync.sync();
      final replayed = await senderDb
          .customSelect(
            "SELECT state,op_id,payload_hash,payload_json,attempts FROM sync_outbox WHERE entity_type='progress' AND op_id=?",
            variables: [Variable.withString(originalOpId)],
          )
          .getSingle();
      expect(replayed.read<String>('state'), 'completed');
      expect(replayed.read<String>('payload_hash'), originalHash);
      expect(replayed.read<String>('payload_json'), originalPayload);
      expect(replayed.read<int>('attempts'), 0);
      expect(
        (await sendingProgressTransport.canonical(uid, materialId))?.revision,
        1,
      );
      final observed = container.read(firebaseSyncViewModelProvider);
      expect(
        observed.queue!.groups.where((g) => g.kind == 'progress'),
        isEmpty,
      );
      expect(observed.phase, isNull);
      expect(observed.syncing, isFalse);
      expect(
        observedPhases,
        containsAll([SyncPhase.catalog, SyncPhase.hydration]),
      );
      final receivingSubtitles = FirebaseSubtitleSync(
        uid: uid,
        documents: receiving.documents,
        objects: receiving.objects,
        repository: receiverRepository,
        consent: consent,
      );
      final receivedStandalone = FirebaseStandaloneSubtitleSync(
        uid: uid,
        localOwnerUid: scope.ownerId,
        documents: receiving.documents,
        objects: receiving.objects,
        repository: receiverRepository,
        consent: consent,
      );
      await receivedStandalone.downloadAll();
      final downloadedOrphan = await receiverRepository
          .getStandaloneSubtitleFile(orphan.id);
      expect(downloadedOrphan?.relativePath, 'lectures/extra/orphan.srt');
      expect(downloadedOrphan?.originalBytes, orphanBytes);
      expect(
        await receiverDb
            .customSelect(
              "SELECT * FROM sync_outbox WHERE entity_type = 'standaloneSubtitle'",
            )
            .get(),
        isEmpty,
      );
      final receiverOutbox = SqliteSyncOutbox(scope: scope, db: receiverDb);
      final receiverRuntime = FirebaseSyncRuntime(
        uid: uid,
        library: FirebaseLibrarySync(
          uid: uid,
          documents: receiving.documents,
          local: SqliteLibraryChanges(receiverDb, uid),
          consent: consent,
        ),
        hasDueMedia: receiverOutbox.hasDueMedia,
        transport: receiving,
        coordinator: CloudSyncCoordinator(
          scope: scope,
          identityProvider: receiver,
          consentProvider: consent,
          outbox: receiverOutbox,
          materials: receiverRepository,
          mediaStore: AppMediaStore(storage: receiverFiles, scope: scope),
          transport: receiving,
        ),
        downloader: receiverDownloader,
        consent: consent,
        repository: receiverRepository,
        subtitles: receivingSubtitles,
        standaloneSubtitles: receivedStandalone,
        progress: SqliteProgressRepository(scope: scope, db: receiverDb),
        progressTransport: FirebaseProgressTransport(
          endpoint,
          receiver,
          http,
          receiving.documents,
        ),
        progressCoordinator: null,
      );
      expect(await receiverRepository.listSubtitleTracks(materialId), isEmpty);
      expect(await receiverRuntime.refresh(), hasLength(2));
      expect(
        (await receiverRepository.listMaterials())
            .singleWhere((material) => material.id == materialId)
            .subtitleTracks,
        hasLength(2),
        reason:
            'the library summary must reflect subtitle tracks hydrated by sync',
      );
      expect(
        (await receiverRepository.listMaterials())
            .singleWhere((material) => material.id == materialId)
            .downloadedAt,
        isNull,
      );
      final receivingFolders = SqliteLibraryFolderRepository(scope, receiverDb);
      final folders = await receivingFolders.listFolders();
      expect(
        folders.singleWhere((folder) => folder.id == 'lesson-folder').parentId,
        'parent-folder',
      );
      expect(await receivingFolders.materialIds('lesson-folder'), {materialId});
      expect(
        (await receiverRepository.listMaterials()).every(
          (material) => !material.hasOfflineAudio,
        ),
        isTrue,
      );
      expect(
        (await receiverRepository.audioAssetForMaterial(materialId))
            ?.relativePath,
        isEmpty,
      );
      expect(await receiverRuntime.progress.resumePosition(materialId), 123000);
      await receivingSubtitles.download(materialId);
      await receivingSubtitles.download(materialId);
      expect(
        await receiverDb.customSelect('SELECT * FROM sync_outbox').get(),
        isEmpty,
      );
      final subtitleTracks = await receiverRepository.listSubtitleTracks(
        materialId,
      );
      expect(subtitleTracks, hasLength(2));
      expect(
        subtitleTracks.map((track) => track.languageTag),
        unorderedEquals(['en', 'zh-tw']),
      );
      expect(
        subtitleTracks.every(
          (track) => track.isSelected && track.offsetMs == 100,
        ),
        isTrue,
      );

      expect(
        subtitleTracks
            .singleWhere((track) => track.languageTag == 'en')
            .cues
            .single
            .text,
        'Cloud sentence',
      );
      expect(
        subtitleTracks
            .singleWhere((track) => track.languageTag == 'zh-tw')
            .cues
            .single
            .text,
        '雲端字幕',
      );
      expect(
        subtitleTracks.every(
          (track) => track.originalBytes.length == bilingualBytes.length,
        ),
        isTrue,
      );

      final downloaded = await receiverDownloader.download(catalog.first);
      final asset = (await receiverRepository.audioAssetForMaterial(
        downloaded.id,
      ))!;
      expect(
        await receiverFiles
            .resolveMediaFile(scope, asset.relativePath)
            .readAsBytes(),
        bytes,
      );
      expect(downloaded.id, materialId);
      final material = (await receiverRepository.listMaterials()).singleWhere(
        (value) => value.id == materialId,
      );
      expect(material.hasOfflineAudio, isTrue);
      expect(material.downloadedAt, isNotNull);
      expect(
        (await receiverRepository.listMaterials()).where(
          (value) => value.hasOfflineAudio && value.audioAssetId == asset.id,
        ),
        hasLength(2),
      );

      final macProgress = SqliteProgressRepository(scope: scope, db: senderDb);
      final phoneProgress = SqliteProgressRepository(
        scope: scope,
        db: receiverDb,
      );
      final macTransport = FirebaseProgressTransport(
        endpoint,
        sender,
        http,
        sending.documents,
      );
      final phoneTransport = FirebaseProgressTransport(
        endpoint,
        receiver,
        http,
        receiving.documents,
      );
      final now = DateTime.now().toUtc();
      ProgressStream stream(String device) => (
        ownerId: uid,
        materialId: materialId,
        deviceId: device,
        sessionId: 'session',
      );
      await macProgress.recordCheckpoint(
        stream: stream('mac'),
        positionMs: 1800,
        state: CheckpointState.paused,
        nowMs: now.millisecondsSinceEpoch,
      );
      await phoneProgress.recordCheckpoint(
        stream: stream('phone'),
        positionMs: 2400,
        state: CheckpointState.paused,
        nowMs: now.millisecondsSinceEpoch,
      );
      Future<ProgressSyncRunResult> syncProgress(
        SqliteProgressRepository progress,
        FirebaseAccountSession account,
        FirebaseProgressTransport transport,
      ) => ProgressSyncCoordinator(
        scope: scope,
        repository: progress,
        identityProvider: account,
        consentProvider: consent,
        transport: transport,
        clock: () => now,
        random: () => 0.5,
      ).runOne();

      expect(
        await syncProgress(macProgress, sender, macTransport),
        ProgressSyncRunResult.committed,
      );
      expect(
        await syncProgress(phoneProgress, receiver, phoneTransport),
        ProgressSyncRunResult.committed,
      );
      final candidates = await phoneProgress.unresolvedCandidates(materialId);
      expect(candidates.single.checkpoint.positionMs, 2400);
      final confirmed = (await phoneTransport.canonical(uid, materialId))!;
      expect(confirmed.checkpoint.positionMs, 1800);
      // The automatic-sync checkpoint above already created revision 1 before
      // this two-device conflict is introduced.
      expect(confirmed.revision, 2);
      await phoneProgress.resolveCandidate(
        candidateId: candidates.single.id,
        observedCanonicalRevision: 2,
        useCandidatePosition: true,
        resolutionStream: stream('phone'),
        nowMs: now.millisecondsSinceEpoch,
      );
      expect(
        await syncProgress(phoneProgress, receiver, phoneTransport),
        ProgressSyncRunResult.committed,
      );
      expect(
        (await macTransport.canonical(uid, materialId))?.checkpoint.positionMs,
        2400,
      );
      expect(await phoneProgress.unresolvedCandidates(materialId), isEmpty);

      // Playback can create a checkpoint before this device finishes
      // publishing the corresponding material document. Progress is owned by
      // the account and must not fail just because catalog publication lags.
      const pendingMaterialId = 'material-not-published-yet';
      await _insertLocalProgressMaterialFixture(
        senderDb,
        ownerId: uid,
        materialId: pendingMaterialId,
        nowMs: now.millisecondsSinceEpoch,
      );
      await macProgress.recordCheckpoint(
        stream: (
          ownerId: uid,
          materialId: pendingMaterialId,
          deviceId: 'mac',
          sessionId: 'pending-material-session',
        ),
        positionMs: 900,
        state: CheckpointState.paused,
        nowMs: now.millisecondsSinceEpoch,
      );
      expect(
        await syncProgress(macProgress, sender, macTransport),
        ProgressSyncRunResult.committed,
      );
      expect(
        (await macTransport.canonical(
          uid,
          pendingMaterialId,
        ))?.checkpoint.positionMs,
        900,
      );

      final previousTracks = await receiverRepository.listSubtitleTracks(
        materialId,
      );
      expect(previousTracks, hasLength(2));
      final ownerWords = WordBankRepository(senderDb, ownerId: uid);
      await ownerWords.save(
        const Word(
          word: 'cloud',
          pronunciations: WordPronunciations(),
          entries: [],
        ),
      );
      await FirebaseWordBankSync(
        uid: uid,
        documents: sending.documents,
        local: ownerWords,
        consent: consent,
        readOnly: false,
      ).run(refresh: false);
      final wordsDb = LocalDatabase(NativeDatabase.memory());
      addTearDown(wordsDb.close);
      final wordsOnly = WordBankRepository(
        wordsDb,
        ownerId: 'word-reader-cache',
      );
      final readerWordsSync = FirebaseWordBankSync(
        uid: uid,
        documents: receiving.documents,
        local: wordsOnly,
        consent: consent,
        readOnly: true,
        subtitles: receivingSubtitles,
      );
      await readerWordsSync.run(refresh: true);
      expect(
        (await wordsOnly.list()).single.originalContexts.single.translations,
        ['雲端字幕'],
      );
      await subtitleImport.importBilingualBytes(
        ownerId: uid,
        materialId: materialId,
        sourceName: 'synthetic-bilingual.srt',
        bytes: utf8.encode(
          '1\n00:00:00,300 --> 00:00:03,500\nCloud sentence\n新版譯文。\n',
        ),
        manual: true,
        revision: 2,
        offsetMs: 100,
      );
      await publishingSubtitles.publish(materialId);
      await readerWordsSync.run(refresh: true);
      final translated =
          (await wordsOnly.list()).single.originalContexts.single;
      expect(translated.english, 'Cloud sentence');
      expect(translated.translations, ['新版譯文。']);
      expect(await wordsOnly.pendingContexts(), isEmpty);

      final corrected = utf8.encode(
        '1\n00:00:01,000 --> 00:00:02,000\n'
        'A corrected line.\n這是一句修正後的字幕。\n',
      );
      await SubtitleImportService(repository: senderRepository)
          .importBilingualBytes(
            ownerId: uid,
            materialId: materialId,
            sourceName: 'firebase-lesson.srt',
            bytes: corrected,
            manual: true,
            revision: 3,
          );
      await publishingSubtitles.publish(materialId);
      await receivingSubtitles.download(materialId);
      await receivingSubtitles.download(materialId);
      final updatedTracks = await receiverRepository.listSubtitleTracks(
        materialId,
      );
      expect(updatedTracks, hasLength(2));
      expect(updatedTracks.every((track) => track.revision == 3), isTrue);
      expect(updatedTracks.every((track) => track.isSelected), isTrue);
      expect(
        updatedTracks.map((track) => track.cues.single.text),
        unorderedEquals(['A corrected line.', '這是一句修正後的字幕。']),
      );
      expect(await phoneProgress.resumePosition(materialId), 2400);
      await readerWordsSync.run(refresh: true);
      await readerWordsSync.run(refresh: true);
      final keptWord = (await wordsOnly.list()).single;
      expect(keptWord.word.word, 'cloud');
      expect(keptWord.originalContexts, isEmpty);

      final otherEmail = 'other-$stamp@example.test';
      final otherUid = await register(otherEmail);
      await receiver.signIn(otherEmail, password);
      expect(await receiving.listMaterials(otherUid), isEmpty);
      await expectLater(
        receiving.listMaterials(uid),
        throwsA(isA<SyncFailure>()),
      );
    },
    skip: Platform.environment['ELP_RUN_FIREBASE_TEST'] != '1'
        ? 'Run with Auth, Firestore and Storage Firebase Emulators.'
        : false,
  );
  test('Firebase emulator: two clients converge on folders, placements and deletion', () async {
    final endpoint = FirebaseEndpoint(
      project: 'demo-english-learning-player',
      bucket: 'demo-english-learning-player.appspot.com',
      apiKey: 'fake-api-key',
      emulatorHost: '127.0.0.1',
    );
    final http = FirebaseHttp();
    addTearDown(http.close);
    final first = FirebaseAccountSession(endpoint, http);
    final second = FirebaseAccountSession(endpoint, http);
    Future<SocialSignInResult?> authorize() async => ProviderIdToken(
      jsonEncode({
        'sub': 'folder-test-${DateTime.now().microsecondsSinceEpoch}',
        'email': 'folders@example.test',
        'email_verified': true,
      }),
    );
    final credential = await authorize();
    final uid = (await first.signInWithProvider(
      SocialProvider.google,
      () async => credential,
    ))!;
    expect(
      await second.signInWithProvider(
        SocialProvider.google,
        () async => credential,
      ),
      uid,
    );
    final scope = AccountScope(uid);
    final a = LocalDatabase(NativeDatabase.memory());
    final b = LocalDatabase(NativeDatabase.memory());
    addTearDown(a.close);
    addTearDown(b.close);
    final folderA = SqliteLibraryFolderRepository(scope, a);
    final folderB = SqliteLibraryFolderRepository(scope, b);
    final syncA = FirebaseLibrarySync(
      uid: uid,
      documents: FirebaseDocuments(endpoint, first, http),
      local: SqliteLibraryChanges(a, uid),
      consent: FakeSyncConsentProvider(),
    );
    final syncB = FirebaseLibrarySync(
      uid: uid,
      documents: FirebaseDocuments(endpoint, second, http),
      local: SqliteLibraryChanges(b, uid),
      consent: FakeSyncConsentProvider(),
    );
    await folderA.createFolder('Parent');
    await folderA.createFolder('Child');
    final [child, parent] = await folderA.listFolders();
    await folderA.moveFolder(child.id, parent.id);
    final materialA = SqliteMaterialRepository(scope: scope, database: a);
    final materialB = SqliteMaterialRepository(scope: scope, database: b);
    const asset = StoredAudioAsset(
      id: 'asset',
      sha256: 'hash',
      byteLength: 1,
      mediaType: 'audio/mpeg',
      relativePath: 'asset.mp3',
    );
    await materialA.insertAudio(
      asset: asset,
      sourceKey: 'asset',
      title: 'Original',
      materialId: 'lesson',
      createdAt: DateTime.utc(2026),
    );
    const cloudCatalog = [
      CloudMaterialMetadata(
        materialId: 'lesson',
        title: 'Original',
        assetId: 'asset',
        sha256: 'hash',
        byteLength: 1,
        mediaType: 'audio/mpeg',
        storagePath: 'lesson.mp3',
        opId: 'fixture',
        payloadHash: 'fixture',
      ),
    ];
    await folderA.moveMaterial('lesson', child.id);
    await folderA.renameMaterial('lesson', 'Updated');
    expect(await syncA.push(), isTrue);
    await syncB.pull();
    expect((await folderB.listFolders()).first.parentId, parent.id);
    expect(await folderB.materialIds(child.id), isEmpty);
    expect((await syncB.project(cloudCatalog)).single.title, 'Updated');

    await materialB.cacheCloudAudio(
      materialId: 'lesson',
      asset: asset,
      cachedAt: DateTime.utc(2026),
      title: 'Original',
    );
    expect(await folderB.materialIds(child.id), {'lesson'});
    expect((await materialB.listMaterials()).single.title, 'Updated');

    // Two offline changes to the same field use the stable version ordering.
    await folderA.renameFolder(child.id, 'Child A');
    await folderB.renameFolder(child.id, 'Child B');
    await Future.wait([syncA.push(), syncB.push()]);
    await syncA.pull();
    await syncB.pull();
    expect(
      (await folderA.listFolders()).first.title,
      (await folderB.listFolders()).first.title,
    );

    await folderB.deleteFolder(child.id);
    await folderB.deleteMaterial('lesson');
    await syncB.push();
    await syncA.pull();
    expect((await folderA.listFolders()).single.id, parent.id);
    expect(await materialA.listMaterials(), isEmpty);
    expect(await syncA.local.materialDeleted('lesson'), isTrue);
    expect(await syncA.project(cloudCatalog), isEmpty);
  }, skip: Platform.environment['ELP_RUN_FIREBASE_TEST'] != '1');
}

Future<void> _insertLocalProgressMaterialFixture(
  LocalDatabase db, {
  required String ownerId,
  required String materialId,
  required int nowMs,
}) async {
  final assetId = 'asset-$materialId';
  final sha256 = 'a' * 64;
  await db.customStatement(
    '''
    INSERT INTO media_assets
      (owner_id, id, sha256, byte_length, media_type, relative_path, created_at_ms)
    VALUES (?, ?, ?, 1, 'audio/mp4', ?, ?)
    ''',
    [ownerId, assetId, sha256, 'fixture/$assetId.m4a', nowMs],
  );
  await db.customStatement(
    '''
    INSERT INTO materials
      (owner_id, id, audio_asset_id, title, source_file_name, status, created_at_ms)
    VALUES (?, ?, ?, ?, ?, 'localReady', ?)
    ''',
    [ownerId, materialId, assetId, 'Pending catalog publication', null, nowMs],
  );
}

Future<void> _insertBackfillSubtitleFixture(LocalDatabase db) async {
  const owner = 'local-default';
  await db.customStatement(
    '''INSERT INTO media_assets
       (owner_id, id, sha256, byte_length, media_type, relative_path, created_at_ms)
       VALUES (?, 'backfill-asset', ?, 4, 'audio/mpeg', 'backfill.mp3', 1)''',
    [owner, 'd' * 64],
  );
  await db.customStatement(
    '''INSERT INTO materials
       (owner_id, id, audio_asset_id, title, status, created_at_ms)
       VALUES (?, 'local-subtitles', 'backfill-asset', 'Local subtitles', 'localReady', 1)''',
    [owner],
  );
  for (final track in const [
    (id: 'en', language: 'en'),
    (id: 'zh', language: 'zh-TW'),
  ]) {
    await db.customStatement(
      '''INSERT INTO subtitle_tracks
         (owner_id, id, material_id, language_tag, source_name, original_srt,
          revision, offset_ms, selection_mode, is_selected)
         VALUES (?, ?, 'local-subtitles', ?, ?, X'', 1, 0, 'automatic', 1)''',
      [owner, 'backfill-${track.id}', track.language, '${track.id}.srt'],
    );
  }
  const cues = [
    (
      track: 'backfill-en',
      id: 'en-1',
      start: 1000,
      end: 2000,
      text: 'We refine the first draft.',
    ),
    (
      track: 'backfill-en',
      id: 'en-2',
      start: 3000,
      end: 4000,
      text: 'They refine the next draft.',
    ),
    (
      track: 'backfill-zh',
      id: 'zh-1',
      start: 1000,
      end: 2000,
      text: '我們修改第一稿。',
    ),
    (
      track: 'backfill-zh',
      id: 'zh-2',
      start: 3000,
      end: 4000,
      text: '他們修改下一稿。',
    ),
  ];
  for (var index = 0; index < cues.length; index++) {
    final cue = cues[index];
    await db.customStatement(
      '''INSERT INTO subtitle_cues
         (owner_id, track_id, cue_id, ordinal, sequence, start_ms, end_ms, text)
         VALUES (?, ?, ?, ?, ?, ?, ?, ?)''',
      [owner, cue.track, cue.id, index, index, cue.start, cue.end, cue.text],
    );
  }
}

final class _RecordingFirebaseHttp extends FirebaseHttp {
  _RecordingFirebaseHttp() : super.platform();

  final FirebaseHttp _inner = FirebaseHttp();
  final requests = <(String, Uri)>[];

  void reset() => requests.clear();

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
    return _inner.send(
      method,
      uri,
      authorization: authorization,
      contentType: contentType,
      headers: headers,
      bytes: bytes,
      body: body,
      length: length,
    );
  }

  @override
  void close() => _inner.close();
}
