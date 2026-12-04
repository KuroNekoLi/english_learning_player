import 'package:flutter/foundation.dart';

import '../data/sync_diagnostics.dart';

import 'package:uuid/uuid.dart';

import '../../../core/firebase/firebase_sync_log.dart';
import '../../../core/sync/sync_contracts.dart';
import '../../../core/sync/sync_delta_event.dart';
import '../../../core/media_cache/remote_playback_descriptor.dart';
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
import '../data/firebase_learning_sync.dart';
import '../data/firebase_standalone_subtitle_sync.dart';
import '../data/sqlite_sync_delta_store.dart';
import 'cloud_material_download_service.dart';
import 'cloud_sync_coordinator.dart';
import 'in_flight_sync_pass.dart';

final class FirebaseSyncRuntime {
  FirebaseSyncRuntime({
    required this.uid,
    String? scopeId,
    this.isReadOnly = false,
    this.library,
    this.wordBank,
    this.diagnostics,
    this.deltaStore,
    this.useIncrementalSync = true,
    this.reconciliationInterval = const Duration(hours: 24),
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
  }) : scopeId = scopeId ?? uid;

  final String uid;
  final String scopeId;
  final bool isReadOnly;
  final FirebaseLibrarySync? library;
  final FirebaseWordBankSync? wordBank;
  final SyncDiagnosticsStore? diagnostics;
  final SqliteSyncDeltaStore? deltaStore;
  final bool useIncrementalSync;
  final Duration reconciliationInterval;
  final Future<bool> Function(DateTime now) hasDueMedia;
  Future<SyncRunResult>? _mediaPass;
  Future<List<CloudMaterialMetadata>>? _catalogPass;
  final _subtitlePasses = <String, Future<void>>{};
  final _learningPasses = <String, Future<bool>>{};
  final _subtitleDownloadObservers = <String, Set<void Function()>>{};
  final _downloadingSubtitleIds = <String>{};
  final _progressPasses = <String, Future<void>>{};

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
          await subtitles.download(
            id,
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
    await _checkConsent();
    return true;
  }

  Future<void> preparePlaybackSubtitles(
    String id, {
    required void Function() onDownload,
  }) async {
    if (await _canPrepare(id)) {
      await _downloadSubtitles(id, onDownload: onDownload);
    }
  }

  Future<void> preparePlaybackLearning(String id) async {
    if (await _canPrepare(id) && !await _downloadLearning(id)) {
      throw const SyncFailure(
        SyncFailureKind.transient,
        'learning_sync_unavailable',
      );
    }
  }

  Future<void> preparePlaybackProgress(String id) async {
    if (await _canPrepare(id)) await _downloadProgress(id);
  }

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

  int _learningPending = 0;
  int _learningInvalid = 0;
  bool _learningUnavailable = false;
  SyncPhase mediaResultPhase = SyncPhase.media;
  String? mediaIssueCode;
  String? _learningErrorCode;

  String? get learningStatus {
    if (_learningUnavailable) {
      return '學習教材同步暫時無法使用（${_learningErrorCode ?? 'unknown_sync_error'}），其他同步不受影響。';
    }
    if (_learningPending + _learningInvalid == 0) return null;
    return '學習教材待驗證 $_learningPending 份、無效 $_learningInvalid 份。';
  }

  Future<bool> _pullLearning(String materialId) async {
    final service = learning;
    if (service == null) return true;
    try {
      final report = await service.download(materialId);
      _learningPending += report.pending;
      _learningInvalid += report.invalid;
      return true;
    } on SyncFailure catch (error) {
      if (error.kind == SyncFailureKind.unauthenticated ||
          error.code == 'consent_required') {
        rethrow;
      }
      // A not-yet-deployed learning rule or temporary transfer error must
      // not prevent existing audio/subtitle/progress synchronization.
      _learningUnavailable = true;
      _learningErrorCode ??= safeSyncCode(error.code);
      return false;
    }
  }

  Future<List<CloudMaterialMetadata>> refresh({
    void Function()? onCatalog,
    void Function(int done, int total)? onHydration,
    String triggerSource = 'automatic',
    bool allowReconciliation = true,
  }) => _catalogPass ??= _runCatalogPass(
    onCatalog: onCatalog,
    onHydration: onHydration,
    triggerSource: triggerSource,
    allowReconciliation: allowReconciliation,
  );

  Future<List<CloudMaterialMetadata>> _runCatalogPass({
    required void Function()? onCatalog,
    required void Function(int done, int total)? onHydration,
    required String triggerSource,
    required bool allowReconciliation,
  }) async {
    final metrics = _SyncRunMetrics(triggerSource);
    try {
      return useIncrementalSync && deltaStore != null
          ? await _refreshIncremental(
              onCatalog,
              onHydration,
              metrics,
              allowReconciliation: allowReconciliation,
            )
          : await _refresh(onCatalog, onHydration, metrics);
    } catch (error) {
      metrics.failureCode = error is SyncFailure
          ? safeSyncCode(error.code)
          : 'other_sync_error';
      rethrow;
    } finally {
      metrics.log();
      _catalogPass = null;
    }
  }

  List<SyncDeltaScope> _deltaScopes() => [
    for (final entityScope in const [
      'materials',
      'subtitles',
      'learning',
      'progress',
      'library',
      'standaloneSubtitles',
      'wordBank',
      'wordContexts',
    ])
      SyncDeltaScope(
        projectId: transport.documents.endpoint.project,
        localUid: scopeId,
        cloudOwnerUid: uid,
        entityScope: entityScope,
      ),
  ];

  List<SyncDeltaScope> _catalogDeltaScopes() => [
    for (final scope in _deltaScopes())
      if (scope.entityScope != 'wordBank' &&
          scope.entityScope != 'wordContexts')
        scope,
  ];

  List<SyncDeltaScope> _wordBankDeltaScopes() => [
    for (final scope in _deltaScopes())
      if (scope.entityScope == 'wordBank' ||
          scope.entityScope == 'wordContexts')
        scope,
  ];

  /// Word bank collections need a full pull only for bootstrap and the
  /// existing low-frequency reconciliation interval. Ordinary catalog polls
  /// consume targeted journal documents instead.
  Future<bool> requiresWordBankFullRefresh() async {
    final store = deltaStore;
    if (!useIncrementalSync || store == null) return true;
    final scopes = _wordBankDeltaScopes();
    for (final scope in scopes) {
      if (!await store.isInitialized(scope)) return true;
    }
    return store.reconciliationDue(
      scopes,
      nowMs: DateTime.now().millisecondsSinceEpoch,
      intervalMs: reconciliationInterval.inMilliseconds,
    );
  }

  /// Commits a successful word bank baseline independently from the catalog
  /// baseline, so a transient word bank failure cannot reset catalog sync.
  Future<void> markWordBankFullRefreshSuccessful() async {
    final store = deltaStore;
    if (!useIncrementalSync || store == null) return;
    final now = DateTime.now().millisecondsSinceEpoch;
    for (final scope in _wordBankDeltaScopes()) {
      if (await store.isInitialized(scope)) {
        await store.markReconciled([scope], reconciledAtMs: now);
      } else {
        await store.initializeScope(
          scope,
          highWater: null,
          initializedAtMs: now,
        );
      }
    }
  }

  Future<List<CloudMaterialMetadata>> _refreshIncremental(
    void Function()? onCatalog,
    void Function(int done, int total)? onHydration,
    _SyncRunMetrics metrics, {
    required bool allowReconciliation,
  }) async {
    final store = deltaStore!;
    await _checkConsent();
    final scopes = _deltaScopes();
    final catalogScopes = _catalogDeltaScopes();
    final uninitialized = <SyncDeltaScope>[];
    for (final scope in catalogScopes) {
      if (!await store.isInitialized(scope)) uninitialized.add(scope);
    }
    if (uninitialized.isNotEmpty) {
      metrics.mode = 'initial_full';
      final catalog = await _refresh(onCatalog, onHydration, metrics);
      if (!_learningUnavailable && allowReconciliation) {
        final now = DateTime.now().millisecondsSinceEpoch;
        for (final scope in uninitialized) {
          await store.initializeScope(
            scope,
            // Start from the beginning of the journal after the full sync.
            // This catches writes concurrent with hydration and delayed
            // triggers without assuming timestamps are strictly unique.
            highWater: null,
            initializedAtMs: now,
          );
        }
      }
      return catalog;
    }

    final nowMs = DateTime.now().millisecondsSinceEpoch;
    if (allowReconciliation &&
        await store.reconciliationDue(
          catalogScopes,
          nowMs: nowMs,
          intervalMs: reconciliationInterval.inMilliseconds,
        )) {
      metrics.mode = 'reconcile';
      final catalog = await _refresh(onCatalog, onHydration, metrics);
      if (!_learningUnavailable) {
        await store.markReconciled(
          catalogScopes,
          reconciledAtMs: DateTime.now().millisecondsSinceEpoch,
        );
      }
      return catalog;
    }

    metrics.mode = 'delta';
    _learningPending = 0;
    _learningInvalid = 0;
    _learningUnavailable = false;
    _learningErrorCode = null;
    var applied = 0;
    var catalogChanged = false;
    final changedMaterials = <CloudMaterialMetadata>[];
    final reportedMaterialIds = <String>{};
    final hydrations =
        <
          String,
          Future<({bool catalogChanged, CloudMaterialMetadata? material})>
        >{};
    onHydration?.call(0, 0);
    for (final scope in scopes) {
      if (!await store.isInitialized(scope)) continue;
      while (true) {
        final cursor = await store.readCursor(scope);
        metrics.cursorBefore ??= cursor?.createdAt;
        metrics.deltaQueryPages++;
        final page = await transport.listChanges(uid, scope, after: cursor);
        if (page.isEmpty) break;
        metrics.journalEvents += page.length;
        await store.stageEvents(scope, page);
        final pending = await store.pendingEvents(scope, limit: 100);
        for (final event in pending) {
          final key = _deltaHydrationKey(event);
          final isNewHydration = !hydrations.containsKey(key);
          final hydrationTimer = Stopwatch()..start();
          final hydration = hydrations.putIfAbsent(
            key,
            () => _applyDeltaEvent(event),
          );
          final result = await hydration;
          if (isNewHydration) {
            metrics.hydrations++;
            if (event.entityScope == 'materials') {
              metrics.materialDocumentReads++;
            }
            metrics.hydrationMs += hydrationTimer.elapsedMilliseconds;
          }
          catalogChanged = catalogChanged || result.catalogChanged;
          if (result.material case final item?
              when reportedMaterialIds.add(item.materialId)) {
            changedMaterials.add(item);
          }
          await store.applyAndAdvance(
            scope,
            event,
            applyLocal: () async {},
            appliedAtMs: DateTime.now().millisecondsSinceEpoch,
          );
          metrics.cursorAcknowledgements++;
          metrics.cursorAfter = event.position.createdAt;
          onHydration?.call(++applied, page.length);
        }
        if (page.length < 100) break;
      }
    }
    if (catalogChanged) onCatalog?.call();
    if (_learningUnavailable) {
      throw SyncFailure(
        SyncFailureKind.transient,
        _learningErrorCode ?? 'learning_sync_unavailable',
      );
    }
    return List.unmodifiable(changedMaterials);
  }

  String _deltaHydrationKey(SyncDeltaEvent event) {
    final id = event.materialId ?? event.entityId.split(':').first;
    return switch (event.entityScope) {
      'materials' ||
      'subtitles' ||
      'learning' ||
      'progress' => '${event.entityScope}:$id',
      'standaloneSubtitles' || 'library' => event.entityScope,
      'wordBank' || 'wordContexts' => '${event.entityScope}:${event.entityId}',
      _ => '${event.entityScope}:${event.entityId}',
    };
  }

  Future<({bool catalogChanged, CloudMaterialMetadata? material})>
  _applyDeltaEvent(SyncDeltaEvent event) async {
    String materialId() => event.materialId ?? event.entityId.split(':').first;

    switch (event.entityScope) {
      case 'materials':
        final remote = await transport.readMaterial(uid, event.entityId);
        if (remote == null) {
          return (
            catalogChanged: await repository.removeCloudMaterialDelta(
              event.entityId,
            ),
            material: null,
          );
        }
        final projected = await library?.project([remote]) ?? [remote];
        if (projected.isEmpty) {
          return (
            catalogChanged: await repository.removeCloudMaterialDelta(
              event.entityId,
            ),
            material: null,
          );
        }
        final item = projected.single;
        return (
          catalogChanged: await repository.upsertCloudMaterialDelta(item),
          material: item,
        );
      case 'subtitles':
        await _downloadSubtitles(materialId());
        break;
      case 'learning':
        if (learning == null) {
          throw const SyncFailure(
            SyncFailureKind.transient,
            'learning_sync_unavailable',
          );
        }
        if (!await _downloadLearning(materialId())) {
          throw SyncFailure(
            SyncFailureKind.transient,
            _learningErrorCode ?? 'learning_sync_unavailable',
          );
        }
        break;
      case 'progress':
        if (progressTransport == null) {
          throw const SyncFailure(
            SyncFailureKind.transient,
            'progress_sync_unavailable',
          );
        }
        await _downloadProgress(materialId());
        break;
      case 'standaloneSubtitles':
        final source = standaloneSubtitles;
        if (source == null) {
          throw const SyncFailure(
            SyncFailureKind.transient,
            'standalone_subtitle_sync_unavailable',
          );
        }
        await source.downloadAll();
        break;
      case 'library':
        final source = library;
        if (source == null) {
          throw const SyncFailure(
            SyncFailureKind.transient,
            'library_sync_unavailable',
          );
        }
        await source.pull();
        break;
      case 'wordBank':
      case 'wordContexts':
        final source = wordBank;
        if (source == null) {
          throw const SyncFailure(
            SyncFailureKind.transient,
            'word_bank_sync_unavailable',
          );
        }
        await source.syncDeltaEvent(
          entityScope: event.entityScope,
          entityId: event.entityId,
        );
        break;
      default:
        throw const SyncFailure(
          SyncFailureKind.invalidData,
          'invalid_sync_delta_scope',
        );
    }
    return (catalogChanged: event.entityScope == 'library', material: null);
  }

  Future<List<CloudMaterialMetadata>> _refresh(
    void Function()? onCatalog,
    void Function(int done, int total)? onHydration,
    _SyncRunMetrics metrics,
  ) async {
    metrics.mode = metrics.mode == 'unknown' ? 'full' : metrics.mode;
    await _checkConsent();
    _learningPending = 0;
    _learningInvalid = 0;
    _learningUnavailable = false;
    _learningErrorCode = null;
    await library?.pull();
    final rawCatalog = await transport.listMaterials(uid);
    final catalog = await library?.project(rawCatalog) ?? rawCatalog;
    await _checkConsent();
    await repository.replaceCloudCatalog(catalog);
    onCatalog?.call();
    onHydration?.call(0, catalog.length);
    var hydrated = 0;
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
              hydrate(() async {
                await _downloadSubtitles(item.materialId);
                await _downloadLearning(item.materialId);
              }),
              hydrate(() => _downloadProgress(item.materialId)),
            ]);
            onHydration?.call(++hydrated, catalog.length);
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
    await _checkConsent();
    final uri = await transport.requestPlaybackUri(uid, item);
    if (hydrate) {
      try {
        // A learner can open a row as soon as the catalog is visible, before the
        // background pass reaches this lesson's subtitles and resume position.
        await Future.wait([
          () async {
            await _downloadSubtitles(materialId);
            await _downloadLearning(materialId);
          }(),
          _downloadProgress(materialId),
        ]);
      } on SyncFailure catch (error) {
        if (error.kind == SyncFailureKind.unauthenticated ||
            error.code == 'consent_required') {
          rethrow;
        }
        // Use the last verified local subtitle and progress data on failure.
      }
    }
    await _checkConsent();
    if (await isMaterialDeleted(materialId)) return null;
    return (item: item, uri: uri);
  }

  RemotePlaybackDescriptor _descriptor(CloudMaterialMetadata item, Uri uri) {
    final raw = uri.queryParameters['X-Goog-Date'];
    final seconds = int.tryParse(uri.queryParameters['X-Goog-Expires'] ?? '');
    final match = RegExp(r'^(\d{4})(\d{2})(\d{2})T(\d{2})(\d{2})(\d{2})Z$')
        .firstMatch(raw ?? '');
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

  /// Local consent and current catalog guard; remote authorization is checked
  /// by the signing callable on open and refresh.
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
    await _downloadSubtitles(metadata.materialId);
    await _downloadLearning(metadata.materialId);
    await _downloadProgress(metadata.materialId);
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
    void Function(SyncPhase)? onPhase,
  }) async {
    if (isReadOnly) return SyncRunResult.idle;
    final status = await (_mediaPass ??= _runMediaPass(
      retryPermissionDeniedStandaloneSubtitles:
          retryPermissionDeniedStandaloneSubtitles,
      onPhase: onPhase,
    ));
    return !mediaOnly && status == SyncRunResult.idle
        ? _syncProgress()
        : status;
  }

  Future<SyncRunResult> _runMediaPass({
    required bool retryPermissionDeniedStandaloneSubtitles,
    void Function(SyncPhase)? onPhase,
  }) async {
    try {
      return await _syncMedia(
        retryPermissionDeniedStandaloneSubtitles:
            retryPermissionDeniedStandaloneSubtitles,
        onPhase: onPhase,
      );
    } finally {
      _mediaPass = null;
    }
  }

  Future<SyncRunResult> _syncMedia({
    required bool retryPermissionDeniedStandaloneSubtitles,
    void Function(SyncPhase)? onPhase,
  }) async {
    mediaResultPhase = SyncPhase.media;
    mediaIssueCode = null;
    void observe(SyncPhase phase) {
      try {
        onPhase?.call(phase);
      } catch (_) {
        /* diagnostics only */
      }
    }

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
      var claimedPhase = SyncPhase.media;
      final status = await coordinator.runOne(
        onClaim: (kind) {
          claimedPhase = switch (kind) {
            SyncOperationKind.material => SyncPhase.audio,
            SyncOperationKind.subtitle => SyncPhase.subtitles,
            SyncOperationKind.standaloneSubtitle =>
              SyncPhase.standaloneSubtitles,
            SyncOperationKind.learning => SyncPhase.learning,
          };
          observe(claimedPhase);
        },
      );
      if (status != SyncRunResult.uploaded) {
        mediaResultPhase = claimedPhase;
        mediaResult = status;
        break;
      }
    }
    if (mediaResult == SyncRunResult.waitingForAuthentication ||
        mediaResult == SyncRunResult.waitingForConsent) {
      return mediaResult;
    }
    try {
      observe(SyncPhase.library);
      final sent = await library?.push() ?? false;
      if (sent && mediaResult == SyncRunResult.idle) {
        mediaResultPhase = SyncPhase.library;
        return SyncRunResult.uploaded;
      }
    } on SyncFailure catch (error) {
      if (error.code == 'consent_required') {
        return SyncRunResult.waitingForConsent;
      }
      if (error.kind == SyncFailureKind.permissionDenied) {
        mediaIssueCode = safeSyncCode(error.code);
        mediaResultPhase = SyncPhase.library;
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
    var committed = false;
    for (var i = 0; i < 20; i++) {
      switch (await runner.runOne()) {
        case ProgressSyncRunResult.committed:
          committed = true;
          continue;
        case ProgressSyncRunResult.idle:
          return committed ? SyncRunResult.uploaded : SyncRunResult.idle;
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

final class _SyncRunMetrics {
  _SyncRunMetrics(String triggerSource)
    : runId = FirebaseSyncLog.runId ?? const Uuid().v4().substring(0, 8),
      triggerSource = FirebaseSyncLog.runId != null
          ? FirebaseSyncLog.trigger
          : const {
              'automatic',
              'manual',
              'resume',
              'network_restored',
              'startup',
            }.contains(triggerSource)
          ? triggerSource
          : 'other';

  final String runId;
  final String triggerSource;
  final Stopwatch _duration = Stopwatch()..start();
  String mode = 'unknown';
  String? cursorBefore;
  String? cursorAfter;
  int deltaQueryPages = 0;
  int materialDocumentReads = 0;
  int journalEvents = 0;
  int hydrations = 0;
  int hydrationMs = 0;
  int cursorAcknowledgements = 0;
  String? failureCode;

  void log() {
    if (!kDebugMode) return;
    _duration.stop();
    // Log only aggregate counts and a cursor timestamp. Never include account,
    // material, Firestore document path, payload or signed URL values.
    debugPrint(
      'ELP_SYNC run=$runId trigger=$triggerSource mode=$mode '
      'cursorBefore=${cursorBefore ?? "empty"} '
      'cursorAfter=${cursorAfter ?? cursorBefore ?? "empty"} '
      'deltaQueryPages=$deltaQueryPages journalEvents=$journalEvents '
      'materialDocReads=$materialDocumentReads '
      'hydrations=$hydrations hydrationMs=$hydrationMs '
      'cursorAcks=$cursorAcknowledgements '
      'durationMs=${_duration.elapsedMilliseconds} '
      'failure=${failureCode ?? "none"}',
    );
  }
}
