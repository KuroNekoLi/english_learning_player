import 'package:crypto/crypto.dart' as crypto;

import '../../../core/sync/sync_contracts.dart';
import '../../auth/data/firebase_identity_session.dart';
import '../../../core/firebase/firebase_endpoint.dart';
import '../services/cloud_material_download_service.dart';
import 'background_download_contracts.dart';
import 'firebase_documents.dart';
import 'firebase_storage_objects.dart';
import '../../../core/sync/sync_delta_event.dart';
import 'firebase_sync_delta_transport.dart';

final class FirebaseMaterialTransport
    implements
        CloudSyncTransport,
        CloudMaterialIdentityReader,
        CloudMaterialDownloadTransport,
        CloudMaterialVersionReader,
        BackgroundCloudMaterialDownloadTransport,
        PlatformMaterialDownloadTransport {
  FirebaseMaterialTransport(
    FirebaseEndpoint endpoint,
    FirebaseIdentitySession session,
    FirebaseHttp http,
  ) : documents = FirebaseDocuments(endpoint, session, http),
      objects = FirebaseStorageObjects(endpoint, session, http),
      delta = FirebaseSyncDeltaTransport(
        FirebaseDocuments(endpoint, session, http),
      );

  final FirebaseDocuments documents;
  final FirebaseStorageObjects objects;
  final FirebaseSyncDeltaTransport delta;

  @override
  Future<CloudAssetReceipt> uploadAsset({
    required String uid,
    required CloudMediaAsset asset,
    required Stream<List<int>> Function() openRead,
    required String opId,
    required String payloadHash,
  }) => objects.uploadAsset(
    uid: uid,
    asset: asset,
    openRead: openRead,
    opId: opId,
    payloadHash: payloadHash,
  );

  @override
  Future<CloudMaterialMetadata?> lookupMaterialIdentity({
    required String uid,
    required String sha256,
    required String localMaterialId,
  }) async {
    final identity = await documents.readDocument(uid, [
      'users',
      uid,
      'materialIdentities',
      sha256,
    ]);
    if (identity == null) return null;
    final id = identity['materialId'];
    if (identity['schemaVersion'] != 1 ||
        identity['ownerId'] != uid ||
        identity['sha256'] != sha256 ||
        id is! String ||
        !RegExp(r'^[A-Za-z0-9_-]{1,128}$').hasMatch(id)) {
      throw const SyncFailure(
        SyncFailureKind.invalidData,
        'material_identity_conflict',
      );
    }
    final deleted = await documents.readDocument(uid, [
      'users',
      uid,
      'libraryChanges',
      'materialDeleted_$id',
    ]);
    final material = await readMaterial(uid, id);
    if (deleted != null ||
        material == null ||
        material.materialId != id ||
        material.sha256 != sha256) {
      throw const SyncFailure(
        SyncFailureKind.invalidData,
        'material_identity_dangling',
      );
    }
    final asset = await documents.readDocument(uid, [
      'users',
      uid,
      'mediaAssets',
      material.assetId,
    ]);
    if (asset == null ||
        asset['ownerId'] != uid ||
        asset['assetId'] != material.assetId ||
        asset['sha256'] != sha256 ||
        asset['byteLength'] != material.byteLength ||
        asset['mediaType'] != material.mediaType ||
        asset['storagePath'] != material.storagePath) {
      throw const SyncFailure(
        SyncFailureKind.invalidData,
        'material_identity_dangling',
      );
    }
    if (id != localMaterialId &&
        await readMaterial(uid, localMaterialId) != null) {
      throw const SyncFailure(
        SyncFailureKind.invalidData,
        'material_identity_conflict',
      );
    }
    await objects.verifyCanonicalAsset(uid, material);
    return material;
  }

  @override
  Future<void> publishAsset({
    required String uid,
    required CloudAssetMetadata metadata,
  }) async {
    final path = ['users', uid, 'mediaAssets', metadata.assetId];
    final record = metadata.toFirestoreDocument(uid);
    final existing = await documents.readDocument(uid, path);
    if (existing != null) {
      // Multiple local materials can reference the same immutable audio asset.
      for (final field in record.keys.where(
        (key) => key != 'opId' && key != 'payloadHash',
      )) {
        if (record[field] != existing[field]) _invalidAsset();
      }
      return;
    }
    try {
      await documents.writeDocument(uid, path, record, createOnly: true);
    } on SyncFailure catch (error) {
      if (error.kind != SyncFailureKind.permissionDenied &&
          error.code != 'firebase_http_409' &&
          error.code != 'firebase_http_400' &&
          error.code != 'firebase_http_412') {
        rethrow;
      }
      final raced = await documents.readDocument(uid, path);
      if (raced == null) rethrow;
      for (final field in record.keys.where(
        (key) => key != 'opId' && key != 'payloadHash',
      )) {
        if (record[field] != raced[field]) _invalidAsset();
      }
    }
  }

  @override
  Future<void> publishMaterial({
    required String uid,
    required CloudMaterialMetadata metadata,
  }) async {
    final materialPath = ['users', uid, 'materials', metadata.materialId];
    final identityPath = ['users', uid, 'materialIdentities', metadata.sha256];
    final identity = <String, Object>{
      'schemaVersion': 1,
      'ownerId': uid,
      'sha256': metadata.sha256,
      'materialId': metadata.materialId,
    };
    // An existing material ID remains stable. A competing offline alias is
    // retained locally for reconciliation instead of overwriting cloud content.
    for (var attempt = 0; attempt < 3; attempt++) {
      final currentIdentity = await documents.readDocument(uid, identityPath);
      if (currentIdentity != null &&
          identity.entries.any(
            (entry) => currentIdentity[entry.key] != entry.value,
          )) {
        throw const SyncFailure(
          SyncFailureKind.invalidData,
          'material_identity_conflict',
        );
      }
      final currentMaterial = await documents.readDocument(uid, materialPath);
      if (currentMaterial != null) {
        final current = CloudMaterialMetadata.fromDocument(
          uid,
          currentMaterial,
        );
        if (current.materialId != metadata.materialId ||
            current.sha256 != metadata.sha256 ||
            current.assetId != metadata.assetId ||
            current.byteLength != metadata.byteLength ||
            current.mediaType != metadata.mediaType ||
            current.storagePath != metadata.storagePath) {
          throw const SyncFailure(
            SyncFailureKind.invalidData,
            'material_identity_conflict',
          );
        }
        if (currentIdentity != null) return;
      } else if (currentIdentity != null) {
        throw const SyncFailure(
          SyncFailureKind.invalidData,
          'material_identity_dangling',
        );
      }
      try {
        await documents.createDocuments(uid, [
          if (currentIdentity == null) (path: identityPath, record: identity),
          if (currentMaterial == null)
            (path: materialPath, record: metadata.toFirestoreDocument(uid)),
        ]);
        return;
      } on SyncFailure catch (failure) {
        if (failure.code != 'material_identity_write_conflict' &&
            failure.kind != SyncFailureKind.permissionDenied) {
          rethrow;
        }
        // Read back after a race, rather than treating every denial as success.
        if (attempt == 2) rethrow;
      }
    }
  }

  Future<List<CloudMaterialMetadata>> listMaterials(String uid) async {
    final records = await documents.listDocuments(uid, [
      'users',
      uid,
      'materials',
    ]);
    return List.unmodifiable(
      records.map((record) => CloudMaterialMetadata.fromDocument(uid, record)),
    );
  }

  Future<CloudMaterialMetadata?> readMaterial(
    String uid,
    String materialId,
  ) async {
    final record = await documents.readDocument(uid, [
      'users',
      uid,
      'materials',
      materialId,
    ]);
    return record == null
        ? null
        : CloudMaterialMetadata.fromDocument(uid, record);
  }

  Future<List<SyncDeltaEvent>> listChanges(
    String uid,
    SyncDeltaScope scope, {
    SyncDeltaPosition? after,
    int pageSize = 100,
  }) => delta.listChanges(uid, scope, after: after, pageSize: pageSize);

  Future<SyncDeltaPosition?> latestChangePosition(
    String uid,
    SyncDeltaScope scope,
  ) => delta.latestPosition(uid, scope);

  Future<Uri> requestPlaybackUri(String uid, CloudMaterialMetadata item) async {
    final endpoint = documents.endpoint;
    final session = documents.session;
    final http = documents.http;
    final caller = session.uid;
    if (caller == null || session.cloudUid != uid) {
      throw const SyncFailure(
        SyncFailureKind.unauthenticated,
        'account_changed',
      );
    }
    final response = await http.send(
      'POST',
      endpoint.mediaPlaybackFunction,
      authorization: () async => 'Bearer ${await session.tokenFor(caller)}',
      contentType: 'application/json',
      bytes: FirebaseHttp.encode({
        'data': {
          'materialId': item.materialId,
          'sha256': item.sha256,
          'scope': item.catalogScope,
        },
      }),
    );
    await http.requireSuccess(response);
    final result = (await http.json(response))['result'];
    final raw = result is Map ? result['url'] : null;
    final uri = raw is String ? Uri.tryParse(raw) : null;
    if (uri == null ||
        uri.scheme != 'https' ||
        uri.host != 'storage.googleapis.com' ||
        uri.port != 443 ||
        uri.userInfo.isNotEmpty ||
        uri.pathSegments.join('/') !=
            '${endpoint.bucket}/${item.storagePath}' ||
        uri.queryParameters['X-Goog-Algorithm'] != 'GOOG4-RSA-SHA256' ||
        uri.queryParameters['X-Goog-Signature']?.isNotEmpty != true) {
      throw const SyncFailure(
        SyncFailureKind.invalidData,
        'invalid_playback_url',
      );
    }
    return uri;
  }

  @override
  Stream<List<int>> readAudio({
    required String uid,
    required String storagePath,
  }) => objects.readObject(uid, storagePath);

  @override
  Stream<List<int>> readPlatformAudio(
    String uid,
    CloudMaterialMetadata metadata,
  ) async* {
    final uri = await requestPlaybackUri(uid, metadata);
    final response = await documents.http.send('GET', uri);
    await documents.http.requireSuccess(response);
    yield* documents.http.read(response);
  }

  @override
  Future<BackgroundDownloadRequest> platformBackgroundDownloadRequest({
    required String uid,
    required CloudMaterialMetadata metadata,
    required String extension,
  }) async {
    final caller = documents.session.uid;
    if (caller == null || documents.session.cloudUid != uid) {
      throw const SyncFailure(
        SyncFailureKind.unauthenticated,
        'account_changed',
      );
    }
    final uri = await requestPlaybackUri(uid, metadata);
    final requestId = crypto.sha256
        .convert(
          '$caller|$uid|platform|${metadata.materialId}|${metadata.sha256}'
              .codeUnits,
        )
        .toString();
    final uidHash = crypto.sha256.convert(uid.codeUnits).toString();
    return BackgroundDownloadRequest(
      taskId: 'elp-$requestId',
      group: 'elp-cloud-$uidHash',
      url: uri,
      headers: const {},
      filename: '$requestId.$extension',
      directory: 'elp-cloud-downloads/$uidHash',
    );
  }

  @override
  Future<bool> isCurrentAudio(
    String uid,
    CloudMaterialMetadata metadata,
  ) async {
    final current = metadata.isPlatform
        ? await documents.readPlatformDocument([
            'platformCatalog',
            'v1',
            'materials',
            metadata.materialId,
          ])
        : await documents.readDocument(uid, [
            'users',
            uid,
            'materials',
            metadata.materialId,
          ]);
    final expectedOwner = metadata.isPlatform ? 'platform' : uid;
    return current != null &&
        current['ownerId'] == expectedOwner &&
        current['materialId'] == metadata.materialId &&
        current['status'] == 'cloudReady' &&
        current['audioAssetId'] == metadata.assetId &&
        current['assetSha256'] == metadata.sha256 &&
        current['byteLength'] == metadata.byteLength &&
        current['mediaType'] == metadata.mediaType &&
        current['storagePath'] == metadata.storagePath;
  }

  @override
  Future<BackgroundDownloadRequest> backgroundDownloadRequest({
    required String uid,
    required String materialId,
    required String sha256,
    required String extension,
    required String storagePath,
  }) => objects.backgroundDownloadRequest(
    uid: uid,
    materialId: materialId,
    sha256: sha256,
    extension: extension,
    path: storagePath,
  );

  static Never _invalidAsset() => throw const SyncFailure(
    SyncFailureKind.invalidData,
    'cloud_asset_integrity_mismatch',
  );
}
