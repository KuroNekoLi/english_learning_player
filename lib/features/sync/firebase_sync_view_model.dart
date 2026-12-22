import 'dart:math';

import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/analytics/analytics_service.dart';
import '../../core/db/account_database_providers.dart';
import '../../core/firebase/firebase_sync_log.dart';
import '../../core/firebase/firebase_read_budget.dart';
import '../../core/sync/sync_contracts.dart';
import '../dictionary/dictionary_dependencies.dart';
import '../library/library_view_model.dart';
import '../library/library_folder_view_model.dart';
import '../progress/domain/progress_models.dart';
import '../player/playback_history_provider.dart';
import '../player/recent_playback_provider.dart';
import 'firebase_sync_dependencies.dart';
import 'data/sync_diagnostics.dart';
import 'services/cloud_sync_coordinator.dart';
import 'sync_preference.dart';

final firebaseSyncViewModelProvider =
    NotifierProvider<FirebaseSyncViewModel, FirebaseSyncViewState>(
      FirebaseSyncViewModel.new,
    );

/// Callback invoked only on a visible word-bank destination.
final wordBankEntryRefreshProvider = Provider<Future<void> Function()>(
  (ref) =>
      () => ref
          .read(firebaseSyncViewModelProvider.notifier)
          .refreshWordBankOnDemand(),
);

final class FirebaseSyncViewState {
  const FirebaseSyncViewState({
    this.busy = false,
    this.syncing = false,
    this.status,
    this.phase,
    this.queue,
    this.diagnosticsUnavailable = false,
    this.diagnosticIssue,
    this.hydrated = 0,
    this.catalogTotal = 0,
    this.materials = const [],
    this.conflicts = const {},
    this.downloadProgress = const {},
    this.catalogVerifiedAt,
    this.catalogRefreshIssue,
  });

  final bool busy;
  final bool syncing;
  final String? status;
  final SyncPhase? phase;
  final SyncQueueSnapshot? queue;
  final bool diagnosticsUnavailable;
  final String? diagnosticIssue;
  final int hydrated;
  final int catalogTotal;
  final List<CloudMaterialMetadata> materials;
  final Map<String, List<ProgressCandidate>> conflicts;
  final Map<String, CloudDownloadProgress> downloadProgress;
  final DateTime? catalogVerifiedAt;
  final String? catalogRefreshIssue;

  bool get isDownloading => downloadProgress.values.any(
    (progress) =>
        progress.phase == CloudDownloadPhase.audio ||
        progress.phase == CloudDownloadPhase.subtitles,
  );

  FirebaseSyncViewState copyWith({
    bool? busy,
    bool? syncing,
    String? status,
    bool clearStatus = false,
    SyncPhase? phase,
    bool clearPhase = false,
    SyncQueueSnapshot? queue,
    bool clearQueue = false,
    bool? diagnosticsUnavailable,
    String? diagnosticIssue,
    bool clearDiagnosticIssue = false,
    int? hydrated,
    int? catalogTotal,
    List<CloudMaterialMetadata>? materials,
    Map<String, List<ProgressCandidate>>? conflicts,
    Map<String, CloudDownloadProgress>? downloadProgress,
    DateTime? catalogVerifiedAt,
    String? catalogRefreshIssue,
    bool clearCatalogRefreshIssue = false,
  }) => FirebaseSyncViewState(
    busy: busy ?? this.busy,
    syncing: syncing ?? this.syncing,
    status: clearStatus ? null : status ?? this.status,
    phase: clearPhase ? null : phase ?? this.phase,
    queue: clearQueue ? null : queue ?? this.queue,
    diagnosticsUnavailable:
        diagnosticsUnavailable ?? this.diagnosticsUnavailable,
    diagnosticIssue: clearDiagnosticIssue
        ? null
        : diagnosticIssue ?? this.diagnosticIssue,
    hydrated: hydrated ?? this.hydrated,
    catalogTotal: catalogTotal ?? this.catalogTotal,
    materials: materials ?? this.materials,
    conflicts: conflicts ?? this.conflicts,
    downloadProgress: downloadProgress ?? this.downloadProgress,
    catalogVerifiedAt: catalogVerifiedAt ?? this.catalogVerifiedAt,
    catalogRefreshIssue: clearCatalogRefreshIssue
        ? null
        : catalogRefreshIssue ?? this.catalogRefreshIssue,
  );
}

final class FirebaseSyncViewModel extends Notifier<FirebaseSyncViewState> {
  @override
  FirebaseSyncViewState build() {
    ref.watch(accountScopeProvider);
    _retryAfter = null;
    _readCircuit.resetForAccount();
    _automaticRetryCount = 0;
    _lastFeedCatalogAttempt = null;
    _activePass = null;
    return const FirebaseSyncViewState();
  }

  DateTime? _retryAfter;
  DateTime? _lastFeedCatalogAttempt;
  final _readCircuit = FirebaseReadCircuit();
  int _automaticRetryCount = 0;
  final Random _retryJitter = Random.secure();
  Object? _activePass;
  final Set<String> _activeDownloads = {};

  bool get canResetLocalData =>
      !state.busy &&
      !state.isDownloading &&
      _activePass == null &&
      _activeDownloads.isEmpty;

  void notifyNetworkAvailable() {
    _retryAfter = null;
    _automaticRetryCount = 0;
  }

  bool _currentPass(String owner, Object pass) =>
      ref.mounted &&
      identical(_activePass, pass) &&
      ref.read(accountScopeProvider).ownerId == owner;

  void _phase(String owner, Object pass, SyncPhase phase) {
    if (_currentPass(owner, pass)) {
      state = state.copyWith(phase: phase);
    }
  }

  Future<void> _observeQueue(
    FirebaseSyncRuntime runtime,
    String owner,
    Object pass,
  ) async {
    final diagnostics = runtime.diagnostics;
    if (diagnostics == null || !_currentPass(owner, pass)) return;
    try {
      if (!await _canPresent(runtime)) return;
      final snapshot = await diagnostics.read(DateTime.now());
      if (_currentPass(owner, pass) &&
          await _canPresent(runtime) &&
          _currentPass(owner, pass)) {
        state = state.copyWith(queue: snapshot, diagnosticsUnavailable: false);
      }
    } catch (_) {
      if (_currentPass(owner, pass)) {
        state = state.copyWith(clearQueue: true, diagnosticsUnavailable: true);
      }
    }
  }

  void _recordIssue(String owner, Object pass, Object error) {
    if (!_currentPass(owner, pass)) return;
    FirebaseSyncLog.markFailure();
    final code = error is SyncFailure
        ? safeSyncCode(error.code)
        : 'unknown_sync_error';
    state = state.copyWith(
      diagnosticIssue: '${state.phase?.label ?? '同步'}：$code',
    );
  }

  Future<void> _finishPass(
    FirebaseSyncRuntime? runtime,
    String owner,
    Object pass,
  ) async {
    if (runtime != null) await _observeQueue(runtime, owner, pass);
    if (!_currentPass(owner, pass)) return;
    _activePass = null;
    state = state.copyWith(
      syncing: false,
      clearPhase: true,
      hydrated: 0,
      catalogTotal: 0,
    );
  }

  Future<void> syncAutomatically({
    required bool refreshCatalog,
    String triggerSource = 'automatic',
  }) => FirebaseReadBudget.run(
    triggerSource,
    () => FirebaseSyncLog.run(
      triggerSource,
      () => _syncAutomatically(
        refreshCatalog: refreshCatalog,
        triggerSource: triggerSource,
      ),
    ),
  );

  Future<void> _syncAutomatically({
    required bool refreshCatalog,
    required String triggerSource,
  }) async {
    if (ref.read(localResetGateProvider) ||
        state.busy ||
        _activePass != null ||
        (_retryAfter?.isAfter(DateTime.now()) ?? false) ||
        _readCircuit.isOpen(DateTime.now())) {
      return;
    }
    final owner = ref.read(accountScopeProvider).ownerId;
    final pass = _activePass = Object();
    FirebaseSyncRuntime? runtime;
    _phase(owner, pass, SyncPhase.preflight);
    try {
      final current = runtime = await _runtime();
      if (!await _canPresent(current) || !_currentPass(owner, pass)) return;
      if (state.queue == null) await _observeQueue(current, owner, pass);
      if (!_currentPass(owner, pass)) return;
      // Quiet background polls need not block the account screen. The actual
      // stage is still visible in the diagnostics panel while the pass runs.
      _phase(owner, pass, SyncPhase.wordBank);
      final refreshWordBank =
          refreshCatalog &&
          current.wordBank != null &&
          await current.requiresWordBankFullRefresh();
      final wordBankHighWater = refreshWordBank
          ? await current.captureWordBankHighWater()
          : null;
      final wordBankIssue = await _syncWordBank(
        current,
        refresh: refreshWordBank,
      );
      if (!await _canPresent(current) || !_currentPass(owner, pass)) return;
      if (refreshWordBank && wordBankIssue == null) {
        await current.markWordBankFullRefreshSuccessful(
          highWater: wordBankHighWater!,
        );
      } else if (refreshWordBank) {
        await current.markWordBankFullRefreshFailed(
          highWater: wordBankHighWater!,
        );
      }
      if (wordBankIssue != null && !state.busy) {
        state = state.copyWith(
          status: wordBankIssue,
          diagnosticIssue: wordBankIssue,
        );
      }
      final due = await current.hasDueMedia(DateTime.now());
      if (!_currentPass(owner, pass)) return;
      if (due) {
        _phase(owner, pass, SyncPhase.media);
        state = state.copyWith(syncing: true);
        final result = await current.sync(
          mediaOnly: true,
          onPhase: (phase) => _phase(owner, pass, phase),
        );
        if (!await _canPresent(current) || !_currentPass(owner, pass)) return;
        ref.invalidate(libraryViewModelProvider);
        if (!state.busy) {
          state = state.copyWith(
            status: _message(result, current.mediaResultPhase),
            diagnosticIssue: current.mediaIssueCode == null
                ? null
                : '${current.mediaResultPhase.label}：${current.mediaIssueCode}',
          );
        }
        if (result == SyncRunResult.waitingForAuthentication ||
            result == SyncRunResult.waitingForConsent) {
          return;
        }
        if (result == SyncRunResult.retryScheduled ||
            result == SyncRunResult.needsAttention) {
          if (!refreshCatalog) return;
        }
      }
      final progressTrigger = switch (triggerSource) {
        'startup' || 'resume' => true,
        'network_restored' => true,
        _ => false,
      };
      if (progressTrigger) {
        _phase(owner, pass, SyncPhase.progress);
        final progressResult = await current.syncProgress(
          force: triggerSource == 'network_restored',
        );
        if (!await _canPresent(current) || !_currentPass(owner, pass)) return;
        if (progressResult != SyncRunResult.idle && !state.busy) {
          state = state.copyWith(
            status: _message(progressResult, SyncPhase.progress),
          );
        }
        if (progressResult == SyncRunResult.waitingForAuthentication ||
            progressResult == SyncRunResult.waitingForConsent) {
          return;
        }
      }
      // A successful queue-only pass is not proof that the catalog endpoint
      // recovered. Preserve its failure count until a catalog refresh succeeds.
      if (!refreshCatalog) return;
      await _observeQueue(current, owner, pass);
      if (!_currentPass(owner, pass)) return;
      state = state.copyWith(syncing: true);
      final catalog = await _refreshCatalog(
        current,
        owner,
        pass,
        triggerSource: triggerSource,
        allowReconciliation: true,
      );
      if (_currentPass(owner, pass) &&
          !(FirebaseReadBudget.current?.exhausted ?? false)) {
        notifyNetworkAvailable();
      }
      if (!await _canPresent(current) ||
          !_currentPass(owner, pass) ||
          state.busy) {
        return;
      }
      _refreshLibrary();
      state = state.copyWith(materials: List.unmodifiable(catalog));
      _phase(owner, pass, SyncPhase.offline);
      for (final item in await current.repository.pendingOfflineDownloads()) {
        if (!await _canPresent(current) || !_currentPass(owner, pass)) return;
        await _downloadOne(current, item);
      }
      if (await _canPresent(current) &&
          _currentPass(owner, pass) &&
          !state.busy &&
          current.learningStatus != null) {
        state = state.copyWith(status: current.learningStatus);
      }
    } catch (error) {
      if (!_currentPass(owner, pass)) return;
      _automaticRetryCount++;
      final exponent = min(_automaticRetryCount - 1, 5);
      final baseSeconds = min(5 * (1 << exponent), 300);
      final jitter = 0.75 + _retryJitter.nextDouble() * 0.5;
      _retryAfter = DateTime.now().add(
        Duration(milliseconds: (baseSeconds * 1000 * jitter).round()),
      );
      if (!state.busy &&
          !(error is SyncFailure && error.code == 'consent_required')) {
        _recordIssue(owner, pass, error);
        state = state.copyWith(
          status: error is SyncFailure
              ? _failureMessage(error)
              : '同步暫時失敗，已保留本機資料。',
        );
      }
    } finally {
      _recordReadBudgetTrip(owner, pass);
      await _finishPass(runtime, owner, pass);
    }
  }

  void _recordReadBudgetTrip(String owner, Object pass) {
    if (!_currentPass(owner, pass) ||
        !(FirebaseReadBudget.current?.exhausted ?? false)) {
      return;
    }
    _readCircuit.recordExhaustion(DateTime.now());
    _recordIssue(
      owner,
      pass,
      const SyncFailure(
        SyncFailureKind.transient,
        FirebaseReadBudget.exhaustedCode,
      ),
    );
    state = state.copyWith(
      status: 'Firestore \u8b80\u53d6\u5df2\u9054\u672c\u8f2a\u4e0a\u9650\uff0c\u81ea\u52d5\u540c\u6b65\u66ab\u505c 15 \u5206\u9418\u3002',
    );
  }

  Future<List<CloudMaterialMetadata>> _refreshCatalog(
    FirebaseSyncRuntime runtime,
    String owner,
    Object pass, {
    String triggerSource = 'manual',
    bool allowReconciliation = true,
  }) {
    _phase(owner, pass, SyncPhase.catalog);
    return runtime
        .refresh(
          onCatalog: () => _presentCatalog(runtime),
          onHydration: (done, total) {
            if (_currentPass(owner, pass)) {
              state = state.copyWith(
                phase: SyncPhase.hydration,
                hydrated: done,
                catalogTotal: total,
              );
            }
          },
          triggerSource: triggerSource,
          allowReconciliation: allowReconciliation,
        )
        .then((catalog) async {
          if (_currentPass(owner, pass) &&
              await _canPresent(runtime) &&
              _currentPass(owner, pass)) {
            state = state.copyWith(
              catalogVerifiedAt: DateTime.now().toUtc(),
              clearCatalogRefreshIssue: true,
            );
            if (runtime.wordBankChanged) {
              ref.invalidate(savedDictionaryWordsProvider);
            }
            if (runtime.wordBankV2Issue case final issue?) {
              FirebaseSyncLog.markFailure();
              state = state.copyWith(diagnosticIssue: '單字庫：$issue');
            }
          }
          return catalog;
        })
        .catchError((Object error, StackTrace stack) {
          if (_currentPass(owner, pass)) {
            state = state.copyWith(
              catalogRefreshIssue: error is SyncFailure
                  ? '${_failureMessage(error)}（${safeSyncCode(error.code)}）'
                  : '教材索引更新失敗，已保留本機資料。',
            );
          }
          Error.throwWithStackTrace(error, stack);
        });
  }

  /// Explicit page-entry pull; existing background queue uploads remain active.
  Future<void> refreshWordBankOnDemand() async {
    if (ref.read(localResetGateProvider)) return;
    final scope = ref.read(accountScopeProvider);
    bool currentAccount() =>
        ref.mounted &&
        !ref.read(localResetGateProvider) &&
        ref.read(accountScopeProvider).ownerId == scope.ownerId &&
        ref.read(accountScopeProvider).cloudUid == scope.cloudUid;
    try {
      final repository = await ref.read(wordBankRepositoryProvider.future);
      if (!currentAccount() || repository.ownerId != scope.ownerId) return;
      final expanded = await repository.backfillContextsFromSubtitles(
        queueForUpload: scope.ownerId == scope.cloudUid,
      );
      if (!currentAccount()) return;
      if (expanded) ref.invalidate(savedDictionaryWordsProvider);
      if (_readCircuit.isOpen(DateTime.now())) return;
      final runtime = await ref.read(firebaseSyncRuntimeProvider.future);
      if (!currentAccount()) return;
      if (runtime == null ||
          runtime.scopeId != scope.ownerId ||
          runtime.uid != scope.cloudUid ||
          !await _canPresent(runtime)) {
        return;
      }
      final changed = await runtime.refreshWordBankOnDemand();
      if (changed && await _canPresent(runtime) && currentAccount()) {
        // New remote favorites may match already-downloaded local transcripts.
        await repository.backfillContextsFromSubtitles(
          queueForUpload: scope.ownerId == scope.cloudUid,
        );
        if (currentAccount()) ref.invalidate(savedDictionaryWordsProvider);
      }
    } catch (_) {
      // Keep the cached word bank available. Retry on the next visible entry.
      FirebaseSyncLog.markFailure();
    }
  }

  /// Explicit local-library refresh: reuse the existing serialized catalog pass.
  Future<void> refreshCatalogForRetrieval() => FirebaseReadBudget.run(
    'manual_retrieval',
    () => _refreshCatalogForRetrieval(),
  );

  /// On a visible feed transition, refresh only stale catalog metadata.
  /// Keep the normal read circuit, consent, and single-flight guards.
  Future<void> refreshCatalogIfStale({bool retryFailed = false}) async {
    final now = DateTime.now();
    final retry = retryFailed && state.catalogRefreshIssue != null;
    final cutoff = now.subtract(const Duration(minutes: 2));
    if (ref.read(localResetGateProvider) ||
        state.busy ||
        state.syncing ||
        _activePass != null ||
        _readCircuit.isOpen(now) ||
        (_retryAfter?.isAfter(now) ?? false) ||
        (!retry && (state.catalogVerifiedAt?.isAfter(cutoff) ?? false)) ||
        (_lastFeedCatalogAttempt?.isAfter(
              retry ? now.subtract(const Duration(seconds: 5)) : cutoff,
            ) ??
            false)) {
      return;
    }
    final account = ref.read(accountScopeProvider);
    final endpoint = ref.read(firebaseMediaEndpointProvider);
    if (endpoint == null ||
        !endpoint.isMediaSyncConfigured ||
        ref
                .read(
                  syncPreferenceProvider((
                    uid: account.ownerId,
                    project: endpoint.project,
                  )),
                )
                .asData
                ?.value !=
            SyncPreference.enabled) {
      return;
    }
    _lastFeedCatalogAttempt = now;
    await FirebaseReadBudget.run(
      'feed_visible',
      () => _refreshCatalogForRetrieval(triggerSource: 'feed_visible'),
    );
  }

  Future<void> _refreshCatalogForRetrieval({
    String triggerSource = 'manual_retrieval',
  }) async {
    if (ref.read(localResetGateProvider) || state.busy || _activePass != null) {
      return;
    }
    final owner = ref.read(accountScopeProvider).ownerId;
    final pass = _activePass = Object();
    FirebaseSyncRuntime? runtime;
    state = state.copyWith(
      syncing: true,
      phase: SyncPhase.catalog,
      clearCatalogRefreshIssue: true,
    );
    try {
      final current = runtime = await _runtime();
      if (!_currentPass(owner, pass)) return;
      if (!await _canPresent(current)) {
        throw const SyncFailure(
          SyncFailureKind.permissionDenied,
          'consent_required',
        );
      }
      if (!_currentPass(owner, pass)) return;
      await _refreshCatalog(current, owner, pass, triggerSource: triggerSource);
      if (_currentPass(owner, pass) &&
          await _canPresent(current) &&
          _currentPass(owner, pass)) {
        _refreshLibrary();
      }
    } catch (error) {
      if (_currentPass(owner, pass)) {
        state = state.copyWith(
          catalogRefreshIssue: error is SyncFailure
              ? '${_failureMessage(error)}（${safeSyncCode(error.code)}）'
              : '教材索引更新失敗，已保留本機資料。',
        );
      }
    } finally {
      _recordReadBudgetTrip(owner, pass);
      await _finishPass(runtime, owner, pass);
    }
  }

  Future<bool> _canPresent(FirebaseSyncRuntime runtime) async {
    final allowed = await runtime.consent.isCloudSyncEnabled(runtime.uid);
    return allowed &&
        ref.mounted &&
        ref.read(accountScopeProvider).ownerId == runtime.scopeId;
  }

  Future<void> runAccountAction(
    Future<void> Function() action, {
    required String fallbackMessage,
  }) => _run(action, fallbackMessage: fallbackMessage);

  void clear() {
    _activePass = null;
    state = const FirebaseSyncViewState();
  }

  void clearDownloadProgress() => state = state.copyWith(downloadProgress: {});

  Future<void> sync() => FirebaseReadBudget.run(
    'manual',
    () => FirebaseSyncLog.run('manual', _sync),
  );

  Future<void> _sync() async {
    if (ref.read(localResetGateProvider) || state.busy || _activePass != null) {
      return;
    }
    final owner = ref.read(accountScopeProvider).ownerId;
    final pass = _activePass = Object();
    FirebaseSyncRuntime? runtime;
    state = state.copyWith(
      syncing: true,
      phase: SyncPhase.preflight,
      clearDiagnosticIssue: true,
    );
    try {
      await _run(() async {
        try {
          final current = runtime = await _runtime();
          if (!await _canPresent(current) || !_currentPass(owner, pass)) return;
          // Recover only exhausted transient progress operations after explicit
          // manual retry; never reset permissions, invalid data or active leases.
          if (!current.isReadOnly) {
            try {
              await current.diagnostics?.retryTransientProgress(DateTime.now());
            } catch (error) {
              _recordIssue(owner, pass, error);
            }
          }
          await _observeQueue(current, owner, pass);
          if (!await _canPresent(current) || !_currentPass(owner, pass)) return;
          _phase(owner, pass, SyncPhase.wordBank);
          final refreshWordBank =
              current.wordBank != null &&
              await current.requiresWordBankFullRefresh();
          final wordBankHighWater = refreshWordBank
              ? await current.captureWordBankHighWater()
              : null;
          final wordBankIssue = await _syncWordBank(
            current,
            refresh: refreshWordBank,
          );
          if (!await _canPresent(current) || !_currentPass(owner, pass)) return;
          if (wordBankIssue == null && refreshWordBank) {
            await current.markWordBankFullRefreshSuccessful(
              highWater: wordBankHighWater!,
            );
          } else if (refreshWordBank) {
            await current.markWordBankFullRefreshFailed(
              highWater: wordBankHighWater!,
            );
          }
          // Pull the current catalog before processing due local publications.
          // Idle manual sync keeps the existing single refresh path.
          if (await current.hasDueMedia(DateTime.now()) ||
              (state.queue?.groups.any(
                    (g) =>
                        g.kind == 'material' &&
                        g.errorCode == 'material_identity_conflict',
                  ) ??
                  false)) {
            try {
              await _refreshCatalog(
                current,
                owner,
                pass,
                allowReconciliation: true,
              );
            } on SyncFailure catch (error) {
              // A newly initialized account may not have a projector snapshot
              // until its first publish. Direct identity lookup still guards it.
              if (!const {
                'account_snapshot_not_ready',
                'sync_state_not_ready',
                'personal_sync_not_initialized',
                'sync_v3_not_active',
                'sync_v3_domain_not_ready',
              }.contains(error.code)) {
                rethrow;
              }
            }
            if (!await _canPresent(current) || !_currentPass(owner, pass)) {
              return;
            }
          }
          _phase(owner, pass, SyncPhase.media);
          var result = await current.sync(
            mediaOnly: true,
            retryPermissionDeniedStandaloneSubtitles: true,
            onPhase: (phase) => _phase(owner, pass, phase),
          );
          if (!await _canPresent(current) || !_currentPass(owner, pass)) return;
          var resultPhase = current.mediaResultPhase;
          if (current.mediaIssueCode != null) {
            state = state.copyWith(
              diagnosticIssue: '${resultPhase.label}：${current.mediaIssueCode}',
            );
          }
          if (result == SyncRunResult.idle) {
            resultPhase = SyncPhase.progress;
            _phase(owner, pass, resultPhase);
            result = await current.syncProgress(force: true);
          }
          if (!await _canPresent(current) || !_currentPass(owner, pass)) return;
          ref.invalidate(libraryViewModelProvider);
          state = state.copyWith(status: _message(result, resultPhase));
          if (result == SyncRunResult.waitingForConsent ||
              result == SyncRunResult.waitingForAuthentication) {
            return;
          }
          await _observeQueue(current, owner, pass);
          final catalog = await _refreshCatalog(
            current,
            owner,
            pass,
            allowReconciliation: true,
          );
          final conflicts = {
            for (final material in catalog)
              material.materialId: List<ProgressCandidate>.unmodifiable(
                await current.conflicts(material.materialId),
              ),
          };
          if (!await _canPresent(current) || !_currentPass(owner, pass)) return;
          _refreshLibrary();
          state = state.copyWith(
            busy: true,
            materials: List.unmodifiable(catalog),
            conflicts: Map.unmodifiable(conflicts),
            status: [
              wordBankIssue,
              _message(result, resultPhase),
              current.learningStatus,
            ].whereType<String>().join(' '),
          );
          final successful =
              (result == SyncRunResult.idle ||
                  result == SyncRunResult.uploaded) &&
              wordBankIssue == null &&
              current.mediaIssueCode == null &&
              state.diagnosticIssue == null &&
              state.catalogRefreshIssue == null;
          ref
              .read(analyticsServiceProvider)
              .record(
                successful
                    ? AnalyticsEvent.syncComplete
                    : AnalyticsEvent.syncFailed,
              );
        } catch (error) {
          if (!_currentPass(owner, pass)) return;
          ref.read(analyticsServiceProvider).record(AnalyticsEvent.syncFailed);
          _recordIssue(owner, pass, error);
          rethrow;
        }
      });
    } finally {
      _recordReadBudgetTrip(owner, pass);
      await _finishPass(runtime, owner, pass);
    }
  }

  Future<String?> _syncWordBank(
    FirebaseSyncRuntime runtime, {
    required bool refresh,
  }) async {
    try {
      final changed = await runtime.wordBank?.run(refresh: refresh) ?? false;
      if (changed && await _canPresent(runtime)) {
        ref.invalidate(savedDictionaryWordsProvider);
      }
      return null;
    } catch (error) {
      FirebaseSyncLog.markFailure();
      final code = error is SyncFailure
          ? safeSyncCode(error.code)
          : 'unknown_sync_error';
      return '單字庫同步暫時失敗（$code），已保留本機收藏和待送變更。';
    }
  }

  void _presentCatalog(FirebaseSyncRuntime runtime) {
    if (ref.mounted &&
        ref.read(accountScopeProvider).ownerId == runtime.scopeId) {
      _refreshLibrary();
    }
  }

  void _refreshLibrary() {
    ref.invalidate(libraryViewModelProvider);
    ref.invalidate(libraryFoldersProvider);
    ref.invalidate(folderMaterialsProvider);
    ref.invalidate(libraryAssignedMaterialsProvider);
    ref.invalidate(playbackHistoryProvider);
    ref.invalidate(recentPlaybackProvider);
  }

  String _message(SyncRunResult result, SyncPhase phase) => switch (result) {
    SyncRunResult.uploaded => '${phase.label}：已完成一批操作。',
    SyncRunResult.idle => '${phase.label}：本輪沒有可立即送出的操作。',
    SyncRunResult.retryScheduled => '${phase.label}暫時失敗，操作已留在佇列。',
    SyncRunResult.needsAttention => '${phase.label}有操作需要檢查。',
    SyncRunResult.waitingForAuthentication => '請重新登入以繼續同步。',
    SyncRunResult.waitingForConsent => '請先允許同步。',
  };

  Future<void> downloadOffline(String materialId) async {
    if (ref.read(localResetGateProvider)) return;
    final scope = ref.read(accountScopeProvider);
    bool sameAccount() =>
        ref.mounted &&
        ref.read(accountScopeProvider).ownerId == scope.ownerId &&
        ref.read(accountScopeProvider).cloudUid == scope.cloudUid &&
        !ref.read(localResetGateProvider);
    final keepAlive = ref.keepAlive();
    try {
      final runtime = await _runtime();
      if (!sameAccount() ||
          runtime.scopeId != scope.ownerId ||
          runtime.uid != scope.cloudUid) {
        return;
      }
      if (!await _canPresent(runtime) || !sameAccount()) {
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
      if (!await _canPresent(runtime)) {
        throw const SyncFailure(
          SyncFailureKind.permissionDenied,
          'consent_required',
        );
      }
      if (!sameAccount()) return;
      await _downloadOne(runtime, metadata, requestedNow: true);
    } finally {
      keepAlive.close();
    }
  }

  Future<void> _downloadOne(
    FirebaseSyncRuntime runtime,
    CloudMaterialMetadata metadata, {
    bool requestedNow = false,
  }) async {
    if (await runtime.isMaterialDeleted(metadata.materialId) ||
        !await _canPresent(runtime)) {
      return;
    }
    final scopeId = runtime.scopeId;
    final key = _downloadKey(scopeId, metadata.materialId);
    if (!_activeDownloads.add(key)) return;
    var phase = CloudDownloadPhase.queued;
    var bytesDownloaded = 0;
    _publishDownloadProgress(
      scopeId,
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
          _publishDownloadProgress(
            scopeId,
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
          if (ref.mounted &&
              ref.read(accountScopeProvider).ownerId == scopeId) {
            _refreshLibrary();
          }
        },
        onPhaseChanged: (nextPhase) {
          phase = nextPhase;
          _publishDownloadProgress(
            scopeId,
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
      if (!await _canPresent(runtime)) {
        _removeDownloadProgress(scopeId, metadata.materialId);
        return;
      }
      ref.invalidate(libraryViewModelProvider);
      _removeDownloadProgress(scopeId, metadata.materialId);
    } catch (error) {
      if (!ref.mounted || ref.read(accountScopeProvider).ownerId != scopeId) {
        return;
      }
      if (error is SyncFailure && error.code == 'consent_required') {
        _removeDownloadProgress(scopeId, metadata.materialId);
        return;
      }
      var cached = false;
      try {
        final asset = await runtime.repository.audioAssetForMaterial(
          metadata.materialId,
        );
        cached =
            asset != null &&
            asset.relativePath.isNotEmpty &&
            asset.sha256 == metadata.sha256;
      } catch (_) {
        // Keep the visible failure state if the local cache query also fails.
      }
      if (cached) ref.invalidate(libraryViewModelProvider);
      _publishDownloadProgress(
        scopeId,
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
        if (ref.mounted && ref.read(accountScopeProvider).ownerId == scopeId) {
          await runtime.repository.finishOfflineDownload(metadata);
        }
      } finally {
        _activeDownloads.remove(key);
      }
    }
  }

  void _publishDownloadProgress(String uid, CloudDownloadProgress progress) {
    if (!_canUpdateDownloadProgress(uid)) return;
    state = state.copyWith(
      downloadProgress: Map.unmodifiable({
        ...state.downloadProgress,
        progress.materialId: progress,
      }),
    );
  }

  void _removeDownloadProgress(String uid, String materialId) {
    if (!ref.mounted || ref.read(accountScopeProvider).ownerId != uid) return;
    final progress = Map<String, CloudDownloadProgress>.of(
      state.downloadProgress,
    )..remove(materialId);
    state = state.copyWith(downloadProgress: Map.unmodifiable(progress));
  }

  bool _canUpdateDownloadProgress(String uid) {
    if (!ref.mounted || ref.read(accountScopeProvider).ownerId != uid) {
      return false;
    }
    final endpoint = ref.read(firebaseMediaEndpointProvider);
    if (endpoint == null) return false;
    final key = (uid: uid, project: endpoint.project);
    return ref.read(syncPreferenceProvider(key)).asData?.value ==
        SyncPreference.enabled;
  }

  String _downloadKey(String uid, String materialId) => '$uid::$materialId';

  Future<void> resolve(ProgressCandidate candidate, bool useCandidate) =>
      _run(() async {
        final runtime = await _runtime();
        await runtime.resolve(candidate, useCandidate);
        if (ref.mounted &&
            ref.read(accountScopeProvider).ownerId == runtime.scopeId) {
          state = state.copyWith(status: '已排入進度選擇。請再次同步以確認。');
        }
      });

  Future<FirebaseSyncRuntime> _runtime() async {
    final runtime = await ref.read(firebaseSyncRuntimeProvider.future);
    if (runtime == null) {
      throw const SyncFailure(
        SyncFailureKind.unauthenticated,
        'sign_in_required',
      );
    }
    return runtime;
  }

  String _failureMessage(SyncFailure error) => switch (error.code) {
    'sync_v3_sequence_gap' => '雲端同步版本落差或索引尚未就緒，請稍後重試。',
    'sync_v3_not_active' || 'sync_v3_domain_not_ready' => '雲端同步索引正在初始化中，請稍後再試。',
    'personal_sync_not_initialized' ||
    'personal_sync_bootstrap_failed' => '個人同步索引尚未建立完成，已先保留共用教材存取。',
    'platform_catalog_not_ready' => '平台共用教材索引暫時尚未就緒，請稍後重試。',
    'invalid_sync_v3_record' => '雲端同步索引格式驗證未通過，請確認應用程式已更新至最新版本。',
    _ => switch (error.kind) {
      SyncFailureKind.unauthenticated =>
        error.code == 'sign_in_account_link_required'
            ? '這個帳號已有其他登入方式，請使用原本的登入方式。'
            : '登入失敗或已過期，請重新登入。',
      SyncFailureKind.permissionDenied => '沒有這項同步權限。',
      SyncFailureKind.transient => 'Firebase 暫時無法連線，請稍後重試。',
      SyncFailureKind.invalidData => '同步資料未通過驗證。',
    },
  };

  Future<void> _run(
    Future<void> Function() action, {
    String fallbackMessage = '同步失敗，請稍後重試。',
  }) async {
    if (state.busy) return;
    // Keep this auto-disposed provider alive until the durable sync action
    // settles, even if the account page is popped while work is in flight.
    final keepAlive = ref.keepAlive();
    state = state.copyWith(busy: true, clearStatus: true);
    try {
      await action();
    } on SyncFailure catch (error) {
      if (!ref.mounted) return;
      state = state.copyWith(status: _failureMessage(error));
    } catch (_) {
      if (ref.mounted) state = state.copyWith(status: fallbackMessage);
    } finally {
      if (ref.mounted) state = state.copyWith(busy: false);
      keepAlive.close();
    }
  }
}
