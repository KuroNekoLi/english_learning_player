import 'dart:convert';
import 'dart:io';

import 'package:drift/drift.dart' show driftRuntimeOptions;
import 'package:drift/native.dart';
import 'package:english_learning_player/core/db/account_scope.dart';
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
  test('T-LC-04 emulator: mutable current upload, retry, pending, overwrite and deletion', () async {
    final endpoint = FirebaseEndpoint(
      project: 'demo-english-learning-player',
      bucket: 'demo-english-learning-player.appspot.com',
      apiKey: 'fake-api-key',
      emulatorHost: '127.0.0.1',
    );
    final http = FirebaseHttp();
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
    expect(await documents.listDocuments(uid, collection), isEmpty);
    await syncA.publish(materialId, first.documentId);
    await syncA.publish(materialId, first.documentId);
    expect(failing.learningUploads, 1);
    expect((await documents.listDocuments(uid, collection)).length, 1);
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
    expect(failing.learningUploads, 2);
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
}

final class _FailOnceManifestHttp extends FirebaseHttp {
  _FailOnceManifestHttp(this.delegate) : super.platform();
  final FirebaseHttp delegate;
  bool _fail = true;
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
    if (_fail &&
        method == 'POST' &&
        uri.pathSegments.last == 'documents:commit') {
      _fail = false;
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
