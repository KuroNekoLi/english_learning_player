import 'package:english_learning_player/core/firebase/firebase_endpoint.dart';
import 'package:english_learning_player/core/sync/sync_contracts.dart';
import 'package:english_learning_player/features/auth/data/firebase_identity_session.dart';
import 'package:english_learning_player/features/sync/data/firebase_storage_objects.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  const uid = 'owner-1';
  final digest = List.filled(64, 'a').join();
  final endpoint = FirebaseEndpoint(
    project: 'english-learning-player-auth',
    bucket: 'english-learning-player-auth.firebasestorage.app',
    apiKey: 'public-test-api-key',
  );
  final session = _IdentitySession(uid);
  final http = createFirebaseHttp();
  final objects = FirebaseStorageObjects(endpoint, session, http);

  tearDown(http.close);

  test(
    'creates deterministic UID-scoped request without a refresh token',
    () async {
      final path = 'users/$uid/assets/asset-1/$digest';
      final first = await objects.backgroundDownloadRequest(
        uid: uid,
        materialId: 'lesson-1',
        sha256: digest,
        extension: 'm4a',
        path: path,
      );
      final second = await objects.backgroundDownloadRequest(
        uid: uid,
        materialId: 'lesson-1',
        sha256: digest,
        extension: 'm4a',
        path: path,
      );

      expect(first.taskId, second.taskId);
      expect(first.group, second.group);
      expect(first.url.host, 'firebasestorage.googleapis.com');
      expect(
        first.url.path,
        contains('users%2F$uid%2Fassets%2Fasset-1%2F$digest'),
      );
      expect(first.url.queryParameters['alt'], 'media');
      expect(first.filename, endsWith('.m4a'));
      expect(first.headers.keys, {'Authorization'});
    },
  );

  test(
    'rejects a Storage path outside the requested UID before task creation',
    () async {
      await expectLater(
        objects.backgroundDownloadRequest(
          uid: uid,
          materialId: 'lesson-1',
          sha256: digest,
          extension: 'm4a',
          path: 'users/other/assets/asset-1/$digest',
        ),
        throwsA(isA<SyncFailure>()),
      );
    },
  );
}

final class _IdentitySession implements FirebaseIdentitySession {
  _IdentitySession(this.uid);

  @override
  final String uid;

  @override
  String get cloudUid => uid;

  @override
  bool get isReadOnly => false;

  @override
  Future<SyncIdentity?> currentIdentity() async => SyncIdentity(uid);

  @override
  Future<String> tokenFor(String expectedUid) async {
    if (expectedUid != uid) throw StateError('UID mismatch.');
    return 'ephemeral-test-token';
  }
}
