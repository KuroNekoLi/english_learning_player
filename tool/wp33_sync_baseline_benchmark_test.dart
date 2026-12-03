// ignore_for_file: avoid_print
// WP-33 Fake REST benchmark. Counts production REST calls, not Firebase billing.
import 'dart:convert';
import 'dart:io';

import 'package:drift/native.dart';
import 'package:english_learning_player/core/db/account_scope.dart';
import 'package:english_learning_player/core/db/local_database.dart';
import 'package:english_learning_player/core/firebase/firebase_endpoint.dart';
import 'package:english_learning_player/core/files/media_store.dart';
import 'package:english_learning_player/core/sync/sync_contracts.dart';
import 'package:english_learning_player/features/auth/data/firebase_identity_session.dart';
import 'package:english_learning_player/features/library/data/sqlite_library_changes.dart';
import 'package:english_learning_player/features/library/data/sqlite_material_repository.dart';
import 'package:english_learning_player/features/library/domain/audio_import_source.dart';
import 'package:english_learning_player/features/learning_content/data/sqlite_learning_content_repository.dart';
import 'package:english_learning_player/features/progress/data/sqlite_progress_repository.dart';
import 'package:english_learning_player/features/progress/services/progress_sync_coordinator.dart';
import 'package:english_learning_player/features/sync/data/firebase_learning_sync.dart';
import 'package:english_learning_player/features/sync/data/firebase_library_sync.dart';
import 'package:english_learning_player/features/sync/data/firebase_material_transport.dart';
import 'package:english_learning_player/features/sync/data/firebase_progress_transport.dart';
import 'package:english_learning_player/features/sync/data/firebase_standalone_subtitle_sync.dart';
import 'package:english_learning_player/features/sync/data/firebase_subtitle_sync.dart';
import 'package:english_learning_player/features/sync/services/cloud_material_download_service.dart';
import 'package:english_learning_player/features/sync/services/firebase_sync_runtime.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('WP-33 full sync Fake REST baseline at 100..10000 materials', () async {
    const uid = 'wp33-owner';
    final endpoint = FirebaseEndpoint(
      project: 'demo-english-learning-player',
      bucket: 'demo-english-learning-player.appspot.com',
      apiKey: 'fake-key',
      emulatorHost: '127.0.0.1',
    );
    final runs = <Map<String, Object>>[];

    for (final size in [100, 500, 1000, 5000, 10000]) {
      final database = LocalDatabase(NativeDatabase.memory());
      final scope = AccountScope(uid);
      final repository = SqliteMaterialRepository(
        scope: scope,
        database: database,
      );
      final http = _CountingFakeFirestoreHttp(uid, size);
      final session = _BenchmarkIdentity(uid);
      final consent = _BenchmarkConsent();
      final transport = FirebaseMaterialTransport(endpoint, session, http);
      final documents = transport.documents;
      final objects = transport.objects;
      final subtitleSync = FirebaseSubtitleSync(
        uid: uid,
        documents: documents,
        objects: objects,
        repository: repository,
        consent: consent,
      );
      final learningSync = FirebaseLearningSync(
        uid: uid,
        documents: documents,
        objects: objects,
        repository: SqliteLearningContentRepository(
          scope: scope,
          database: database,
        ),
        consent: consent,
        readOnly: false,
      );
      final standalone = FirebaseStandaloneSubtitleSync(
        uid: uid,
        localOwnerUid: uid,
        documents: documents,
        objects: objects,
        repository: repository,
        consent: consent,
      );
      final library = FirebaseLibrarySync(
        uid: uid,
        documents: documents,
        local: SqliteLibraryChanges(database, uid),
        consent: consent,
      );
      final progress = SqliteProgressRepository(scope: scope, db: database);
      final progressTransport = FirebaseProgressTransport(
        endpoint,
        session,
        http,
        documents,
      );
      final progressCoordinator = ProgressSyncCoordinator(
        scope: scope,
        repository: progress,
        identityProvider: session,
        consentProvider: consent,
        transport: progressTransport,
        clock: DateTime.now,
        random: () => 0.5,
      );
      final runtime = FirebaseSyncRuntime(
        uid: uid,
        library: library,
        hasDueMedia: (_) async => false,
        transport: transport,
        downloader: CloudMaterialDownloadService(
          scope: scope,
          identityProvider: session,
          consentProvider: consent,
          transport: transport,
          repository: repository,
          mediaStore: _UnusedMediaStore(),
        ),
        consent: consent,
        repository: repository,
        subtitles: subtitleSync,
        learning: learningSync,
        standaloneSubtitles: standalone,
        progress: progress,
        progressTransport: progressTransport,
        progressCoordinator: progressCoordinator,
      );
      await database.customSelect('SELECT 1').get();
      final firstCatalogMicros = <int>[];
      final timer = Stopwatch()..start();
      final catalog = await runtime.refresh(
        onCatalog: () {
          if (firstCatalogMicros.isEmpty) {
            firstCatalogMicros.add(timer.elapsedMicroseconds);
          }
        },
      );
      timer.stop();
      expect(catalog, hasLength(size));
      expect(http.materialDocumentsReturned, size);
      expect(http.storageRequests, 0);
      runs.add({
        'materials': size,
        'httpRequests': http.httpRequests,
        'materialDocumentsReturned': http.materialDocumentsReturned,
        'emptyChildQueries': http.emptyChildQueries,
        'documentGets404': http.documentGets404,
        'storageRequests': http.storageRequests,
        'requestBytes': http.requestBytes,
        'responseBytes': http.responseBytes,
        'timeToCatalogMs': firstCatalogMicros.single / 1000,
        'fullRefreshMs': timer.elapsedMicroseconds / 1000,
        'processRssBytes': ProcessInfo.currentRss,
      });
      http.close();
      await database.close();
    }

    print(
      'WP33_FAKE_BASELINE ${jsonEncode({'mode': 'production FirebaseSyncRuntime/Firebase REST clients with in-process fake Firestore responses', 'samplesPerSize': 1, 'billingReadCount': 'not measured; response documents and HTTP operations only', 'downloadBytes': 'fake JSON response body bytes; excludes TLS/framing', 'runs': runs})}',
    );
  }, timeout: const Timeout(Duration(minutes: 10)));
}

final class _BenchmarkIdentity implements FirebaseIdentitySession {
  _BenchmarkIdentity(this.uid);
  @override
  final String uid;
  @override
  String get cloudUid => uid;
  @override
  bool get isReadOnly => false;
  @override
  Future<String> tokenFor(String expectedUid) async => expectedUid == uid
      ? 'fake-benchmark-token'
      : throw StateError('unexpected uid');
  @override
  Future<SyncIdentity?> currentIdentity() async => SyncIdentity(uid);
}

final class _BenchmarkConsent implements SyncConsentProvider {
  @override
  Future<bool> isCloudSyncEnabled(String uid) async => true;
}

final class _CountingFakeFirestoreHttp extends FirebaseHttp {
  _CountingFakeFirestoreHttp(this.uid, this.materialCount) : super.platform();
  final String uid;
  final int materialCount;
  int httpRequests = 0;
  int materialDocumentsReturned = 0;
  int emptyChildQueries = 0;
  int documentGets404 = 0;
  int storageRequests = 0;
  int requestBytes = 0;
  int responseBytes = 0;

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
    httpRequests++;
    requestBytes += bytes?.length ?? length ?? 0;
    final path = uri.pathSegments;
    if (uri.host == 'storage.googleapis.com') storageRequests++;
    final documentsIndex = path.indexOf('documents');
    final relative = documentsIndex < 0
        ? const <String>[]
        : path.skip(documentsIndex + 1).toList();
    if (method != 'GET' ||
        relative.length < 3 ||
        relative[0] != 'users' ||
        relative[1] != uid) {
      return _reply(400, const {});
    }
    if (relative.length.isEven) {
      documentGets404++;
      return _reply(404, const {});
    }
    if (relative.length != 3 || relative[2] != 'materials') {
      emptyChildQueries++;
      return _reply(200, {'documents': []});
    }
    final offset = int.tryParse(uri.queryParameters['pageToken'] ?? '0') ?? 0;
    final end = (offset + 100).clamp(0, materialCount);
    final docs = <Map<String, Object>>[];
    for (var i = offset; i < end; i++) {
      final digest = i.toRadixString(16).padLeft(64, '0');
      docs.add({
        'name':
            'projects/demo-english-learning-player/databases/(default)/documents/users/$uid/materials/wp33-$i',
        'fields': {
          'ownerId': {'stringValue': uid},
          'schemaVersion': {'integerValue': '1'},
          'materialId': {'stringValue': 'wp33-$i'},
          'title': {'stringValue': 'Synthetic $i'},
          'audioAssetId': {'stringValue': 'asset-$i'},
          'assetSha256': {'stringValue': digest},
          'byteLength': {'integerValue': '${4 + i}'},
          'mediaType': {'stringValue': 'audio/mp4'},
          'storagePath': {'stringValue': 'users/$uid/assets/asset-$i/$digest'},
          'opId': {'stringValue': 'op-$i'},
          'payloadHash': {'stringValue': digest},
          'status': {'stringValue': 'cloudReady'},
        },
      });
    }
    materialDocumentsReturned += docs.length;
    return _reply(200, {
      'documents': docs,
      if (end < materialCount) 'nextPageToken': '$end',
    });
  }

  FirebaseResponse _reply(int status, Object json) {
    final bytes = utf8.encode(jsonEncode(json));
    return FirebaseResponse(status, Stream.value(bytes));
  }

  @override
  Stream<List<int>> read(FirebaseResponse response) async* {
    await for (final bytes in super.read(response)) {
      responseBytes += bytes.length;
      yield bytes;
    }
  }

  @override
  void close() {}
}

// The refresh benchmark does not download audio; this deliberately fails if
// a future code path unexpectedly attempts to use the media store.
final class _UnusedMediaStore implements MediaStore {
  @override
  Future<ImportedAudio> copyAndHash(
    AudioImportSource source, {
    Future<void> Function(ImportedAudio)? verifyBeforePublish,
  }) async => throw StateError('Unexpected media-store access in baseline');
  @override
  Stream<List<int>> read(String relativePath) =>
      Stream.error(StateError('Unexpected media-store access in baseline'));
  @override
  Future<StoredMediaReference?> open(String relativePath) async =>
      throw StateError('Unexpected media-store access in baseline');
}
