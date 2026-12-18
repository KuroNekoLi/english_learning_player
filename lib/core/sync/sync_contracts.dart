import 'dart:convert' show utf8;

export 'sync_identity.dart';

abstract interface class SyncConsentProvider {
  Future<bool> isCloudSyncEnabled(String uid);
}

const maxMediaAssetBytes = 200 * 1024 * 1024;

const supportedMediaTypes = {'audio/mp4', 'audio/mpeg', 'video/webm'};

final class CloudMediaAsset {
  const CloudMediaAsset({
    required this.id,
    required this.sha256,
    required this.byteLength,
    required this.mediaType,
  });

  final String id;
  final String sha256;
  final int byteLength;
  final String mediaType;
}

final class CloudAssetReceipt {
  const CloudAssetReceipt({
    required this.storagePath,
    required this.sha256,
    required this.byteLength,
    required this.mediaType,
  });

  final String storagePath;
  final String sha256;
  final int byteLength;
  final String mediaType;
}

final class CloudMaterialMetadata {
  const CloudMaterialMetadata({
    required this.materialId,
    required this.title,
    this.sourceFileName,
    this.publishedAt,
    this.publishedAtPrecision,
    this.sourceChannelId,
    this.sourceChannelName,
    required this.assetId,
    required this.sha256,
    required this.byteLength,
    required this.mediaType,
    required this.storagePath,
    this.catalogScope = 'private',
    required this.opId,
    required this.payloadHash,
  });

  final String materialId;
  final String title;
  final String? sourceFileName;
  final DateTime? publishedAt;
  final String? publishedAtPrecision;
  final String? sourceChannelId;
  final String? sourceChannelName;
  final String assetId;
  final String sha256;
  final int byteLength;
  final String mediaType;
  final String storagePath;
  final String catalogScope;
  final String opId;
  final String payloadHash;

  bool get isPlatform => catalogScope == 'platform';

  static bool isValidPlatformStoragePath(
    String path,
    String assetId,
    String sha256,
  ) {
    if (path == 'platform/assets/$assetId/$sha256') return true;
    final parts = path.split('/');
    return parts.length == 5 &&
        parts[0] == 'users' &&
        RegExp(r'^[A-Za-z0-9_-]{1,128}$').hasMatch(parts[1]) &&
        parts[2] == 'assets' &&
        parts[3] == assetId &&
        parts[4] == sha256;
  }

  static CloudMaterialMetadata fromDocument(
    String uid,
    Map<String, Object?> fields, {
    String? scopeOverride,
  }) {
    final materialId = fields['materialId'];
    final assetId = fields['audioAssetId'];
    final sha = fields['assetSha256'];
    final size = fields['byteLength'];
    final mime = fields['mediaType'];
    final path = fields['storagePath'];
    final title = fields['title'];
    final sourceFileName = fields['sourceFileName'];
    final opId = fields['opId'];
    final payloadHash = fields['payloadHash'];
    final rawScope = scopeOverride ?? fields['catalogScope'];
    final isPlatformScope =
        rawScope == 'platform' || fields['ownerId'] == 'platform';
    final expectedOwner = isPlatformScope ? 'platform' : uid;
    final id = RegExp(r'^[A-Za-z0-9_-]{1,128}$');
    final digest = RegExp(r'^[a-f0-9]{64}$');
    if (fields['schemaVersion'] != 1 ||
        fields['ownerId'] != expectedOwner ||
        fields['status'] != 'cloudReady' ||
        materialId is! String ||
        !id.hasMatch(materialId) ||
        assetId is! String ||
        !id.hasMatch(assetId) ||
        sha is! String ||
        !digest.hasMatch(sha) ||
        size is! int ||
        size <= 0 ||
        size > maxMediaAssetBytes ||
        mime is! String ||
        !supportedMediaTypes.contains(mime) ||
        path is! String ||
        (isPlatformScope
            ? !isValidPlatformStoragePath(path, assetId, sha)
            : path != 'users/$uid/assets/$assetId/$sha') ||
        title is! String ||
        title.isEmpty ||
        (sourceFileName != null &&
            (sourceFileName is! String ||
                sourceFileName.isEmpty ||
                utf8.encode(sourceFileName).length > 1024)) ||
        opId is! String ||
        opId.isEmpty ||
        payloadHash is! String ||
        !digest.hasMatch(payloadHash)) {
      throw const SyncFailure(SyncFailureKind.invalidData, 'invalid_catalog');
    }
    return CloudMaterialMetadata(
      materialId: materialId,
      title: title,
      sourceFileName: sourceFileName as String?,
      publishedAt: DateTime.tryParse(
        fields['publishedAt'] is String ? fields['publishedAt'] as String : '',
      )?.toUtc(),
      publishedAtPrecision: fields['publishedAtPrecision'] is String
          ? fields['publishedAtPrecision'] as String
          : null,
      sourceChannelId: fields['sourceChannelId'] is String
          ? fields['sourceChannelId'] as String
          : null,
      sourceChannelName: fields['sourceChannelName'] is String
          ? fields['sourceChannelName'] as String
          : null,
      assetId: assetId,
      sha256: sha,
      byteLength: size,
      mediaType: mime,
      storagePath: path,
      catalogScope: isPlatformScope ? 'platform' : 'private',
      opId: opId,
      payloadHash: payloadHash,
    );
  }

  Map<String, Object> toFirestoreDocument(String uid) {
    return {
      'schemaVersion': 1,
      'ownerId': isPlatform ? 'platform' : uid,
      'materialId': materialId,
      'title': title,
      'sourceFileName': ?sourceFileName,
      'publishedAt': ?publishedAt?.toUtc().toIso8601String(),
      'publishedAtPrecision': ?publishedAtPrecision,
      'sourceChannelId': ?sourceChannelId,
      'sourceChannelName': ?sourceChannelName,
      'audioAssetId': assetId,
      'assetSha256': sha256,
      'byteLength': byteLength,
      'mediaType': mediaType,
      'storagePath': storagePath,
      'opId': opId,
      'payloadHash': payloadHash,
      'status': 'cloudReady',
    };
  }

  Map<String, Object> toLocalCatalogDocument(String uid) => {
    ...toFirestoreDocument(uid),
    'catalogScope': catalogScope,
  };
}

enum CloudDownloadPhase { queued, audio, subtitles, failed }

final class CloudDownloadProgress {
  const CloudDownloadProgress({
    required this.materialId,
    required this.title,
    required this.phase,
    required this.bytesDownloaded,
    required this.totalBytes,
    this.audioCached = false,
  });

  final String materialId;
  final String title;
  final CloudDownloadPhase phase;
  final int bytesDownloaded;
  final int totalBytes;
  final bool audioCached;

  double? get fraction => totalBytes <= 0
      ? null
      : (bytesDownloaded / totalBytes).clamp(0, 1).toDouble();
}

final class CloudAssetMetadata {
  const CloudAssetMetadata({
    required this.assetId,
    required this.sha256,
    required this.byteLength,
    required this.mediaType,
    required this.storagePath,
    required this.opId,
    required this.payloadHash,
  });

  final String assetId;
  final String sha256;
  final int byteLength;
  final String mediaType;
  final String storagePath;
  final String opId;
  final String payloadHash;

  Map<String, Object> toFirestoreDocument(String uid) => {
    'schemaVersion': 1,
    'ownerId': uid,
    'assetId': assetId,
    'sha256': sha256,
    'byteLength': byteLength,
    'mediaType': mediaType,
    'storagePath': storagePath,
    'opId': opId,
    'payloadHash': payloadHash,
  };

  Map<String, String> toStorageCustomMetadata(String uid) => {
    'ownerId': uid,
    'assetId': assetId,
    'sha256': sha256,
    'opId': opId,
    'payloadHash': payloadHash,
  };
}

abstract interface class CloudSyncTransport {
  /// Uploads idempotently to the caller's authenticated UID namespace.
  Future<CloudAssetReceipt> uploadAsset({
    required String uid,
    required CloudMediaAsset asset,
    required Stream<List<int>> Function() openRead,
    required String opId,
    required String payloadHash,
  });

  Future<void> publishAsset({
    required String uid,
    required CloudAssetMetadata metadata,
  });

  /// Publishes only after [receipt] has been verified against local metadata.
  Future<void> publishMaterial({
    required String uid,
    required CloudMaterialMetadata metadata,
  });
}

/// Optional authoritative lookup for upload preflight. A missing index is
/// distinct from a dangling/deleted canonical material (which is an error).
abstract interface class CloudMaterialIdentityReader {
  Future<CloudMaterialMetadata?> lookupMaterialIdentity({
    required String uid,
    required String sha256,
    required String localMaterialId,
  });
}

enum SyncFailureKind {
  transient,
  unauthenticated,
  permissionDenied,
  invalidData,
}

final class SyncFailure implements Exception {
  const SyncFailure(this.kind, this.code);

  final SyncFailureKind kind;
  final String code;

  @override
  String toString() => 'SyncFailure($kind, $code)';
}

abstract interface class SyncOutbox {
  Future<SyncOperation?> claimNext(String ownerId, DateTime now);
  Future<void> complete(String ownerId, String opId, DateTime now);
  Future<void> release(String ownerId, String opId, DateTime now);
  Future<void> deferForAuthentication(
    String ownerId,
    String opId,
    DateTime now,
  );
  Future<void> fail({
    required String ownerId,
    required String opId,
    required String code,
    required bool retryable,
    required DateTime now,
    required DateTime? retryAt,
  });
  Future<void> resumeAuthenticated(String ownerId, DateTime now);
  Future<void> retryNeedsAttention(String ownerId, String opId, DateTime now);
  Future<int> retryPermissionDeniedStandaloneSubtitles(
    String ownerId,
    DateTime now,
  );
}

enum SyncOperationKind { material, subtitle, standaloneSubtitle, learning }

final class SyncOperation {
  const SyncOperation({
    required this.ownerId,
    required this.opId,
    required this.entityId,
    required this.payloadJson,
    required this.payloadHash,
    required this.attempts,
    this.kind = SyncOperationKind.material,
  });

  final String ownerId;
  final String opId;
  final String entityId;
  final String payloadJson;
  final String payloadHash;
  final int attempts;
  final SyncOperationKind kind;
}
