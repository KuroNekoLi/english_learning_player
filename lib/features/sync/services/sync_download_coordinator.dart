import '../../../core/sync/sync_contracts.dart';
import 'firebase_sync_runtime.dart';

/// Coordinates offline material download tracking and progress publication
/// without coupling directly to Riverpod or UI state.
final class SyncDownloadCoordinator {
  final Set<String> _activeDownloads = {};

  bool get hasActiveDownloads => _activeDownloads.isNotEmpty;

  Future<void> downloadRequested({
    required FirebaseSyncRuntime runtime,
    required String materialId,
    required bool Function() sameAccount,
    required Future<bool> Function(FirebaseSyncRuntime) canPresent,
    required bool Function(String uid) canUpdateProgress,
    required void Function(CloudDownloadProgress progress) onPublishProgress,
    required void Function(String materialId) onRemoveProgress,
    required void Function() onRefreshLibrary,
    required void Function() onInvalidateLibrary,
  }) async {
    if (!await canPresent(runtime) || !sameAccount()) {
      throw const SyncFailure(
        SyncFailureKind.permissionDenied,
        'consent_required',
      );
    }
    final metadata = await runtime.repository.readCloudMaterial(materialId);
    if (!sameAccount()) return;
    if (metadata == null) {
      throw const SyncFailure(
        SyncFailureKind.invalidData,
        'missing_catalog_item',
      );
    }
    if (!await canPresent(runtime)) {
      throw const SyncFailure(
        SyncFailureKind.permissionDenied,
        'consent_required',
      );
    }
    if (!sameAccount()) return;
    await downloadOne(
      runtime: runtime,
      metadata: metadata,
      requestedNow: true,
      sameAccount: () => sameAccount(),
      canPresent: canPresent,
      canUpdateProgress: canUpdateProgress,
      onPublishProgress: onPublishProgress,
      onRemoveProgress: onRemoveProgress,
      onRefreshLibrary: onRefreshLibrary,
      onInvalidateLibrary: onInvalidateLibrary,
    );
  }

  Future<void> downloadOne({
    required FirebaseSyncRuntime runtime,
    required CloudMaterialMetadata metadata,
    bool requestedNow = false,
    required bool Function() sameAccount,
    required Future<bool> Function(FirebaseSyncRuntime) canPresent,
    required bool Function(String uid) canUpdateProgress,
    required void Function(CloudDownloadProgress progress) onPublishProgress,
    required void Function(String materialId) onRemoveProgress,
    required void Function() onRefreshLibrary,
    required void Function() onInvalidateLibrary,
  }) async {
    if (await runtime.isMaterialDeleted(metadata.materialId) ||
        !await canPresent(runtime)) {
      return;
    }
    final scopeId = runtime.scopeId;
    final key = '$scopeId::${metadata.materialId}';
    if (!_activeDownloads.add(key)) return;
    var phase = CloudDownloadPhase.queued;
    var bytesDownloaded = 0;

    void publish(CloudDownloadProgress progress) {
      if (canUpdateProgress(scopeId)) onPublishProgress(progress);
    }

    publish(
      CloudDownloadProgress(
        materialId: metadata.materialId,
        title: metadata.title,
        phase: phase,
        bytesDownloaded: 0,
        totalBytes: metadata.byteLength,
      ),
    );
    try {
      if (requestedNow) {
        await runtime.repository.requestOfflineDownload(metadata);
      }
      await runtime.download(
        metadata,
        onProgress: (received, total) {
          phase = CloudDownloadPhase.audio;
          bytesDownloaded = received;
          publish(
            CloudDownloadProgress(
              materialId: metadata.materialId,
              title: metadata.title,
              phase: phase,
              bytesDownloaded: received,
              totalBytes: total,
            ),
          );
        },
        onAudioCached: () {
          if (sameAccount()) onRefreshLibrary();
        },
        onPhaseChanged: (nextPhase) {
          phase = nextPhase;
          publish(
            CloudDownloadProgress(
              materialId: metadata.materialId,
              title: metadata.title,
              phase: phase,
              bytesDownloaded: bytesDownloaded,
              totalBytes: metadata.byteLength,
              audioCached: phase == CloudDownloadPhase.subtitles,
            ),
          );
        },
      );
      if (!await canPresent(runtime)) {
        if (sameAccount()) onRemoveProgress(metadata.materialId);
        return;
      }
      onInvalidateLibrary();
      if (sameAccount()) onRemoveProgress(metadata.materialId);
    } catch (error) {
      if (!sameAccount()) return;
      if (error is SyncFailure && error.code == 'consent_required') {
        onRemoveProgress(metadata.materialId);
        return;
      }
      final cached = await _isCached(runtime, metadata);
      if (cached) onInvalidateLibrary();
      publish(
        CloudDownloadProgress(
          materialId: metadata.materialId,
          title: metadata.title,
          phase: CloudDownloadPhase.failed,
          bytesDownloaded: bytesDownloaded,
          totalBytes: metadata.byteLength,
          audioCached: cached || phase == CloudDownloadPhase.subtitles,
        ),
      );
    } finally {
      try {
        if (sameAccount()) {
          await runtime.repository.finishOfflineDownload(metadata);
        }
      } finally {
        _activeDownloads.remove(key);
      }
    }
  }

  Future<bool> _isCached(
    FirebaseSyncRuntime runtime,
    CloudMaterialMetadata metadata,
  ) async {
    try {
      final asset = await runtime.repository.audioAssetForMaterial(
        metadata.materialId,
      );
      return asset != null &&
          asset.relativePath.isNotEmpty &&
          asset.sha256 == metadata.sha256;
    } catch (_) {
      return false;
    }
  }
}
