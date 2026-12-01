import 'package:uuid/uuid.dart';

import '../../../core/sync/sync_contracts.dart';
import '../../../core/sync/progress_policy.dart';
import '../../dictionary/data/firebase_word_bank_sync.dart';
import '../../library/data/sqlite_material_repository.dart';
import '../../progress/data/progress_repository.dart';
import '../../progress/domain/progress_models.dart';
import '../../progress/services/progress_sync_coordinator.dart';
import '../data/firebase_material_transport.dart';
import '../data/firebase_library_sync.dart';
import '../data/firebase_progress_transport.dart';
import '../data/firebase_subtitle_sync.dart';
import '../data/firebase_standalone_subtitle_sync.dart';
import 'cloud_material_download_service.dart';
import 'cloud_sync_coordinator.dart';

final class FirebaseSyncRuntime {
  FirebaseSyncRuntime({
    required this.uid,
    String? scopeId,
    this.isReadOnly = false,
    this.library,
    this.wordBank,
    required this.hasDueMedia,
    required this.transport,
    this.coordinator,
    required this.downloader,
    required this.consent,
    required this.repository,
    required this.subtitles,
    this.standaloneSubtitles,
    required this.progress,
    required this.progressTransport,
    required this.progressCoordinator,
  }) : scopeId = scopeId ?? uid;

  final String uid;
  final String scopeId;
  final bool isReadOnly;
  final FirebaseLibrarySync? library;
  final FirebaseWordBankSync? wordBank;
  final Future<bool> Function(DateTime now) hasDueMedia;
  Future<SyncRunResult>? _mediaPass;
  Future<List<CloudMaterialMetadata>>? _catalogPass;
  final FirebaseMaterialTransport transport;
  final CloudSyncCoordinator? coordinator;
  final CloudMaterialDownloadService downloader;
  final SyncConsentProvider consent;
  final SqliteMaterialRepository repository;
  final FirebaseSubtitleSync subtitles;
  final FirebaseStandaloneSubtitleSync? standaloneSubtitles;
  final ProgressRepository progress;
  final FirebaseProgressTransport? progressTransport;
  final ProgressSyncCoordinator? progressCoordinator;

  Future<List<CloudMaterialMetadata>> refresh({void Function()? onCatalog}) =>
      _catalogPass ??= _refresh(onCatalog).whenComplete(() {
        _catalogPass = null;
      });

  Future<List<CloudMaterialMetadata>> _refresh(
    void Function()? onCatalog,
  ) async {
    await _checkConsent();
    await library?.pull();
    final rawCatalog = await transport.listMaterials(uid);
    final catalog = await library?.project(rawCatalog) ?? rawCatalog;
    await _checkConsent();
    await repository.replaceCloudCatalog(catalog);
    onCatalog?.call();
    const batchSize = 6;
    SyncFailure? syncIssue;
    Future<void> hydrate(Future<void> Function() action) async {
      try {
        await action();
      } on SyncFailure catch (error) {
        if (error.kind == SyncFailureKind.unauthenticated ||
            error.code == 'consent_required') {
          rethrow;
        }
        syncIssue ??= error;
      }
    }

    try {
      for (var start = 0; start < catalog.length; start += batchSize) {
        await Future.wait(
          catalog.skip(start).take(batchSize).map((item) async {
            await Future.wait([
              hydrate(() => subtitles.download(item.materialId)),
              hydrate(() => _pullProgress(item.materialId)),
            ]);
          }),
        );
      }
      if (standaloneSubtitles case final source?) {
        await hydrate(source.downloadAll);
      }
      if (syncIssue case final error?) throw error;
    } finally {
      onCatalog?.call();
    }
    return catalog;
  }

  Future<Uri?> openStream(String materialId) async {
    final item = await repository.readCloudMaterial(materialId);
    if (item == null || await isMaterialDeleted(materialId)) return null;
    await _checkConsent();
    final uri = await transport.requestPlaybackUri(uid, item);
    try {
      // A learner can open a row as soon as the catalog is visible, before the
      // background pass reaches this lesson's subtitles and resume position.
      await Future.wait([
        subtitles.download(materialId),
        _pullProgress(materialId),
      ]);
    } on SyncFailure catch (error) {
      if (error.kind == SyncFailureKind.unauthenticated ||
          error.code == 'consent_required') {
        rethrow;
      }
      // Use the last verified local subtitle and progress data on failure.
    }
    await _checkConsent();
    return uri;
  }

  Future<void> download(
    CloudMaterialMetadata metadata, {
    void Function(int bytesDownloaded, int totalBytes)? onProgress,
    void Function()? onAudioCached,
    void Function(CloudDownloadPhase phase)? onPhaseChanged,
  }) async {
    if (await isMaterialDeleted(metadata.materialId)) return;
    await _checkConsent();
    if (!await transport.isCurrentAudio(uid, metadata)) {
      throw const SyncFailure(SyncFailureKind.transient, 'cloud_audio_updated');
    }
    onPhaseChanged?.call(CloudDownloadPhase.audio);
    await downloader.download(
      metadata,
      onProgress: onProgress,
      onAudioCached: () {
        onAudioCached?.call();
        onPhaseChanged?.call(CloudDownloadPhase.subtitles);
      },
    );
    if (await isMaterialDeleted(metadata.materialId)) return;
    await subtitles.download(metadata.materialId);
    await _pullProgress(metadata.materialId);
  }

  Future<bool> isMaterialDeleted(String id) async =>
      await library?.local.materialDeleted(id) ?? false;

  Future<List<ProgressCandidate>> conflicts(String materialId) =>
      progress.unresolvedCandidates(materialId);

  Future<void> resolve(ProgressCandidate candidate, bool useCandidate) async {
    if (isReadOnly) return;
    final materialId = candidate.checkpoint.stream.materialId;
    final local = await progress.canonical(materialId);
    if (local == null) return;
    await progress.resolveCandidate(
      candidateId: candidate.id,
      observedCanonicalRevision: local.revision,
      useCandidatePosition: useCandidate,
      resolutionStream: (
        ownerId: uid,
        materialId: materialId,
        deviceId: await progress.deviceId(),
        sessionId: const Uuid().v4(),
      ),
      nowMs: DateTime.now().millisecondsSinceEpoch,
    );
  }

  Future<void> _pullProgress(String materialId) async {
    final source = progressTransport;
    if (source == null) return;
    await _checkConsent();
    final progressSnapshot = await source.canonical(uid, materialId);
    await _checkConsent();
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
        nowMs: DateTime.now().millisecondsSinceEpoch,
      );
    }
  }

  Future<void> _checkConsent() async {
    if (!await consent.isCloudSyncEnabled(uid)) {
      throw const SyncFailure(
        SyncFailureKind.permissionDenied,
        'consent_required',
      );
    }
  }

  /// Bound a foreground sync pass and stop at a retry or authorization boundary.
  Future<SyncRunResult> sync({
    bool mediaOnly = false,
    bool retryPermissionDeniedStandaloneSubtitles = false,
  }) async {
    if (isReadOnly) return SyncRunResult.idle;
    final status = await (_mediaPass ??= _runMediaPass(
      retryPermissionDeniedStandaloneSubtitles:
          retryPermissionDeniedStandaloneSubtitles,
    ));
    return !mediaOnly && status == SyncRunResult.idle
        ? _syncProgress()
        : status;
  }

  Future<SyncRunResult> _runMediaPass({
    required bool retryPermissionDeniedStandaloneSubtitles,
  }) async {
    try {
      return await _syncMedia(
        retryPermissionDeniedStandaloneSubtitles:
            retryPermissionDeniedStandaloneSubtitles,
      );
    } finally {
      _mediaPass = null;
    }
  }

  Future<SyncRunResult> _syncMedia({
    required bool retryPermissionDeniedStandaloneSubtitles,
  }) async {
    final coordinator = this.coordinator;
    if (coordinator == null) return SyncRunResult.idle;
    if (!await consent.isCloudSyncEnabled(uid)) {
      return SyncRunResult.waitingForConsent;
    }
    // Check the catalog before uploading any audio to Storage. A project
    // configured for sign-in and Storage may still lack the Firestore database.
    await transport.documents.checkCollectionAccess(uid, [
      'users',
      uid,
      'materials',
    ]);
    if (retryPermissionDeniedStandaloneSubtitles) {
      await coordinator.retryPermissionDeniedStandaloneSubtitles();
    }
    SyncRunResult mediaResult = SyncRunResult.uploaded;
    for (var i = 0; i < 20; i++) {
      final status = await coordinator.runOne();
      if (status != SyncRunResult.uploaded) {
        mediaResult = status;
        break;
      }
    }
    if (mediaResult == SyncRunResult.waitingForAuthentication ||
        mediaResult == SyncRunResult.waitingForConsent) {
      return mediaResult;
    }
    try {
      final sent = await library?.push() ?? false;
      if (sent && mediaResult == SyncRunResult.idle) {
        return SyncRunResult.uploaded;
      }
    } on SyncFailure catch (error) {
      if (error.code == 'consent_required') {
        return SyncRunResult.waitingForConsent;
      }
      if (error.kind == SyncFailureKind.permissionDenied) {
        return SyncRunResult.needsAttention;
      }
      rethrow;
    }
    return mediaResult;
  }

  /// Sync only progress outbox operations without forcing a catalog scan.
  /// Called by the background loop even when there are no media operations.
  Future<SyncRunResult> syncProgress() => _syncProgress();

  Future<SyncRunResult> _syncProgress() async {
    final runner = progressCoordinator;
    if (runner == null) return SyncRunResult.idle;
    for (var i = 0; i < 20; i++) {
      switch (await runner.runOne()) {
        case ProgressSyncRunResult.committed:
          continue;
        case ProgressSyncRunResult.idle:
          return SyncRunResult.idle;
        case ProgressSyncRunResult.waitingForConsent:
          return SyncRunResult.waitingForConsent;
        case ProgressSyncRunResult.waitingForAuthentication:
          return SyncRunResult.waitingForAuthentication;
        case ProgressSyncRunResult.retryScheduled:
          return SyncRunResult.retryScheduled;
        case ProgressSyncRunResult.needsAttention:
          return SyncRunResult.needsAttention;
      }
    }
    return SyncRunResult.uploaded;
  }
}
