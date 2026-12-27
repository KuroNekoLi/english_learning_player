import 'package:flutter/foundation.dart';
import 'package:uuid/uuid.dart';

import '../../../core/firebase/firebase_read_budget.dart';
import '../../../core/firebase/firebase_sync_log.dart';
import '../../../core/media_cache/remote_playback_descriptor.dart';
import '../../../core/sync/sync_contracts.dart';
import '../../dictionary/data/firebase_word_bank_sync.dart';
import '../../library/data/sqlite_material_repository.dart';
import '../../progress/domain/progress_repository.dart';
import '../../progress/domain/progress_models.dart';
import '../../progress/services/progress_sync_coordinator.dart';
import '../data/firebase_learning_sync.dart';
import '../data/firebase_library_sync.dart';
import '../data/firebase_material_transport.dart';
import '../data/firebase_progress_transport.dart';
import '../data/firebase_standalone_subtitle_sync.dart';
import '../data/firebase_subtitle_sync.dart';
import '../data/sync_diagnostics.dart';
import '../domain/sync_v3.dart';
import 'cloud_material_download_service.dart';
import 'cloud_sync_coordinator.dart';
import 'in_flight_sync_pass.dart';
import 'remote_playback_resource_hydrator.dart';
import 'sync_pass_orchestrator.dart';
import 'sync_v3_coordinator.dart';

/// Single-track Sync V3 runtime façade coordinating domain pull, outbox push,
/// and on-demand playback hydration.
final class FirebaseSyncRuntime {
  FirebaseSyncRuntime({
    required this.uid,
    String? scopeId,
    this.isReadOnly = false,
    this.library,
    this.wordBank,
    this.diagnostics,
    this.syncV3Coordinator,
    this.lazyWordBankPull = false,
    this.drainV3DeferredProgress,
    required this.hasDueMedia,
    required this.transport,
    this.coordinator,
    required this.downloader,
    required this.consent,
    required this.repository,
    required this.subtitles,
    this.learning,
    this.standaloneSubtitles,
    required this.progress,
    required this.progressTransport,
    required this.progressCoordinator,
    DateTime Function()? clock,
  }) : scopeId = scopeId ?? uid,
       _clock = clock ?? DateTime.now {
    _hydrator = RemotePlaybackResourceHydrator(
      uid: uid,
      scopeId: this.scopeId,
      isReadOnly: isReadOnly,
      consent: consent,
      transport: transport,
      downloader: downloader,
      repository: repository,
      subtitles: subtitles,
      learning: learning,
      progress: progress,
      progressTransport: progressTransport,
      syncV3Coordinator: syncV3Coordinator,
      isMaterialDeleted: isMaterialDeleted,
      checkConsent: _checkConsent,
      clock: _clock,
    );
    _orchestrator = SyncPassOrchestrator(
      uid: uid,
      isReadOnly: isReadOnly,
      hasDueMedia: hasDueMedia,
      transport: transport,
      consent: consent,
      library: library,
      coordinator: coordinator,
      progressCoordinator: progressCoordinator,
      clock: _clock,
    );
  }

  final String uid;
  final String scopeId;
  final bool isReadOnly;
  final FirebaseLibrarySync? library;
  final FirebaseWordBankSync? wordBank;
  final SyncDiagnosticsStore? diagnostics;
  final SyncV3Coordinator? syncV3Coordinator;
  final bool lazyWordBankPull;
  final Future<void> Function()? drainV3DeferredProgress;
  final Future<bool> Function(DateTime now) hasDueMedia;
  final FirebaseMaterialTransport transport;
  final CloudSyncCoordinator? coordinator;
  final CloudMaterialDownloadService downloader;
  final SyncConsentProvider consent;
  final SqliteMaterialRepository repository;
  final FirebaseSubtitleSync subtitles;
  final FirebaseLearningSync? learning;
  final FirebaseStandaloneSubtitleSync? standaloneSubtitles;
  final ProgressRepository progress;
  final FirebaseProgressTransport? progressTransport;
  final ProgressSyncCoordinator? progressCoordinator;
  final DateTime Function() _clock;

  final _catalogPass = ScopedSyncPass<List<CloudMaterialMetadata>>();
  late final RemotePlaybackResourceHydrator _hydrator;
  late final SyncPassOrchestrator _orchestrator;

  bool wordBankChanged = false;
  String? wordBankV2Issue;

  SyncPhase get mediaResultPhase => _orchestrator.mediaResultPhase;
  String? get mediaIssueCode => _orchestrator.mediaIssueCode;
  String? get learningStatus => _hydrator.learningStatus;

  Future<void> preparePlaybackSubtitles(
    String id, {
    required void Function() onDownload,
    bool force = false,
  }) => _hydrator.preparePlaybackSubtitles(
    id,
    onDownload: onDownload,
    force: force,
  );

  Future<void> preparePlaybackLearning(String id, {bool force = false}) =>
      _hydrator.preparePlaybackLearning(id, force: force);

  Future<void> preparePlaybackProgress(String id) =>
      _hydrator.preparePlaybackProgress(id);

  Future<Uri?> openStream(String materialId, {bool hydrate = true}) =>
      _hydrator.openStream(materialId, hydrate: hydrate);

  Future<RemotePlaybackDescriptor?> openPlaybackDescriptor(
    String materialId, {
    bool hydrate = true,
  }) => _hydrator.openPlaybackDescriptor(materialId, hydrate: hydrate);

  Future<bool> isPlaybackCurrent(RemotePlaybackDescriptor descriptor) =>
      _hydrator.isPlaybackCurrent(descriptor);

  Future<RemotePlaybackDescriptor?> refreshPlaybackDescriptor(
    RemotePlaybackDescriptor previous,
  ) => _hydrator.refreshPlaybackDescriptor(previous);

  Future<void> download(
    CloudMaterialMetadata metadata, {
    void Function(int bytesDownloaded, int totalBytes)? onProgress,
    void Function()? onAudioCached,
    void Function(CloudDownloadPhase phase)? onPhaseChanged,
  }) => _hydrator.download(
    metadata,
    onProgress: onProgress,
    onAudioCached: onAudioCached,
    onPhaseChanged: onPhaseChanged,
  );

  Future<List<CloudMaterialMetadata>> refresh({
    void Function()? onCatalog,
    void Function(int done, int total)? onHydration,
    String triggerSource = 'automatic',
    bool allowReconciliation = true,
  }) => _catalogPass.runScope(
    scope: syncV3Coordinator == null
        ? 7
        : _v3Domains(triggerSource)
              .fold(0, (mask, domain) => mask | (1 << domain.index)),
    action: () => FirebaseReadBudget.run(
      triggerSource,
      () => _runCatalogPass(
        onCatalog: onCatalog,
        triggerSource: triggerSource,
      ),
    ),
  );

  Set<SyncV3Domain> _v3Domains(String trigger) {
    if (const {'manual_retrieval', 'feed_visible'}.contains(trigger)) {
      return {SyncV3Domain.platformCatalog, SyncV3Domain.catalog};
    }
    return {
      SyncV3Domain.platformCatalog,
      SyncV3Domain.catalog,
      SyncV3Domain.progress,
      if (!lazyWordBankPull || trigger == 'manual') SyncV3Domain.wordBank,
    };
  }

  /// A visible vocabulary destination pulls only its own V3 domain.
  Future<bool> refreshWordBankOnDemand() async {
    final v3 = syncV3Coordinator;
    if (v3 == null) return false;
    return FirebaseReadBudget.run('word_bank_visible', () async {
      final result = await v3.refresh(domains: {SyncV3Domain.wordBank});
      await _checkConsent();
      return result[SyncV3Domain.wordBank] ?? false;
    });
  }

  Future<List<CloudMaterialMetadata>> _runCatalogPass({
    required void Function()? onCatalog,
    required String triggerSource,
  }) async {
    wordBankChanged = false;
    wordBankV2Issue = null;
    final runId = FirebaseSyncLog.runId ?? const Uuid().v4().substring(0, 8);
    final watch = Stopwatch()..start();
    String? failureCode;
    try {
      final v3 = syncV3Coordinator;
      if (v3 == null) {
        throw const SyncFailure(
          SyncFailureKind.permissionDenied,
          'sync_v3_required',
        );
      }
      final domains = _v3Domains(triggerSource);
      final changes = await v3.refresh(
        domains: domains,
        onCatalogChanged: onCatalog,
      );
      await _checkConsent();
      if (domains.contains(SyncV3Domain.progress)) {
        await drainV3DeferredProgress?.call();
      }
      wordBankChanged = changes[SyncV3Domain.wordBank] ?? false;
      final catalog = await repository.cloudCatalog();
      return library == null ? catalog : await library!.project(catalog);
    } catch (error) {
      failureCode = error is SyncFailure
          ? safeSyncCode(error.code)
          : 'other_sync_error';
      rethrow;
    } finally {
      if (kDebugMode) {
        debugPrint(
          'ELP_SYNC run=$runId trigger=$triggerSource mode=sync_v3_domains '
          'durationMs=${watch.elapsedMilliseconds} failure=${failureCode ?? "none"}',
        );
      }
    }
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

  Future<SyncRunResult> sync({
    bool mediaOnly = false,
    bool retryPermissionDeniedStandaloneSubtitles = false,
    void Function(SyncPhase)? onPhase,
  }) => _orchestrator.sync(
    mediaOnly: mediaOnly,
    retryPermissionDeniedStandaloneSubtitles:
        retryPermissionDeniedStandaloneSubtitles,
    onPhase: onPhase,
  );

  Future<SyncRunResult> syncProgress({
    bool force = false,
    bool periodic = false,
  }) => _orchestrator.syncProgress(force: force, periodic: periodic);

  Future<void> _checkConsent() async {
    if (!await consent.isCloudSyncEnabled(uid)) {
      throw const SyncFailure(
        SyncFailureKind.permissionDenied,
        'consent_required',
      );
    }
  }
}
