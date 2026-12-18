import 'package:flutter/foundation.dart';
import 'package:crypto/crypto.dart';

import '../data/sync_diagnostics.dart';

import 'package:uuid/uuid.dart';

import '../../../core/firebase/firebase_sync_log.dart';
import '../../../core/firebase/firebase_read_budget.dart';
import '../../../core/sync/sync_contracts.dart';
import '../../../core/sync/sync_delta_event.dart';
import '../../../core/media_cache/remote_playback_descriptor.dart';
import '../../../core/sync/progress_policy.dart';
import '../../../core/sync/progress_sync_policy.dart';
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
import '../data/sqlite_sync_v2_store.dart';
import '../data/firebase_sync_v2_catalog_transport.dart';
import '../data/firebase_progress_snapshot_transport.dart';
import '../domain/account_snapshot.dart';
import '../domain/sync_state.dart';
import '../domain/sync_v3.dart';
import 'sync_v3_coordinator.dart';
import '../domain/sync_v2_catalog_event.dart';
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
    this.accountSnapshotTransport,
    this.syncStateTransport,
    this.syncV2Store,
    this.syncV3Coordinator,
    this.lazyWordBankPull = false,
    this.drainV3DeferredProgress,
    this.syncV2CatalogTransport,
    this.progressSnapshotTransport,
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
    DateTime Function()? clock,
  }) : scopeId = scopeId ?? uid,
       _clock = clock ?? DateTime.now;

  final String uid;
  final String scopeId;
  final bool isReadOnly;
  final FirebaseLibrarySync? library;
  final FirebaseWordBankSync? wordBank;
  final SyncDiagnosticsStore? diagnostics;
  final SqliteSyncDeltaStore? deltaStore;
  final AccountSnapshotTransport? accountSnapshotTransport;
  final SyncStateTransport? syncStateTransport;
  final SqliteSyncV2Store? syncV2Store;
  final SyncV3Coordinator? syncV3Coordinator;
  final bool lazyWordBankPull;
  final Future<void> Function()? drainV3DeferredProgress;
  final FirebaseSyncV2CatalogTransport? syncV2CatalogTransport;
  final FirebaseProgressSnapshotTransport? progressSnapshotTransport;
  final bool useIncrementalSync;
  final Duration reconciliationInterval;
  final DateTime Function() _clock;
  final Future<bool> Function(DateTime now) hasDueMedia;
  Future<SyncRunResult>? _mediaPass;
  final _catalogPass = ScopedSyncPass<List<CloudMaterialMetadata>>();
  bool wordBankChanged = false;
  String? wordBankV2Issue;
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
    await _checkConsent();
    return true;
  }

  /// Local catalog manifests are the revision authority for playback
  /// hydration. Missing or unverified evidence falls back to the cloud.
  Future<bool> _hasVerifiedPlaybackSidecar(String id, String scope) async {
    final before = await _catalogCursorFor(id);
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
      // Obsolete downloaded selections must still enter reconciliation.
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
    final after = await _catalogCursorFor(id);
    return after == before && await _canPrepare(id);
  }

  Future<SyncV3Cursor?> _catalogCursorFor(String id) async {
    if (syncV3Coordinator case final v3?) {
      final item = await repository.readCloudMaterial(id);
      return v3.store.read(
        item?.isPlatform == true
            ? SyncV3Domain.platformCatalog
            : SyncV3Domain.catalog,
      );
    }
    final v2 = await syncV2Store?.read();
    return v2 == null
        ? null
        : (generation: v2.epoch, revision: v2.catalogRevision);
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
  DateTime? _lastProgressRemoteSyncAt;
  Future<SyncRunResult>? _progressSyncPass;
  bool _forceProgressSyncQueued = false;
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
  }) => _catalogPass.runScope(
    scope: syncV3Coordinator == null
        ? 7
        : _v3Domains(triggerSource)
              .fold(0, (mask, domain) => mask | (1 << domain.index)),
    action: () => FirebaseReadBudget.run(
      triggerSource,
      () => _runCatalogPass(
        onCatalog: onCatalog,
        onHydration: onHydration,
        triggerSource: triggerSource,
        allowReconciliation: allowReconciliation,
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
    required void Function(int done, int total)? onHydration,
    required String triggerSource,
    required bool allowReconciliation,
  }) async {
    wordBankChanged = false;
    wordBankV2Issue = null;
    final metrics = _SyncRunMetrics(triggerSource);
    try {
      if (syncV3Coordinator case final v3?) {
        metrics.mode = 'sync_v3_domains';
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
        return await _readProjectedV2Catalog();
      }
      return accountSnapshotTransport != null &&
              syncStateTransport != null &&
              syncV2Store != null
          ? await _refreshSnapshotV2(onCatalog, metrics)
          : useIncrementalSync && deltaStore != null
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
      metrics.failureType = error.runtimeType.toString();
      rethrow;
    } finally {
      metrics.log();
    }
  }

  Future<List<CloudMaterialMetadata>> _refreshSnapshotV2(
    void Function()? onCatalog,
    _SyncRunMetrics metrics,
  ) async {
    await _checkConsent();
    var local = await syncV2Store!.read();
    if (local == null) {
      metrics.mode = 'initial_full_snapshot';
      metrics.snapshotFetches = 1;
      final snapshot = await accountSnapshotTransport!.fetch(uid);
      await _checkConsent();
      await repository.applyAccountSnapshot(
        projectId: transport.documents.endpoint.project,
        snapshot: snapshot,
        initializedAtMs: DateTime.now().millisecondsSinceEpoch,
      );
      metrics.catalogSnapshotRead = true;
      metrics.cursorAfter = '${snapshot.epoch}:${snapshot.highWater}';
      await _initializeProgressSnapshot(snapshot.epoch, metrics);
      final catalog = await _readProjectedV2Catalog();
      onCatalog?.call();
      return catalog;
    }

    metrics.mode = 'sync_state';
    metrics.syncStateGets = 1;
    final remote = await syncStateTransport!.fetch(uid);
    await _checkConsent();
    if (!remote.catalogReady) {
      throw const SyncFailure(
        SyncFailureKind.transient,
        'account_snapshot_not_ready',
      );
    }
    if (remote.epoch == local.epoch &&
        remote.progressRevision != local.progressRevision) {
      await _refreshProgressSnapshot(remote, metrics);
      local = (await syncV2Store!.read())!;
    }
    if (remote.epoch == local.epoch) {
      await _refreshWordBankV2(remote);
      local = (await syncV2Store!.read())!;
    }
    if (syncV2Store!.matches(local, remote)) {
      metrics.mode = 'sync_state_idle';
      metrics.cursorBefore = '${local.epoch}:${local.catalogRevision}';
      metrics.cursorAfter = metrics.cursorBefore;
      return _readProjectedV2Catalog();
    }
    Future<List<CloudMaterialMetadata>> recoverSnapshot(String mode) async {
      metrics.mode = mode;
      metrics.snapshotFetches++;
      final snapshot = await accountSnapshotTransport!.fetch(uid);
      await _checkConsent();
      if (snapshot.epoch != remote.epoch ||
          snapshot.highWater < remote.catalogRevision) {
        throw const SyncFailure(
          SyncFailureKind.transient,
          'sync_v2_snapshot_stale',
        );
      }
      await repository.applyAccountSnapshot(
        projectId: transport.documents.endpoint.project,
        snapshot: snapshot,
        initializedAtMs: DateTime.now().millisecondsSinceEpoch,
      );
      metrics.catalogSnapshotRead = true;
      metrics.cursorAfter = '${snapshot.epoch}:${snapshot.highWater}';
      await _initializeProgressSnapshot(snapshot.epoch, metrics);
      final catalog = await _readProjectedV2Catalog();
      onCatalog?.call();
      return catalog;
    }

    if (remote.epoch != local.epoch) {
      return recoverSnapshot('snapshot_epoch_reset');
    }
    if (remote.catalogRevision < local.catalogRevision) {
      metrics.failureCode = 'sync_v2_scope_reset_or_delta_unavailable';
      throw const SyncFailure(
        SyncFailureKind.transient,
        'sync_v2_scope_reset_or_delta_unavailable',
      );
    }
    if (remote.catalogRevision == local.catalogRevision) {
      metrics.mode = 'sync_state_idle';
      metrics.cursorBefore = '${local.epoch}:${local.catalogRevision}';
      metrics.cursorAfter = metrics.cursorBefore;
      return _readProjectedV2Catalog();
    }

    // A validated snapshot is cheaper than replaying hundreds of events.
    // Never advance the cursor without importing the authoritative snapshot.
    if (remote.catalogRevision - local.catalogRevision > 500) {
      return recoverSnapshot('snapshot_read_budget');
    }
    metrics.mode = 'delta_payload';
    metrics.cursorBefore = '${local.epoch}:${local.catalogRevision}';
    var revision = local.catalogRevision;
    final changed = <CloudMaterialMetadata>[];
    while (revision < remote.catalogRevision) {
      metrics.deltaQueryPages++;
      final List<SyncV2CatalogEvent> events;
      try {
        events = await syncV2CatalogTransport!.listAfter(
          uid,
          revision: revision,
          throughRevision: remote.catalogRevision,
        );
      } on SyncFailure catch (error) {
        if (error.code == 'invalid_sync_v2_catalog_event') {
          return recoverSnapshot('snapshot_invalid_event_recovery');
        }
        if (error.code != 'sync_v2_sequence_gap') rethrow;
        return recoverSnapshot('snapshot_sequence_recovery');
      }
      if (events.isEmpty) {
        return recoverSnapshot('snapshot_sequence_recovery');
      }
      for (final event in events) {
        if (event.sequence > remote.catalogRevision) break;
        if (event.epoch != remote.epoch || event.sequence != revision + 1) {
          return recoverSnapshot('snapshot_sequence_recovery');
        }
        try {
          final material = await repository.applySyncV2CatalogEvent(
            projectId: transport.documents.endpoint.project,
            event: event,
            nowMs: DateTime.now().millisecondsSinceEpoch,
          );
          if (material != null) changed.add(material);
        } on SyncFailure catch (error) {
          // Do not skip an invalid event or acknowledge its cursor. Recover
          // once from the independently validated authoritative snapshot.
          if (error.kind != SyncFailureKind.invalidData) rethrow;
          return recoverSnapshot('snapshot_invalid_payload_recovery');
        }
        revision = event.sequence;
        metrics.journalEvents++;
        metrics.cursorAcknowledgements++;
        metrics.cursorAfter = '${event.epoch}:${event.sequence}';
      }
      if (events.length < 500 && revision < remote.catalogRevision) {
        return recoverSnapshot('snapshot_sequence_recovery');
      }
    }
    if (revision != remote.catalogRevision) {
      throw const SyncFailure(
        SyncFailureKind.transient,
        'sync_v2_state_moved_during_delta',
      );
    }
    onCatalog?.call();
    return List.unmodifiable(changed);
  }

  Future<void> _initializeProgressSnapshot(
    int epoch,
    _SyncRunMetrics metrics,
  ) async {
    try {
      await _checkConsent();
      metrics.syncStateGets++;
      final remote = await syncStateTransport!.fetch(uid);
      await _checkConsent();
      if (remote.epoch != epoch) return;
      await _refreshWordBankV2(remote);
      if (remote.progressReady) await _refreshProgressSnapshot(remote, metrics);
    } on Object catch (error) {
      if (error is SyncFailure &&
          (error.code == 'consent_required' ||
              error.kind == SyncFailureKind.unauthenticated)) {
        rethrow;
      }
      metrics.progressFailureCode = error is SyncFailure
          ? safeSyncCode(error.code)
          : 'progress_initialization_deferred';
      FirebaseSyncLog.progressEvent(
        'progress_pull',
        reason: 'initialization_deferred',
      );
    }
  }

  Future<void> _refreshWordBankV2(SyncState remote) async {
    final source = wordBank;
    final journal = syncV2CatalogTransport;
    final store = deltaStore;
    if (source == null || journal == null || store == null) return;
    final marker = SyncDeltaScope(
      projectId: transport.documents.endpoint.project,
      localUid: scopeId,
      cloudOwnerUid: uid,
      entityScope: 'wordBankV2Baseline',
      protocolVersion: 2,
    );
    try {
      if (!remote.wordBankReady) {
        // Backend activation is explicit: never acknowledge a baseline before
        // the snapshot and projector are published together.
        wordBankV2Issue = 'word_bank_v2_not_ready';
        return;
      }
      final local = await syncV2Store!.read();
      if (local == null || local.epoch != remote.epoch) return;
      var revision = local.wordBankRevision;
      if (!await store.isInitialized(marker) ||
          revision > remote.wordBankRevision) {
        revision = await _bootstrapWordBankV2(source, remote);
        await store.initializeScope(
          marker,
          highWater: null,
          initializedAtMs: _clock().millisecondsSinceEpoch,
        );
      }
      // Word-bank snapshots may be older than the journal. Bound work per
      // pass and resume from the durable cursor, rather than dropping events.
      var remainingPages = 4;
      while (revision < remote.wordBankRevision && remainingPages-- > 0) {
        final List<SyncV2CatalogEvent> page;
        try {
          page = await journal.listAfter(
            uid,
            revision: revision,
            throughRevision: remote.wordBankRevision,
            wordBank: true,
            limit: 25,
          );
        } on SyncFailure catch (error) {
          if (error.code != 'sync_v2_sequence_gap') rethrow;
          await _bootstrapWordBankV2(source, remote, requireCurrent: true);
          return;
        }
        if (page.isEmpty) {
          await _bootstrapWordBankV2(source, remote, requireCurrent: true);
          return;
        }
        for (final event in page) {
          if (event.sequence > remote.wordBankRevision) return;
          await _checkConsent();
          wordBankChanged =
              await source.applyV2Change(
                entityScope: event.scope,
                entityId: event.entityId,
                operation: event.operation,
                record: event.payload['record'],
              ) ||
              wordBankChanged;
          await _checkConsent();
          await syncV2Store!.recordWordBankRevision(
            epoch: remote.epoch,
            revision: event.sequence,
          );
          revision = event.sequence;
        }
      }
    } catch (error) {
      if (error is SyncFailure &&
          (error.code == 'consent_required' ||
              error.kind == SyncFailureKind.unauthenticated)) {
        rethrow;
      }
      wordBankV2Issue = error is SyncFailure
          ? safeSyncCode(error.code)
          : 'word_bank_v2_refresh_failed';
    }
  }

  Future<int> _bootstrapWordBankV2(
    FirebaseWordBankSync source,
    SyncState remote, {
    bool requireCurrent = false,
  }) async {
    final baseline = await source.bootstrapV2(
      targetRevision: remote.wordBankRevision,
      requireCurrent: requireCurrent,
    );
    wordBankChanged = baseline.changed || wordBankChanged;
    await _checkConsent();
    await syncV2Store!.recordWordBankRevision(
      epoch: remote.epoch,
      revision: baseline.revision,
    );
    return baseline.revision;
  }

  Future<void> _refreshProgressSnapshot(
    SyncState remote,
    _SyncRunMetrics metrics,
  ) async {
    final transport = progressSnapshotTransport;
    if (!remote.progressReady ||
        transport == null ||
        progress is! SparseProgressSnapshotImporter) {
      return;
    }
    try {
      final local = await syncV2Store!.read();
      if (local == null ||
          local.epoch != remote.epoch ||
          local.progressRevision == remote.progressRevision) {
        return;
      }
      final importer = progress as SparseProgressSnapshotImporter;
      metrics.progressSnapshotFetches++;
      final snapshot = await transport.fetch(uid);
      FirebaseSyncLog.progressEvent(
        'progress_pull',
        reason: 'sparse_snapshot',
        count: snapshot.entries.length,
        revision: snapshot.revision,
      );
      await _checkConsent();
      if (snapshot.epoch != remote.epoch ||
          snapshot.revision != remote.progressRevision) {
        throw const SyncFailure(
          SyncFailureKind.transient,
          'progress_snapshot_state_mismatch',
        );
      }
      await importer.applySparseProgressSnapshot(
        projectId: transport.documents.endpoint.project,
        epoch: remote.epoch,
        snapshot: snapshot,
        nowMs: _clock().millisecondsSinceEpoch,
      );
    } on Object catch (error) {
      if (error is SyncFailure &&
          (error.code == 'consent_required' ||
              error.kind == SyncFailureKind.unauthenticated)) {
        rethrow;
      }
      metrics.progressFailureCode = error is SyncFailure
          ? safeSyncCode(error.code)
          : 'progress_snapshot_refresh_failed';
      FirebaseSyncLog.progressEvent(
        'progress_pull',
        reason: 'refresh_deferred',
      );
    }
  }

  Future<List<CloudMaterialMetadata>> _readProjectedV2Catalog() async {
    final catalog = await repository.cloudCatalog();
    return library?.project(catalog) ?? catalog;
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
    if (syncV3Coordinator != null) {
      return false;
    }
    // V2 bootstraps and consumes the word bank independently using Sync State.
    if (syncV2Store != null &&
        syncStateTransport != null &&
        syncV2CatalogTransport != null &&
        deltaStore != null) {
      return false;
    }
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

  Future<Map<String, SyncDeltaPosition?>> captureWordBankHighWater() async {
    if (!useIncrementalSync || deltaStore == null) return const {};
    final positions = <String, SyncDeltaPosition?>{};
    for (final scope in _wordBankDeltaScopes()) {
      positions[scope.entityScope] = await transport.latestChangePosition(
        uid,
        scope,
      );
    }
    return positions;
  }

  /// Commits a successful word bank baseline independently from the catalog
  /// baseline, so a transient word bank failure cannot reset catalog sync.
  Future<void> markWordBankFullRefreshSuccessful({
    required Map<String, SyncDeltaPosition?> highWater,
  }) async {
    final store = deltaStore;
    if (!useIncrementalSync || store == null) return;
    final now = DateTime.now().millisecondsSinceEpoch;
    for (final scope in _wordBankDeltaScopes()) {
      if (await store.isInitialized(scope)) {
        await store.markReconciled([scope], reconciledAtMs: now);
      } else {
        await store.initializeScope(
          scope,
          highWater: highWater[scope.entityScope],
          initializedAtMs: now,
        );
      }
    }
  }

  Future<void> markWordBankFullRefreshFailed({
    required Map<String, SyncDeltaPosition?> highWater,
  }) async {
    final store = deltaStore;
    if (!useIncrementalSync || store == null) return;
    final scopes = _wordBankDeltaScopes();
    final now = DateTime.now().millisecondsSinceEpoch;
    for (final scope in scopes) {
      if (!await store.isInitialized(scope)) {
        await store.initializeScope(
          scope,
          highWater: highWater[scope.entityScope],
          initializedAtMs: now,
        );
      }
    }
    await _deferReconciliation(scopes, now);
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
      final highWater = <String, SyncDeltaPosition?>{};
      for (final scope in uninitialized) {
        highWater[scope.entityScope] = await transport.latestChangePosition(
          uid,
          scope,
        );
      }
      try {
        final catalog = await _refresh(onCatalog, onHydration, metrics);
        if (allowReconciliation) {
          final now = DateTime.now().millisecondsSinceEpoch;
          for (final scope in uninitialized) {
            await store.initializeScope(
              scope,
              highWater: highWater[scope.entityScope],
              initializedAtMs: now,
            );
          }
        }
        return catalog;
      } catch (_) {
        // Once the catalog snapshot is safely stored, do not repeat the
        // hundreds-of-items baseline on every adaptive poll just because one
        // child (subtitle, learning or progress) failed. Start delta after the
        // pre-snapshot high-water and retry reconciliation after a bounded
        // delay; subsequent journal changes remain immediate.
        if (allowReconciliation && metrics.catalogSnapshotRead) {
          final now = DateTime.now().millisecondsSinceEpoch;
          for (final scope in uninitialized) {
            await store.initializeScope(
              scope,
              highWater: highWater[scope.entityScope],
              initializedAtMs: now,
            );
          }
          await _deferReconciliation(catalogScopes, now);
        }
        rethrow;
      }
    }

    final nowMs = DateTime.now().millisecondsSinceEpoch;
    if (allowReconciliation &&
        await store.reconciliationDue(
          catalogScopes,
          nowMs: nowMs,
          intervalMs: reconciliationInterval.inMilliseconds,
        )) {
      metrics.mode = 'reconcile';
      try {
        final catalog = await _refresh(onCatalog, onHydration, metrics);
        await store.markReconciled(
          catalogScopes,
          reconciledAtMs: DateTime.now().millisecondsSinceEpoch,
        );
        return catalog;
      } catch (_) {
        if (metrics.catalogSnapshotRead) {
          await _deferReconciliation(
            catalogScopes,
            DateTime.now().millisecondsSinceEpoch,
          );
        }
        rethrow;
      }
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

  Future<void> _deferReconciliation(
    List<SyncDeltaScope> scopes,
    int nowMs,
  ) => deltaStore!.markReconciled(
    scopes,
    // Preserve retries for transient child hydration failures without making
    // a 24-hour full scan recur every 2–15 minute catalog poll.
    reconciledAtMs:
        nowMs -
        reconciliationInterval.inMilliseconds +
        const Duration(hours: 1).inMilliseconds,
  );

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
    metrics.catalogSnapshotRead = true;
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
    // A pending or invalid learning payload is not a completed offline download.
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
    FirebaseSyncLog.progressEvent(
      'progress_pull',
      reason: 'material_open',
      count: progressSnapshot == null ? 0 : 1,
      revision: progressSnapshot?.revision,
    );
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
        nowMs: _clock().millisecondsSinceEpoch,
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
        ? syncProgress(force: true)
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
    if (retryPermissionDeniedStandaloneSubtitles) {
      await coordinator.retryPermissionDeniedStandaloneSubtitles();
    }
    // Avoid a Firestore collection read on an idle media pass. When work is
    // due, verify access before uploading any audio to Storage; a project
    // configured for sign-in and Storage may still lack the Firestore database.
    if (!await hasDueMedia(_clock())) return SyncRunResult.idle;
    await transport.documents.checkCollectionAccess(uid, [
      'users',
      uid,
      'materials',
    ]);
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
  Future<SyncRunResult> syncProgress({
    bool force = false,
    bool periodic = false,
  }) {
    if (isReadOnly) return Future.value(SyncRunResult.idle);
    final active = _progressSyncPass;
    if (active != null) {
      if (force) _forceProgressSyncQueued = true;
      return active;
    }
    final pass = _runProgressSyncSeries(force: force, periodic: periodic);
    _progressSyncPass = pass.whenComplete(() {
      _progressSyncPass = null;
    });
    return _progressSyncPass!;
  }

  Future<SyncRunResult> _runProgressSyncSeries({
    required bool force,
    required bool periodic,
  }) async {
    var result = await _runProgressSync(force: force, periodic: periodic);
    while (_forceProgressSyncQueued) {
      _forceProgressSyncQueued = false;
      result = await _runProgressSync(force: true, periodic: false);
    }
    return result;
  }

  Future<SyncRunResult> _runProgressSync({
    required bool force,
    required bool periodic,
  }) async {
    final runner = progressCoordinator;
    if (runner == null) return SyncRunResult.idle;
    final now = _clock().toUtc();
    final last = _lastProgressRemoteSyncAt;
    if (periodic && last == null) {
      _lastProgressRemoteSyncAt = now;
      return SyncRunResult.idle;
    }
    if (!force && !ProgressSyncPolicy.cloudCheckpointDue(last, now)) {
      return SyncRunResult.idle;
    }
    var committed = false;
    for (var i = 0; i < 20; i++) {
      switch (await runner.runOne()) {
        case ProgressSyncRunResult.committed:
          committed = true;
          continue;
        case ProgressSyncRunResult.idle:
          if (committed) _lastProgressRemoteSyncAt = _clock().toUtc();
          return committed ? SyncRunResult.uploaded : SyncRunResult.idle;
        case ProgressSyncRunResult.waitingForConsent:
          return SyncRunResult.waitingForConsent;
        case ProgressSyncRunResult.waitingForAuthentication:
          return SyncRunResult.waitingForAuthentication;
        case ProgressSyncRunResult.retryScheduled:
          _lastProgressRemoteSyncAt = _clock().toUtc();
          return SyncRunResult.retryScheduled;
        case ProgressSyncRunResult.needsAttention:
          _lastProgressRemoteSyncAt = _clock().toUtc();
          return SyncRunResult.needsAttention;
      }
    }
    if (committed) _lastProgressRemoteSyncAt = _clock().toUtc();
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
  String? failureType;
  String? progressFailureCode;
  bool catalogSnapshotRead = false;
  int snapshotFetches = 0;
  int syncStateGets = 0;
  int progressSnapshotFetches = 0;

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
      'snapshotFetches=$snapshotFetches syncStateGets=$syncStateGets '
      'progressSnapshotFetches=$progressSnapshotFetches '
      'durationMs=${_duration.elapsedMilliseconds} '
      'failure=${failureCode ?? "none"} '
      'progressFailure=${progressFailureCode ?? "none"} '
      'failureType=${failureType ?? "none"}',
    );
  }
}
