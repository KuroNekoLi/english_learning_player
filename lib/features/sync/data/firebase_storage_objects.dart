import 'dart:convert';

import 'package:crypto/crypto.dart' as crypto;
import 'package:uuid/uuid.dart';

import '../../../core/sync/sync_contracts.dart';
import '../../auth/data/firebase_identity_session.dart';
import '../../../core/firebase/firebase_endpoint.dart';
import 'background_download_contracts.dart';

final class FirebaseStorageObjects {
  const FirebaseStorageObjects(this.endpoint, this.session, this.http);

  final FirebaseEndpoint endpoint;
  final FirebaseIdentitySession session;
  final FirebaseHttp http;

  Future<String> _authToken() async {
    final uid = session.uid;
    if (uid == null) {
      throw const SyncFailure(
        SyncFailureKind.unauthenticated,
        'firebase_sign_in_required',
      );
    }
    return session.tokenFor(uid);
  }

  Future<CloudAssetReceipt> uploadAsset({
    required String uid,
    required CloudMediaAsset asset,
    required Stream<List<int>> Function() openRead,
    required String opId,
    required String payloadHash,
  }) async {
    if (asset.byteLength <= 0 ||
        asset.byteLength > maxMediaAssetBytes ||
        !supportedMediaTypes.contains(asset.mediaType) ||
        !RegExp(r'^[a-f0-9]{64}$').hasMatch(asset.sha256)) {
      throw const SyncFailure(
        SyncFailureKind.invalidData,
        'invalid_media_metadata',
      );
    }
    final path = 'users/$uid/assets/${asset.id}/${asset.sha256}';
    var metadata = await _objectMetadata(uid, path);
    if (metadata == null) {
      final boundary = const Uuid().v4();
      final fields = {
        'name': path,
        'contentType': asset.mediaType,
        'metadata': {
          'ownerId': uid,
          'assetId': asset.id,
          'sha256': asset.sha256,
          'opId': opId,
          'payloadHash': payloadHash,
        },
      };
      final leading = utf8.encode(
        '--$boundary\r\nContent-Type: application/json; charset=utf-8\r\n\r\n'
        '${jsonEncode(fields)}\r\n--$boundary\r\n'
        'Content-Type: ${asset.mediaType}\r\n\r\n',
      );
      final trailing = utf8.encode('\r\n--$boundary--');
      Stream<List<int>> parts() async* {
        yield leading;
        yield* openRead();
        yield trailing;
      }

      final response = await http.send(
        'POST',
        endpoint.storage(query: {'name': path}),
        authorization: () async => 'Firebase ${await _authToken()}',
        contentType: 'multipart/related; boundary=$boundary',
        headers: const {'X-Goog-Upload-Protocol': 'multipart'},
        body: parts(),
        length: leading.length + asset.byteLength + trailing.length,
      );
      if (response.statusCode == 403 || response.statusCode == 409) {
        // Another retry may have created the immutable object.
        await http.read(response).drain<void>();
        metadata = await _objectMetadata(uid, path);
        if (metadata == null) {
          throw const SyncFailure(
            SyncFailureKind.permissionDenied,
            'storage_write_denied',
          );
        }
      } else {
        await http.requireSuccess(response);
        metadata = await http.json(response);
      }
    }
    final custom = metadata['metadata'];
    if (metadata['name'] != path ||
        metadata['contentType'] != asset.mediaType ||
        int.tryParse('${metadata['size']}') != asset.byteLength ||
        custom is! Map ||
        custom['ownerId'] != uid ||
        custom['assetId'] != asset.id ||
        custom['sha256'] != asset.sha256) {
      _invalidAsset();
    }

    var length = 0;
    final digest = await crypto.sha256
        .bind(
          readObject(uid, path).map((chunk) {
            length += chunk.length;
            if (length > asset.byteLength) _invalidAsset();
            return chunk;
          }),
        )
        .first;
    if (length != asset.byteLength || digest.toString() != asset.sha256) {
      _invalidAsset();
    }
    return CloudAssetReceipt(
      storagePath: path,
      sha256: digest.toString(),
      byteLength: length,
      mediaType: asset.mediaType,
    );
  }

  /// Verify the canonical immutable object's metadata without downloading bytes.
  Future<void> verifyCanonicalAsset(
    String uid,
    CloudMaterialMetadata material,
  ) async {
    final metadata = await _objectMetadata(uid, material.storagePath);
    final custom = metadata?['metadata'];
    if (metadata == null ||
        metadata['name'] != material.storagePath ||
        metadata['contentType'] != material.mediaType ||
        int.tryParse('${metadata['size']}') != material.byteLength ||
        custom is! Map ||
        custom['ownerId'] != uid ||
        custom['assetId'] != material.assetId ||
        custom['sha256'] != material.sha256) {
      _invalidAsset();
    }
  }

  Stream<List<int>> readObject(String uid, String path) async* {
    if (!path.startsWith('users/$uid/')) {
      throw const SyncFailure(
        SyncFailureKind.permissionDenied,
        'invalid_owner_path',
      );
    }
    final response = await http.send(
      'GET',
      endpoint.storage(object: path, query: const {'alt': 'media'}),
      authorization: () async => 'Firebase ${await _authToken()}',
    );
    await http.requireSuccess(response);
    yield* http.read(response);
  }

  Future<BackgroundDownloadRequest> backgroundDownloadRequest({
    required String uid,
    required String materialId,
    required String sha256,
    required String extension,
    required String path,
  }) async {
    if (!path.startsWith('users/$uid/') ||
        !RegExp(r'^[a-f0-9]{64}$').hasMatch(sha256)) {
      throw const SyncFailure(
        SyncFailureKind.permissionDenied,
        'invalid_owner_path',
      );
    }
    final requestUid = session.uid;
    if (requestUid == null) {
      throw const SyncFailure(
        SyncFailureKind.unauthenticated,
        'firebase_sign_in_required',
      );
    }
    final requestId = crypto.sha256
        .convert('$requestUid|$uid|$materialId|$sha256'.codeUnits)
        .toString();
    final uidHash = crypto.sha256.convert(uid.codeUnits).toString();
    final token = await session.tokenFor(requestUid);
    return BackgroundDownloadRequest(
      taskId: 'elp-$requestId',
      group: 'elp-cloud-$uidHash',
      url: endpoint.storage(object: path, query: const {'alt': 'media'}),
      headers: {'Authorization': 'Firebase $token'},
      filename: '$requestId.$extension',
      directory: 'elp-cloud-downloads/$uidHash',
    );
  }

  Future<void> putSubtitleObject({
    required String uid,
    required String path,
    required List<int> bytes,
    required String digest,
  }) => _putSmallObject(
    uid: uid,
    path: path,
    bytes: bytes,
    digest: digest,
    type: 'application/x-subrip',
  );

  Future<void> putLearningObject({
    required String uid,
    required String path,
    required List<int> bytes,
    required String digest,
  }) async {
    final segments = path.split('/');
    if (segments.length != 5 ||
        segments[0] != 'users' ||
        segments[1] != uid ||
        segments[2] != 'learning' ||
        !RegExp(r'^[A-Za-z0-9_-]{1,128}$').hasMatch(segments[3]) ||
        !RegExp(r'^[a-f0-9]{64}$').hasMatch(digest) ||
        bytes.isEmpty ||
        bytes.length > 2097152 ||
        crypto.sha256.convert(bytes).toString() != digest ||
        !path.endsWith('/$digest') ||
        session.uid != uid) {
      _invalidAsset();
    }
    await _putSmallObject(
      uid: uid,
      path: path,
      bytes: bytes,
      digest: digest,
      type: 'application/json',
    );
  }

  Future<void> _putSmallObject({
    required String uid,
    required String path,
    required List<int> bytes,
    required String digest,
    required String type,
  }) async {
    var existing = await _objectMetadata(uid, path);
    if (existing == null) {
      final boundary = const Uuid().v4();
      final metadata = {
        'name': path,
        'contentType': type,
        'metadata': {'ownerId': uid, 'sha256': digest},
      };
      final response = await http.send(
        'POST',
        endpoint.storage(query: {'name': path}),
        authorization: () async => 'Firebase ${await _authToken()}',
        contentType: 'multipart/related; boundary=$boundary',
        headers: const {'X-Goog-Upload-Protocol': 'multipart'},
        bytes: [
          ...utf8.encode(
            '--$boundary\r\nContent-Type: application/json; charset=utf-8\r\n\r\n'
            '${jsonEncode(metadata)}\r\n--$boundary\r\nContent-Type: $type\r\n\r\n',
          ),
          ...bytes,
          ...utf8.encode('\r\n--$boundary--'),
        ],
      );
      if (response.statusCode == 403 ||
          response.statusCode == 409 ||
          response.statusCode == 412) {
        await http.read(response).drain<void>();
        existing = await _objectMetadata(uid, path);
        if (existing == null) {
          throw const SyncFailure(
            SyncFailureKind.permissionDenied,
            'subtitle_write_denied',
          );
        }
      } else {
        await http.requireSuccess(response);
        existing = await http.json(response);
      }
    }
    final custom = existing['metadata'];
    if (type == 'application/json' &&
        (custom is! Map ||
            custom['ownerId'] != uid ||
            custom['sha256'] != digest)) {
      _invalidAsset();
    }
    if (existing['name'] != path ||
        existing['contentType'] != type ||
        int.tryParse('${existing['size']}') != bytes.length) {
      _invalidAsset();
    }
  }

  Future<void> deleteCurrentLearningObject(
    String uid,
    String materialId,
  ) async {
    if (session.uid != uid ||
        !RegExp(r'^[A-Za-z0-9_-]{1,128}$').hasMatch(materialId)) {
      _invalidAsset();
    }
    final response = await http.send(
      'DELETE',
      endpoint.storage(object: 'users/$uid/learning/$materialId/current'),
      authorization: () async => 'Firebase ${await _authToken()}',
    );
    if (response.statusCode != 404) await http.requireSuccess(response);
    await http.read(response).drain<void>();
  }

  Future<Map<String, dynamic>?> _objectMetadata(String uid, String path) async {
    final response = await http.send(
      'GET',
      endpoint.storage(object: path),
      authorization: () async => 'Firebase ${await _authToken()}',
    );
    if (response.statusCode == 404) {
      await http.read(response).drain<void>();
      return null;
    }
    await http.requireSuccess(response);
    return http.json(response);
  }

  static Never _invalidAsset() => throw const SyncFailure(
    SyncFailureKind.invalidData,
    'cloud_asset_integrity_mismatch',
  );
}
