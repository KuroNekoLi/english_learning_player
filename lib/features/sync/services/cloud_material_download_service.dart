import '../../../core/account/account_scope.dart';
import '../../../core/firebase/firebase_sync_log.dart';
import '../../../core/files/media_store.dart';
import '../../../core/sync/sync_contracts.dart';
import '../data/background_download_contracts.dart';
import '../../../core/files/audio_import_source.dart';
import '../../library/domain/material_repository.dart';
import '../../library/services/offline_material_verifier.dart'
    show hasCurrentOfflineAudio;

abstract interface class CloudMaterialDownloadTransport {
  /// The adapter must authenticate the caller and read only this UID's object.
  Stream<List<int>> readAudio({
    required String uid,
    required String storagePath,
  });
}

abstract interface class BackgroundCloudMaterialDownloadTransport {
  Future<BackgroundDownloadRequest> backgroundDownloadRequest({
    required String uid,
    required String materialId,
    required String sha256,
    required String extension,
    required String storagePath,
  });
}

abstract interface class CloudMaterialVersionReader {
  Future<bool> isCurrentAudio(String uid, CloudMaterialMetadata metadata);
}

abstract interface class PlatformMaterialDownloadTransport {
  Stream<List<int>> readPlatformAudio(
    String uid,
    CloudMaterialMetadata metadata,
  );

  Future<BackgroundDownloadRequest> platformBackgroundDownloadRequest({
    required String uid,
    required CloudMaterialMetadata metadata,
    required String extension,
  });
}

final class CloudMaterialDownloadService {
  const CloudMaterialDownloadService({
    required this._scope,
    this.remoteOwnerUid,
    required SyncIdentityProvider identityProvider,
    required SyncConsentProvider consentProvider,
    required this._transport,
    required this._repository,
    required this._mediaStore,
    this.backgroundDownloads,
  }) : _identity = identityProvider,
       _consent = consentProvider;

  final AccountScope _scope;
  final String? remoteOwnerUid;
  final SyncIdentityProvider _identity;
  final SyncConsentProvider _consent;
  final CloudMaterialDownloadTransport _transport;
  final CloudMaterialCacheRepository _repository;
  final MediaStore _mediaStore;
  final BackgroundDownloadPort? backgroundDownloads;

  String get _ownerUid => remoteOwnerUid ?? _scope.ownerId;

  Future<bool> reuseOfflineAudio(
    CloudMaterialMetadata metadata,
    StoredAudioAsset? asset,
  ) async {
    await _checkAccess();
    final available = await hasCurrentOfflineAudio(
      _mediaStore,
      asset,
      metadata,
      verifyBytes: true,
    );
    await _checkAccess();
    return available;
  }

  Future<LearningMaterial> download(
    CloudMaterialMetadata metadata, {
    void Function(int bytesDownloaded, int totalBytes)? onProgress,
    void Function()? onAudioCached,
  }) async {
    final uid = _ownerUid;
    final extension = switch (metadata.mediaType) {
      'audio/mpeg' => 'mp3',
      'audio/mp4' => 'm4a',
      'video/webm' => 'webm',
      _ => throw const SyncFailure(SyncFailureKind.invalidData, 'invalid_mime'),
    };
    final validPath = metadata.isPlatform
        ? CloudMaterialMetadata.isValidPlatformStoragePath(
            metadata.storagePath,
            metadata.assetId,
            metadata.sha256,
          )
        : metadata.storagePath ==
            'users/$uid/assets/${metadata.assetId}/${metadata.sha256}';
    if (!_segment(uid) ||
        !_segment(metadata.materialId) ||
        !_segment(metadata.assetId) ||
        metadata.byteLength <= 0 ||
        metadata.byteLength > maxMediaAssetBytes ||
        !RegExp(r'^[a-f0-9]{64}$').hasMatch(metadata.sha256) ||
        !validPath) {
      throw const SyncFailure(SyncFailureKind.invalidData, 'invalid_metadata');
    }
    await _checkAccess();
    FirebaseSyncLog.event(
      'download_start',
      'audio_video_blob',
      itemCount: 1,
      byteCount: metadata.byteLength,
    );
    BackgroundDownloadedFile? backgroundFile;
    try {
      final transport = _transport;
      final port = backgroundDownloads;
      if (port != null && metadata.isPlatform && transport is PlatformMaterialDownloadTransport) {
        final platformTransport =
            transport as PlatformMaterialDownloadTransport;
        final request = await platformTransport.platformBackgroundDownloadRequest(
          uid: _ownerUid,
          metadata: metadata,
          extension: extension,
        );
        await _checkAccess();
        backgroundFile = await port.download(
          request,
          onProgress: (progress) => onProgress?.call(
            (progress * metadata.byteLength).round(),
            metadata.byteLength,
          ),
        );
      } else if (port != null &&
          !metadata.isPlatform &&
          transport is BackgroundCloudMaterialDownloadTransport) {
        final backgroundTransport =
            transport as BackgroundCloudMaterialDownloadTransport;
        final request = await backgroundTransport.backgroundDownloadRequest(
          uid: _ownerUid,
          materialId: metadata.materialId,
          sha256: metadata.sha256,
          extension: extension,
          storagePath: metadata.storagePath,
        );
        await _checkAccess();
        backgroundFile = await port.download(
          request,
          onProgress: (progress) => onProgress?.call(
            (progress * metadata.byteLength).round(),
            metadata.byteLength,
          ),
        );
      }
      final audio = await _mediaStore.copyAndHash(
        AudioImportSource(
          sourceKey: metadata.materialId,
          name: 'download.$extension',
          openRead: () => backgroundFile == null
              ? _boundedRead(metadata, onProgress)
              : _boundedReadStream(
                  metadata,
                  backgroundFile.openRead(),
                  onProgress,
                ),
        ),
        verifyBeforePublish: (audio) async {
          if (audio.sha256 != metadata.sha256 ||
              audio.byteLength != metadata.byteLength ||
              audio.mediaType != metadata.mediaType) {
            throw const SyncFailure(
              SyncFailureKind.invalidData,
              'download_integrity_mismatch',
            );
          }
          if (transport is CloudMaterialVersionReader &&
              !await (transport as CloudMaterialVersionReader).isCurrentAudio(
                uid,
                metadata,
              )) {
            throw const SyncFailure(
              SyncFailureKind.transient,
              'cloud_audio_changed_during_download',
            );
          }
          await _checkAccess();
        },
      );
      await _checkAccess();
      final material = await _repository.cacheCloudAudio(
        materialId: metadata.materialId,
        title: metadata.title,
        cachedAt: DateTime.now().toUtc(),
        asset: StoredAudioAsset(
          id: metadata.assetId,
          sha256: audio.sha256,
          byteLength: audio.byteLength,
          mediaType: audio.mediaType,
          relativePath: audio.relativePath,
        ),
      );
      FirebaseSyncLog.event(
        'cache_store',
        'audio_video_blob',
        itemCount: 1,
        byteCount: audio.byteLength,
      );
      onAudioCached?.call();
      return material;
    } catch (_) {
      FirebaseSyncLog.event('download_failed', 'audio_video_blob');
      rethrow;
    } finally {
      await backgroundFile?.dispose();
    }
  }

  Stream<List<int>> _boundedRead(
    CloudMaterialMetadata metadata,
    void Function(int bytesDownloaded, int totalBytes)? onProgress,
  ) {
    final source =
        metadata.isPlatform && _transport is PlatformMaterialDownloadTransport
        ? (_transport as PlatformMaterialDownloadTransport).readPlatformAudio(
            _ownerUid,
            metadata,
          )
        : _transport.readAudio(
            uid: _ownerUid,
            storagePath: metadata.storagePath,
          );
    return _boundedReadStream(metadata, source, onProgress);
  }

  Stream<List<int>> _boundedReadStream(
    CloudMaterialMetadata metadata,
    Stream<List<int>> source,
    void Function(int bytesDownloaded, int totalBytes)? onProgress,
  ) async* {
    var length = 0;
    onProgress?.call(0, metadata.byteLength);
    await for (final chunk in source) {
      length += chunk.length;
      if (length > metadata.byteLength) {
        throw const SyncFailure(
          SyncFailureKind.invalidData,
          'download_integrity_mismatch',
        );
      }
      onProgress?.call(length, metadata.byteLength);
      yield chunk;
    }
  }

  Future<void> _checkAccess() async {
    final localUid = _scope.ownerId;
    final cloudUid = _ownerUid;
    if ((await _identity.currentIdentity())?.uid != localUid) {
      throw const SyncFailure(
        SyncFailureKind.unauthenticated,
        'account_changed',
      );
    }
    if (!await _consent.isCloudSyncEnabled(cloudUid)) {
      throw const SyncFailure(
        SyncFailureKind.permissionDenied,
        'consent_required',
      );
    }
    if ((await _identity.currentIdentity())?.uid != localUid) {
      throw const SyncFailure(
        SyncFailureKind.unauthenticated,
        'account_changed',
      );
    }
  }

  bool _segment(String value) =>
      value.isNotEmpty && value != '.' && value != '..' && !value.contains('/');
}
