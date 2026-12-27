import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:drift/drift.dart' show driftRuntimeOptions;
import 'package:drift/native.dart';
import 'package:english_learning_player/core/account/account_scope.dart';
import 'package:english_learning_player/core/db/local_database.dart';
import 'package:english_learning_player/core/firebase/firebase_endpoint.dart';
import 'package:english_learning_player/core/sync/sync_contracts.dart';
import 'package:english_learning_player/features/auth/data/firebase_account_session.dart';
import 'package:english_learning_player/features/auth/social_sign_in.dart';
import 'package:english_learning_player/features/learning_content/data/sqlite_learning_content_repository.dart';
import 'package:english_learning_player/features/sync/data/firebase_documents.dart';
import 'package:english_learning_player/features/sync/data/firebase_learning_sync.dart';
import 'package:english_learning_player/features/sync/data/firebase_storage_objects.dart';
import 'package:flutter_test/flutter_test.dart';

import '../../fakes/fake_cloud_sync.dart';
import '../learning_content/learning_repository_test.dart'
    show seed, original, revised, count;

void main() {
  driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;
  test('T-LC-04 emulator: legacy read, immutable publish, retry, pending and logical deletion', () async {
    final endpoint = FirebaseEndpoint(
      project: 'demo-english-learning-player',
      bucket: 'demo-english-learning-player.appspot.com',
      apiKey: 'fake-api-key',
      emulatorHost: '127.0.0.1',
    );
    final http = _IsolatedEmulatorHttp();
    addTearDown(http.close);
    final sender = FirebaseAccountSession(endpoint, http);
    final receiver = FirebaseAccountSession(endpoint, http);
    final credential = ProviderIdToken(
      jsonEncode({
        'sub': 'learning-${DateTime.now().microsecondsSinceEpoch}',
        'email': 'learning@example.test',
        'email_verified': true,
      }),
    );
    final uid = (await sender.signInWithProvider(
      SocialProvider.google,
      () async => credential,
    ))!;
    expect(
      await receiver.signInWithProvider(
        SocialProvider.google,
        () async => credential,
      ),
      uid,
    );
    final owner = AccountScope(uid);
    final dbA = LocalDatabase(NativeDatabase.memory());
    final dbB = LocalDatabase(NativeDatabase.memory());
    addTearDown(dbA.close);
    addTearDown(dbB.close);
    await seed(dbA, owner, 'learning-fixture');
    await seed(dbB, owner, 'learning-fixture');
    await dbB.customStatement('DELETE FROM subtitle_tracks WHERE owner_id=?', [
      uid,
    ]);
    final a = SqliteLearningContentRepository(scope: owner, database: dbA);
    final b = SqliteLearningContentRepository(scope: owner, database: dbB);
    final consent = FakeSyncConsentProvider();
    final documents = FirebaseDocuments(endpoint, sender, http);
    const materialId = 'learning-fixture';
    const assetId = 'learning-asset';
    final digest = 'a' * 64;
    final storagePath = 'users/$uid/assets/$assetId/$digest';
    await documents.writeDocument(
      uid,
      ['users', uid, 'mediaAssets', assetId],
      CloudAssetMetadata(
        assetId: assetId,
        sha256: digest,
        byteLength: 3,
        mediaType: 'audio/mpeg',
        storagePath: storagePath,
        opId: 'fixture',
        payloadHash: 'b' * 64,
      ).toFirestoreDocument(uid),
    );
    await documents.writeDocument(
      uid,
      ['users', uid, 'materials', materialId],
      CloudMaterialMetadata(
        materialId: materialId,
        title: 'Synthetic',
        assetId: assetId,
        sha256: digest,
        byteLength: 3,
        mediaType: 'audio/mpeg',
        storagePath: storagePath,
        opId: 'fixture',
        payloadHash: 'b' * 64,
      ).toFirestoreDocument(uid),
    );
    final failing = _FailOnceManifestHttp(http);
    final syncA = FirebaseLearningSync(
      uid: uid,
      documents: FirebaseDocuments(endpoint, sender, failing),
      objects: FirebaseStorageObjects(endpoint, sender, failing),
      repository: a,
      consent: consent,
      readOnly: false,
    );
    final syncB = FirebaseLearningSync(
      uid: uid,
      documents: FirebaseDocuments(endpoint, receiver, http),
      objects: FirebaseStorageObjects(endpoint, receiver, http),
      repository: b,
      consent: consent,
      readOnly: false,
    );
    final first = await a.publish(materialId, original());
    final firstBytes = (await a.exportRevision(materialId, first.documentId))!;
    final firstSha = sha256.convert(firstBytes).toString();
    final legacyPath = 'users/$uid/learning/$materialId/current';
    const boundary = 'elp-legacy-fixture';
    final metadata = jsonEncode({
      'name': legacyPath,
      'contentType': 'application/json',
      'metadata': {'ownerId': uid, 'sha256': firstSha},
    });
    final legacyResponse = await http.send(
      'POST',
      endpoint.storage(query: {'name': legacyPath}),
      authorization: () async => 'Firebase ${await sender.tokenFor(uid)}',
      contentType: 'multipart/related; boundary=$boundary',
      headers: const {'X-Goog-Upload-Protocol': 'multipart'},
      bytes: [
        ...utf8.encode(
          '--$boundary\r\nContent-Type: application/json; charset=utf-8\r\n\r\n'
          '$metadata\r\n--$boundary\r\nContent-Type: application/json\r\n\r\n',
        ),
        ...firstBytes,
        ...utf8.encode('\r\n--$boundary--'),
      ],
    );
    await http.requireSuccess(legacyResponse);
    await http.read(legacyResponse).drain<void>();
    final currentPath = [
      'users',
      uid,
      'materials',
      materialId,
      'learningDocuments',
      'current',
    ];
    final legacyManifest = <String, Object>{
      'schemaVersion': 1,
      'ownerId': uid,
      'materialId': materialId,
      'documentId': first.documentId,
      'sha256': firstSha,
      'byteLength': firstBytes.length,
      'storagePath': legacyPath,
    };
    await documents.writeDocument(uid, currentPath, legacyManifest);
    expect((await syncB.download(materialId)).pending, 1);

    await expectLater(
      syncA.publish(materialId, first.documentId),
      throwsA(
        isA<SyncFailure>().having(
          (e) => e.kind,
          'kind',
          SyncFailureKind.transient,
        ),
      ),
    );
    expect(failing.learningUploads, 1);
    final collection = [
      'users',
      uid,
      'materials',
      materialId,
      'learningDocuments',
    ];
    expect(await documents.readDocument(uid, currentPath), legacyManifest);
    await syncA.publish(materialId, first.documentId);
    await syncA.publish(materialId, first.documentId);
    expect(failing.learningUploads, 1);
    expect((await documents.listDocuments(uid, collection)).length, 1);
    final immutableFirst = (await documents.readDocument(uid, currentPath))!;
    expect(
      immutableFirst['storagePath'],
      'users/$uid/learning/$materialId/$firstSha',
    );
    final pending = await syncB.download(materialId);
    expect(pending.pending, 1);
    expect(await count(dbB, 'learning_remote_pending'), 1);
    expect(await b.current(materialId), isNull);
    expect(await count(dbB, 'sync_outbox'), 0);
    await seed(dbB, owner, materialId);
    expect((await syncB.download(materialId)).cached, 1);
    expect(await count(dbB, 'learning_remote_pending'), 0);
    expect(
      (await b.current(materialId))!.revision.documentId,
      first.documentId,
    );
    final second = await a.publish(materialId, revised());
    failing.failNextManifest = true;
    await expectLater(
      syncA.publish(materialId, second.documentId),
      throwsA(isA<SyncFailure>()),
    );
    expect(await documents.readDocument(uid, currentPath), immutableFirst);
    expect((await syncB.download(materialId)).cached, 0);
    expect(
      (await b.current(materialId))!.revision.documentId,
      first.documentId,
    );
    await syncA.publish(materialId, second.documentId);
    await syncA.publish(
      materialId,
      first.documentId,
    ); // stale job must be a no-op
    expect((await syncB.download(materialId)).cached, 1);
    expect((await b.history(materialId)).length, 2);
    expect(
      (await b.current(materialId))!.revision.documentId,
      second.documentId,
    );
    expect(await count(dbB, 'sync_outbox'), 0);
    expect((await syncB.download(materialId)).cached, 0);
    final dbC = LocalDatabase(NativeDatabase.memory());
    addTearDown(dbC.close);
    await seed(dbC, owner, materialId);
    final c = SqliteLearningContentRepository(scope: owner, database: dbC);
    final syncC = FirebaseLearningSync(
      uid: uid,
      documents: FirebaseDocuments(endpoint, receiver, http),
      objects: FirebaseStorageObjects(endpoint, receiver, http),
      repository: c,
      consent: consent,
      readOnly: false,
    );
    expect((await syncC.download(materialId)).cached, 1);
    expect(
      (await c.current(materialId))!.revision.documentId,
      second.documentId,
    );
    expect(failing.learningUploads, 2); // second failed commit did not reupload
    final secondManifest = (await documents.readDocument(uid, currentPath))!;
    final secondSha = secondManifest['sha256'];
    expect(
      secondManifest['storagePath'],
      'users/$uid/learning/$materialId/$secondSha',
    );
    final preserved = await FirebaseStorageObjects(endpoint, receiver, http)
        .readObject(uid, immutableFirst['storagePath']! as String)
        .expand((chunk) => chunk)
        .toList();
    expect(preserved, firstBytes);
    expect((await documents.listDocuments(uid, collection)).length, 1);
    expect(
      (await documents.readDocument(uid, [
        ...collection,
        'current',
      ]))!['documentId'],
      second.documentId,
    );
    final readerTransport = FirebaseLearningSync(
      uid: uid,
      documents: documents,
      objects: FirebaseStorageObjects(endpoint, receiver, http),
      repository: b,
      consent: consent,
      readOnly: true,
    );
    await expectLater(
      readerTransport.deleteCurrent(materialId),
      throwsA(
        isA<SyncFailure>().having((e) => e.code, 'code', 'learning_read_only'),
      ),
    );
    await expectLater(
      readerTransport.publish(materialId, second.documentId),
      throwsA(
        isA<SyncFailure>().having((e) => e.code, 'code', 'learning_read_only'),
      ),
    );
    await syncA.deleteCurrent(materialId);
    await syncB.download(materialId);
    expect(await b.current(materialId), isNull);
    expect((await b.history(materialId)).length, 2);
    expect(await documents.listDocuments(uid, collection), isEmpty);
    consent.enabled = false;
    await expectLater(
      syncB.download(materialId),
      throwsA(
        isA<SyncFailure>().having((e) => e.code, 'code', 'consent_required'),
      ),
    );
  }, skip: Platform.environment['ELP_RUN_FIREBASE_TEST'] != '1');

  test(
    'Coordinator immutable publication imports into real ELP repository',
    () async {
      final fixture = jsonDecode(
        Platform.environment['BBC_EMULATOR_FIXTURE_JSON']!,
      ) as Map<String, dynamic>;
      final endpoint = FirebaseEndpoint(
        project: 'demo-bbc-coordinator',
        bucket: 'demo-bbc-coordinator.appspot.com',
        apiKey: 'demo-key',
        emulatorHost: '127.0.0.1',
      );
      final http = _IsolatedEmulatorHttp();
      addTearDown(http.close);
      final session = FirebaseAccountSession(endpoint, http);
      final uid = await session.signIn(
        Platform.environment['BBC_EMULATOR_EMAIL'] ??
            'bbc-acceptance@example.test',
        Platform.environment['ELP_BBC_EMULATOR_PASSWORD']!,
      );
      final expectedOwner = Platform.environment['BBC_EMULATOR_OWNER_UID'];
      if (expectedOwner != null) {
        expect(uid, expectedOwner);
      } else {
        expect(uid, 'test-bbc-owner');
      }
      final owner = AccountScope(uid);
      final db = LocalDatabase(NativeDatabase.memory());
      addTearDown(db.close);
      final videoId = fixture['video_id'] as String;
      final materialId = 'bbc_$videoId';
      await seed(
        db,
        owner,
        materialId,
        content: File(fixture['subtitle'] as String).readAsStringSync(),
      );
      final repo = SqliteLearningContentRepository(scope: owner, database: db);
      final documents = FirebaseDocuments(endpoint, session, http);
      final sync = FirebaseLearningSync(
        uid: uid,
        documents: documents,
        objects: FirebaseStorageObjects(endpoint, session, http),
        repository: repo,
        consent: FakeSyncConsentProvider(),
        readOnly: false,
      );
      final manifest = (await documents.readDocument(uid, [
        'users',
        uid,
        'materials',
        materialId,
        'learningDocuments',
        'current',
      ]))!;
      final digest = sha256
          .convert(
            File(fixture['learning_content'] as String).readAsBytesSync(),
          )
          .toString();
      expect(manifest['sha256'], digest);
      expect(
        manifest['storagePath'],
        'users/$uid/learning/$materialId/$digest',
      );
      expect(await sync.download(materialId), (
        cached: 1,
        pending: 0,
        invalid: 0,
      ));
      final selected = (await repo.current(materialId))!;
      expect(selected.canLocate, isTrue);
      expect(selected.revision.documentId, manifest['documentId']);
      expect(await count(db, 'sync_outbox'), 0);
      expect(await sync.download(materialId), (
        cached: 0,
        pending: 0,
        invalid: 0,
      ));
    },
    skip: Platform.environment['ELP_RUN_BBC_PUBLICATION_TEST'] != '1',
  );
}

final class _FailOnceManifestHttp extends FirebaseHttp {
  _FailOnceManifestHttp(this.delegate) : super.platform();
  final FirebaseHttp delegate;
  bool failNextManifest = true;
  int learningUploads = 0;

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
    if (method == 'POST' &&
        (uri.queryParameters['name']?.contains('/learning/') ?? false)) {
      learningUploads++;
    }
    if (failNextManifest &&
        method == 'POST' &&
        uri.pathSegments.last == 'documents:commit') {
      failNextManifest = false;
      return FirebaseResponse(503, Stream.value(utf8.encode('{}')));
    }
    return delegate.send(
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
  void close() {}
}

/// Test transport only: keep production endpoint unchanged and use the ports
/// supplied by this emulator invocation, not any concurrently running emulator.
final class _IsolatedEmulatorHttp extends FirebaseHttp {
  _IsolatedEmulatorHttp() : super.platform();
  final _delegate = createFirebaseHttp();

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
  }) {
    final env = switch (uri.port) {
      9099 => 'FIREBASE_AUTH_EMULATOR_HOST',
      8080 => 'FIRESTORE_EMULATOR_HOST',
      9199 => 'FIREBASE_STORAGE_EMULATOR_HOST',
      _ => throw StateError('Unexpected test endpoint'),
    };
    final host = Platform.environment[env];
    if (uri.scheme != 'http' || uri.host != '127.0.0.1' || host == null) {
      throw StateError('Explicit isolated emulator required');
    }
    final target = Uri.parse('http://$host');
    if (target.host != '127.0.0.1' || !target.hasPort) {
      throw StateError('Loopback emulator required');
    }
    return _delegate.send(
      method,
      uri.replace(port: target.port),
      authorization: authorization,
      contentType: contentType,
      headers: headers,
      bytes: bytes,
      body: body,
      length: length,
    );
  }

  @override
  void close() => _delegate.close();
}
