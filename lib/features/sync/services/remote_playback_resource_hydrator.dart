import 'package:crypto/crypto.dart';

import '../../../core/firebase/firebase_sync_log.dart';
import '../../../core/media_cache/remote_playback_descriptor.dart';
import '../../../core/sync/progress_policy.dart';
import '../../../core/sync/sync_contracts.dart';
import '../../library/data/sqlite_material_repository.dart';
import '../../progress/domain/progress_repository.dart';
import '../data/firebase_learning_sync.dart';
import '../data/firebase_material_transport.dart';
import '../data/firebase_progress_transport.dart';
import '../data/firebase_subtitle_sync.dart';
import '../data/sync_diagnostics.dart';
import '../domain/sync_v3.dart';
import 'cloud_material_download_service.dart';
import 'in_flight_sync_pass.dart';
import 'sync_v3_coordinator.dart';

/// Handles on-demand playback URIs, signed descriptors, offline downloads, and
/// lazy subtitle / learning / progress hydration for Sync V3.
final class RemotePlaybackResourceHydrator {
  RemotePlaybackResourceHydrator({
    required this.uid,
    required this.scopeId,
    required this.isReadOnly,
    required this.consent,
    required this.transport,
    required this.downloader,
    required this.repository,
    required this.subtitles,
    required this.progress,
    required this.isMaterialDeleted,
    required this.checkConsent,
    required this.clock,
    this.learning,
    this.progressTransport,
    this.syncV3Coordinator,
  });

  final String uid;
  final String scopeId;
  final bool isReadOnly;
  final SyncConsentProvider consent;
  final FirebaseMaterialTransport transport;
  final CloudMaterialDownloadService downloader;
  final SqliteMaterialRepository repository;
  final FirebaseSubtitleSync subtitles;
  final FirebaseLearningSync? learning;
  final ProgressRepository progress;
  final FirebaseProgressTransport? progressTransport;
  final SyncV3Coordinator? syncV3Coordinator;
  final Future<bool> Function(String id) isMaterialDeleted;
  final Future<void> Function() checkConsent;
  final DateTime Function() clock;

  final _subtitlePasses = <String, Future<void>>{};
  final _learningPasses = <String, Future<bool>>{};
  final _subtitleDownloadObservers = <String, Set<void Function()>>{};
  final _downloadingSubtitleIds = <String>{};
  final _progressPasses = <String, Future<void>>{};

  int _learningPending = 0;
  int _learningInvalid = 0;
  bool _learningUnavailable = false;
  String? _learningErrorCode;

  String? get learningStatus {
    if (_learningUnavailable) {
      return '學習教材同步暫時無法使用（${_learningErrorCode ?? 'unknown_sync_error'}），其他同步不受影響。';
    }
    if (_learningPending + _learningInvalid == 0) return null;
    return '學習教材待驗證 $_learningPending 份、無效 $_learningInvalid 份。';
  }

  Future<void> _downloadSubtitles(
    String id, {
    void Function()? onDownload,
  }) async {
    if (onDownload != null) {
      (_subtitleDownloadObservers[id] ??= {}).add(onDownload);
      if (_downloadingSubtitleIds.contains(id)) onDownload();
    }
    try {
      await joinSyncPass(_subtitlePasses, id, () async {
        try {
          final isPlatform =
              (await repository.readCloudMaterial(id))?.isPlatform ?? false;
          await subtitles.download(
            id,
            isPlatform: isPlatform,
            onDownload: () {
              _downloadingSubtitleIds.add(id);
              for (final observer in List.of(
                _subtitleDownloadObservers[id] ?? const <void Function()>{},
              )) {
                observer();
              }
            },
          );
        } finally {
          _downloadingSubtitleIds.remove(id);
        }
      });
    } finally {
      if (onDownload != null) {
        final observers = _subtitleDownloadObservers[id];
        observers?.remove(onDownload);
        if (observers?.isEmpty == true) _subtitleDownloadObservers.remove(id);
      }
    }
  }

  Future<bool> _downloadLearning(String id) =>
      joinSyncPass(_learningPasses, id, () => _pullLearning(id));

  Future<void> _downloadProgress(String id) =>
      joinSyncPass(_progressPasses, id, () => _pullProgress(id));

  Future<bool> _canPrepare(String id) async {
    if (await repository.readCloudMaterial(id) == null ||
        await isMaterialDeleted(id)) {
      return false;
    }
    await checkConsent();
    return true;
  }

  /// Local catalog manifests are the revision authority for playback
  /// hydration. Missing or unverified evidence falls back to the cloud.
  Future<bool> _hasVerifiedPlaybackSidecar(String id, String scope) async {
    final v3 = syncV3Coordinator;
    if (v3 == null) return false;
    final item = await repository.readCloudMaterial(id);
    final domain = item?.isPlatform == true
        ? SyncV3Domain.platformCatalog
        : SyncV3Domain.catalog;
    final before = await v3.store.read(domain);
    if (before == null) return false;
    final manifests = await repository.playbackManifests(id, scope);
    if (manifests.isEmpty) return false;
    bool matchesBytes(List<int> bytes, Map<String, Object?> manifest) =>
        bytes.length == manifest['byteLength'] &&
        sha256.convert(bytes).toString() == manifest['sha256'];
    if (scope == 'subtitles') {
      final tracks = await repository.listSubtitleTracks(id);
      for (final manifest in manifests) {
        final language = manifest['languageTag'];
        if (language is! String ||
            !tracks.any(
              (track) =>
                  track.isSelected &&
                  track.languageTag.toLowerCase() == language.toLowerCase() &&
                  track.offsetMs == (manifest['offsetMs'] ?? 0) &&
                  track.usesBilingualProjection ==
                      (manifest['cueProjection'] == 'bilingual') &&
                  matchesBytes(track.originalBytes, manifest),
            )) {
          return false;
        }
      }
      if (tracks.any(
        (track) =>
            track.isSelected &&
            track.isDownloadedReplica &&
            !manifests.any(
              (manifest) =>
                  manifest['languageTag'] == track.languageTag &&
                  matchesBytes(track.originalBytes, manifest),
            ),
      )) {
        return false;
      }
    } else {
      final service = learning;
      if (service == null || manifests.length != 1) return false;
      final manifest = manifests.single;
      final documentId = manifest['documentId'];
      if (documentId is! String) return false;
      final current = await service.repository.current(id);
      if (current == null ||
          !current.canLocate ||
          current.revision.documentId != documentId) {
        return false;
      }
      final bytes = await service.repository.exportRevision(id, documentId);
      if (bytes == null || !matchesBytes(bytes, manifest)) return false;
    }
    final after = await v3.store.read(domain);
    return after == before && await _canPrepare(id);
  }

  Future<void> preparePlaybackSubtitles(
    String id, {
    required void Function() onDownload,
    bool force = false,
  }) async {
    if (await _canPrepare(id) &&
        (force || !await _hasVerifiedPlaybackSidecar(id, 'subtitles'))) {
      await _downloadSubtitles(id, onDownload: onDownload);
    }
  }

  Future<void> preparePlaybackLearning(String id, {bool force = false}) async {
    if (await _canPrepare(id) &&
        (force || !await _hasVerifiedPlaybackSidecar(id, 'learning')) &&
        !await _downloadLearning(id)) {
      throw const SyncFailure(
        SyncFailureKind.transient,
        'learning_sync_unavailable',
      );
    }
  }

  Future<void> preparePlaybackProgress(String id) async {
    if (await _canPrepare(id)) await _downloadProgress(id);
  }

  Future<Uri?> openStream(String materialId, {bool hydrate = true}) async =>
      (await _openPlayback(materialId, hydrate: hydrate))?.uri;

  Future<RemotePlaybackDescriptor?> openPlaybackDescriptor(
    String materialId, {
    bool hydrate = true,
  }) async {
    final result = await _openPlayback(materialId, hydrate: hydrate);
    if (result == null) return null;
    return _descriptor(result.item, result.uri);
  }

  Future<({CloudMaterialMetadata item, Uri uri})?> _openPlayback(
    String materialId, {
    bool hydrate = true,
  }) async {
    final item = await repository.readCloudMaterial(materialId);
    if (item == null || await isMaterialDeleted(materialId)) return null;
    await checkConsent();
    final uri = await transport.requestPlaybackUri(uid, item);
    if (hydrate) {
      try {
        await Future.wait([
          () async {
            await preparePlaybackSubtitles(materialId, onDownload: () {});
            await preparePlaybackLearning(materialId);
          }(),
          _downloadProgress(materialId),
        ]);
      } on SyncFailure catch (error) {
        if (error.kind == SyncFailureKind.unauthenticated ||
            error.code == 'consent_required') {
          rethrow;
        }
      }
    }
    await checkConsent();
    if (await isMaterialDeleted(materialId)) return null;
    return (item: item, uri: uri);
  }

  RemotePlaybackDescriptor _descriptor(CloudMaterialMetadata item, Uri uri) {
    final raw = uri.queryParameters['X-Goog-Date'];
    final seconds = int.tryParse(uri.queryParameters['X-Goog-Expires'] ?? '');
    final match = RegExp(
      r'^(\d{4})(\d{2})(\d{2})T(\d{2})(\d{2})(\d{2})Z$',
    ).firstMatch(raw ?? '');
    if (match == null || seconds == null || seconds <= 0 || seconds > 604800) {
      throw const FormatException('Unsupported signed URL expiry');
    }
    final signedAt = DateTime.utc(
      int.parse(match[1]!),
      int.parse(match[2]!),
      int.parse(match[3]!),
      int.parse(match[4]!),
      int.parse(match[5]!),
      int.parse(match[6]!),
    );
    return RemotePlaybackDescriptor(
      profileId: scopeId,
      cloudUid: uid,
      materialId: item.materialId,
      sha256: item.sha256,
      byteLength: item.byteLength,
      mediaType: item.mediaType,
      storagePath: item.storagePath,
      uri: uri,
      expiresAt: signedAt.add(Duration(seconds: seconds)),
    );
  }

  Future<bool> isPlaybackCurrent(RemotePlaybackDescriptor descriptor) async {
    if (descriptor.profileId != scopeId ||
        descriptor.cloudUid != uid ||
        !await consent.isCloudSyncEnabled(uid) ||
        await isMaterialDeleted(descriptor.materialId)) {
      return false;
    }
    final item = await repository.readCloudMaterial(descriptor.materialId);
    return item != null &&
        item.sha256 == descriptor.sha256 &&
        item.byteLength == descriptor.byteLength &&
        item.mediaType == descriptor.mediaType &&
        item.storagePath == descriptor.storagePath &&
        await consent.isCloudSyncEnabled(uid);
  }

  Future<RemotePlaybackDescriptor?> refreshPlaybackDescriptor(
    RemotePlaybackDescriptor previous,
  ) async {
    if (!await isPlaybackCurrent(previous)) return null;
    final item = await repository.readCloudMaterial(previous.materialId);
    if (item == null || item.sha256 != previous.sha256) return null;
    final uri = await transport.requestPlaybackUri(uid, item);
    if (!await isPlaybackCurrent(previous)) return null;
    return _descriptor(item, uri);
  }

  Future<void> download(
    CloudMaterialMetadata metadata, {
    void Function(int bytesDownloaded, int totalBytes)? onProgress,
    void Function()? onAudioCached,
    void Function(CloudDownloadPhase phase)? onPhaseChanged,
  }) async {
    if (await isMaterialDeleted(metadata.materialId)) return;
    await checkConsent();
    if (!await transport.isCurrentAudio(uid, metadata)) {
      throw const SyncFailure(SyncFailureKind.transient, 'cloud_audio_updated');
    }
    void audioCached() {
      onAudioCached?.call();
      onPhaseChanged?.call(CloudDownloadPhase.subtitles);
    }

    final cached = await repository.audioAssetForMaterial(metadata.materialId);
    if (await downloader.reuseOfflineAudio(metadata, cached)) {
      audioCached();
    } else {
      onPhaseChanged?.call(CloudDownloadPhase.audio);
      await downloader.download(
        metadata,
        onProgress: onProgress,
        onAudioCached: audioCached,
      );
    }
    if (await isMaterialDeleted(metadata.materialId)) return;
    await _downloadSubtitles(metadata.materialId);
    if (!await _downloadLearning(metadata.materialId)) {
      throw const SyncFailure(
        SyncFailureKind.transient,
        'learning_sync_unavailable',
      );
    }
    final manifests = await repository.readOfflineMaterialManifests(
      metadata.materialId,
    );
    final expected = manifests.learning?['documentId'];
    if (expected is String) {
      final current = await learning?.repository.current(metadata.materialId);
      if (current?.revision.documentId != expected ||
          current?.canLocate != true) {
        throw const SyncFailure(
          SyncFailureKind.transient,
          'learning_offline_incomplete',
        );
      }
    }
    await _downloadProgress(metadata.materialId);
  }

  Future<bool> _pullLearning(String materialId) async {
    final service = learning;
    if (service == null) return true;
    try {
      final isPlatform =
          (await repository.readCloudMaterial(materialId))?.isPlatform ?? false;
      final report = await service.download(materialId, isPlatform: isPlatform);
      _learningPending += report.pending;
      _learningInvalid += report.invalid;
      return true;
    } on SyncFailure catch (error) {
      if (error.kind == SyncFailureKind.unauthenticated ||
          error.code == 'consent_required') {
        rethrow;
      }
      _learningUnavailable = true;
      _learningErrorCode ??= safeSyncCode(error.code);
      return false;
    }
  }

  Future<void> _pullProgress(String materialId) async {
    final source = progressTransport;
    if (source == null) return;
    await checkConsent();
    final progressSnapshot = await source.canonical(uid, materialId);
    FirebaseSyncLog.progressEvent(
      'progress_pull',
      reason: 'material_open',
      count: progressSnapshot == null ? 0 : 1,
      revision: progressSnapshot?.revision,
    );
    await checkConsent();
    if (progressSnapshot != null) {
      final checkpoint = isReadOnly
          ? ProgressCheckpoint(
              stream: (
                ownerId: scopeId,
                materialId: progressSnapshot.checkpoint.stream.materialId,
                deviceId: progressSnapshot.checkpoint.stream.deviceId,
                sessionId: progressSnapshot.checkpoint.stream.sessionId,
              ),
              positionMs: progressSnapshot.checkpoint.positionMs,
              state: progressSnapshot.checkpoint.state,
              sequence: progressSnapshot.checkpoint.sequence,
              baseRevision: progressSnapshot.checkpoint.baseRevision,
            )
          : progressSnapshot.checkpoint;
      await progress.mergeRemoteCanonical(
        checkpoint: checkpoint,
        revision: progressSnapshot.revision,
        nowMs: clock().millisecondsSinceEpoch,
      );
    }
  }
}
