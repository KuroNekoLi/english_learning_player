import 'package:flutter/foundation.dart' show debugPrint, kDebugMode;
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/firebase/firebase_endpoint.dart';
import '../../core/db/account_database_providers.dart';
import '../auth/data/firebase_identity_session.dart';
import '../dictionary/data/firebase_word_bank_sync.dart';
import '../dictionary/dictionary_dependencies.dart';
import '../library/library_dependencies.dart';
import 'data/firebase_sync_session_native.dart'
    if (dart.library.js_interop) 'data/firebase_sync_session_web.dart'
    as platform;
import '../../core/sync/sqlite_sync_outbox.dart';
import '../../core/sync/sync_contracts.dart';
import '../library/data/sqlite_library_changes.dart';
import '../library/data/sqlite_audio_identity_reconciler.dart';
import 'data/firebase_library_sync.dart';
import '../progress/progress_dependencies.dart';
import '../progress/services/progress_sync_coordinator.dart';
import 'data/firebase_material_transport.dart';
import 'data/background_download_port.dart';
import 'data/firebase_progress_transport.dart';
import 'data/firebase_subtitle_sync.dart';
import 'data/firebase_learning_sync.dart';
import '../learning_content/data/sqlite_learning_content_repository.dart';
import 'data/firebase_standalone_subtitle_sync.dart';
import 'services/cloud_material_download_service.dart';
import 'services/cloud_sync_coordinator.dart';
import 'services/firebase_sync_runtime.dart';
import 'sync_preference.dart';
import 'data/sync_diagnostics.dart';
import 'data/sqlite_sync_delta_store.dart';
import 'data/firebase_account_snapshot_transport.dart';
import 'data/firebase_sync_state_transport.dart';
import 'data/sqlite_sync_v2_store.dart';
import 'data/firebase_sync_v2_catalog_transport.dart';
import 'data/firebase_progress_snapshot_transport.dart';
import 'data/firebase_sync_v3_transport.dart';
import 'data/sqlite_sync_v3_store.dart';
import 'domain/sync_v3.dart';
import 'domain/account_snapshot.dart';
import 'domain/progress_snapshot.dart';
import 'services/sync_v3_coordinator.dart';
import '../progress/data/sqlite_progress_repository.dart';

export 'services/firebase_sync_runtime.dart';

final firebaseMediaEndpointProvider = platform.firebaseMediaEndpointProvider;

final firebaseSyncRuntimeProvider = FutureProvider<FirebaseSyncRuntime?>((
  ref,
) async {
  final account = ref.watch(accountScopeProvider);
  final endpoint = ref.watch(firebaseMediaEndpointProvider);
  final session = platform.watchSyncSession(ref);
  if (endpoint == null ||
      !endpoint.isMediaSyncConfigured ||
      session == null ||
      session.uid != account.ownerId ||
      session.cloudUid != account.cloudUid) {
    return null;
  }
  final key = (uid: account.ownerId, project: endpoint.project);
  final preferenceStore = ref.watch(syncPreferenceStoreProvider.future);
  bool optedInHere(String cloudUid) =>
      ref.mounted &&
      !ref.read(localResetGateProvider) &&
      cloudUid == account.cloudUid &&
      platform.isCurrentSyncAccount(ref, account.ownerId) &&
      ref.read(syncPreferenceProvider(key)).asData?.value ==
          SyncPreference.enabled;
  final consent = _Consent((uid) async {
    if (!optedInHere(uid)) return false;
    final stored = await (await preferenceStore).read(key);
    return stored == SyncPreference.enabled && optedInHere(uid);
  });
  final http = FirebaseHttp();
  ref.onDispose(http.close);
  final identity = _GuardedSession(session, consent);
  final transport = FirebaseMaterialTransport(endpoint, identity, http);
  final database = ref.watch(localDatabaseProvider.future);
  final mediaFiles = ref.watch(mediaStoreProvider.future);
  final materialRepository = ref.watch(sqliteMaterialRepositoryProvider.future);
  final progressRepository = ref.watch(progressRepositoryProvider.future);
  final wordBankRepository = ref.watch(wordBankRepositoryProvider.future);
  final db = await database;
  final files = await mediaFiles;
  final repository = await materialRepository;
  final progress = await progressRepository;
  final wordBank = await wordBankRepository;
  final progressTransport = endpoint.progressRegion == null
      ? null
      : FirebaseProgressTransport(
          endpoint,
          identity,
          http,
          transport.documents,
        );
  final outbox = SqliteSyncOutbox(scope: account, db: db);
  final importGate = ref.read(materialImportGateProvider);

  final subtitles = FirebaseSubtitleSync(
    uid: account.cloudUid,
    localOwnerUid: account.ownerId,
    documents: transport.documents,
    objects: transport.objects,
    repository: repository,
    consent: consent,
  );
  final standaloneSubtitles = FirebaseStandaloneSubtitleSync(
    uid: account.cloudUid,
    localOwnerUid: account.ownerId,
    documents: transport.documents,
    objects: transport.objects,
    repository: repository,
    consent: consent,
  );
  final learning = FirebaseLearningSync(
    uid: account.cloudUid,
    documents: transport.documents,
    objects: transport.objects,
    repository: SqliteLearningContentRepository(
      scope: account,
      database: db,
      isCurrent: () =>
          ref.mounted && platform.isCurrentSyncAccount(ref, account.ownerId),
    ),
    consent: consent,
    readOnly: session.isReadOnly,
  );
  final library = FirebaseLibrarySync(
    uid: account.cloudUid,
    documents: transport.documents,
    local: SqliteLibraryChanges(db, account.ownerId),
    consent: consent,
  );
  const useV3 = bool.fromEnvironment('ELP_SYNC_V3', defaultValue: true);
  final wordBankSync = FirebaseWordBankSync(
    deferContextDiscovery: useV3,
    uid: account.cloudUid,
    documents: transport.documents,
    local: wordBank,
    consent: consent,
    readOnly: session.isReadOnly,
    subtitles: subtitles,
    onMetrics: (metrics) {
      if (!kDebugMode ||
          (metrics.mode == 'local_queue' &&
              metrics.wordBankDocumentsReturned == 0 &&
              metrics.wordContextDocumentsReturned == 0 &&
              metrics.targetedDocumentReads == 0)) {
        return;
      }
      debugPrint(
        'ELP_SYNC wordBank mode=${metrics.mode} '
        'wordBankDocsReturned=${metrics.wordBankDocumentsReturned} '
        'wordContextDocsReturned=${metrics.wordContextDocumentsReturned} '
        'targetedDocReads=${metrics.targetedDocumentReads}',
      );
    },
  );
  // Production has completed the V3 cutover. V2 is an explicit fixture-only opt-out.
  Future<void> checkConsent() async {
    if (!await consent.isCloudSyncEnabled(account.cloudUid)) {
      throw const SyncFailure(
        SyncFailureKind.permissionDenied,
        'consent_required',
      );
    }
  }

  final v3 = useV3
      ? SyncV3Coordinator(
          transport: FirebaseSyncV3Transport(
            documents: transport.documents,
            uid: account.cloudUid,
            checkConsent: checkConsent,
          ),
          store: SqliteSyncV3Store(
            database: db,
            scope: account,
            projectId: endpoint.project,
          ),
          checkConsent: checkConsent,
          applyBaseline: (domain, b) async {
            final now = DateTime.now().millisecondsSinceEpoch;
            switch (domain) {
              case SyncV3Domain.platformCatalog:
                await repository.applyV3CatalogBaseline(
                  projectId: endpoint.project,
                  snapshot: b.payload as AccountSnapshot,
                  nowMs: now,
                  catalogScope: 'platform',
                );
              case SyncV3Domain.catalog:
                await repository.applyV3CatalogBaseline(
                  projectId: endpoint.project,
                  snapshot: b.payload as AccountSnapshot,
                  nowMs: now,
                  catalogScope: 'private',
                );
              case SyncV3Domain.progress:
                await (progress as SqliteProgressRepository)
                    .applyV3ProgressBaseline(
                      projectId: endpoint.project,
                      snapshot: b.payload as SparseProgressSnapshot,
                      nowMs: now,
                    );
              case SyncV3Domain.wordBank:
                await wordBankSync.applyV3Baseline(
                  b.payload as List<Map<String, Object?>>,
                );
            }
          },
          applyEvents: (domain, events) async {
            final now = DateTime.now().millisecondsSinceEpoch;
            for (final e in events) {
              switch (domain) {
                case SyncV3Domain.platformCatalog:
                case SyncV3Domain.catalog:
                  await repository.applyV3CatalogEvent(e);
                case SyncV3Domain.progress:
                  await (progress as SqliteProgressRepository)
                      .applyV3ProgressEvent(
                        e,
                        projectId: endpoint.project,
                        nowMs: now,
                      );
                case SyncV3Domain.wordBank:
                  await wordBankSync.applyV3Event(e);
              }
            }
          },
          onCaughtUp: (domain) async {
            if (domain == SyncV3Domain.wordBank) {
              await wordBankSync.completeV3Recovery();
            }
          },
        )
      : null;
  return FirebaseSyncRuntime(
    uid: account.cloudUid,
    scopeId: account.ownerId,
    isReadOnly: session.isReadOnly,
    diagnostics: SyncDiagnosticsStore(account, db),
    deltaStore: SqliteSyncDeltaStore(db),
    // Production uses only the snapshot + revision protocol. Missing remote
    // readiness must fail closed rather than re-enter legacy collection scans.
    syncV3Coordinator: v3,
    lazyWordBankPull: useV3,
    drainV3DeferredProgress: useV3
        ? () => (progress as SqliteProgressRepository).drainV3DeferredProgress(
            projectId: endpoint.project,
            nowMs: DateTime.now().millisecondsSinceEpoch,
          )
        : null,
    accountSnapshotTransport: useV3
        ? null
        : FirestoreAccountSnapshotTransport(
            documents: transport.documents,
            session: identity,
          ),
    syncStateTransport: useV3
        ? null
        : FirebaseSyncStateTransport(transport.documents),
    syncV2Store: useV3
        ? null
        : SqliteSyncV2Store(
            database: db,
            scope: account,
            projectId: endpoint.project,
          ),
    syncV2CatalogTransport: useV3
        ? null
        : FirebaseSyncV2CatalogTransport(transport.documents),
    progressSnapshotTransport: useV3
        ? null
        : FirebaseProgressSnapshotTransport(
            documents: transport.documents,
            session: identity,
          ),
    useIncrementalSync: false,
    hasDueMedia: (now) async =>
        await outbox.hasDueMedia(now) || await library.hasDue(now),
    library: library,
    wordBank: wordBankSync,
    transport: transport,
    coordinator: session.isReadOnly
        ? null
        : CloudSyncCoordinator(
            scope: account,
            identityProvider: session,
            consentProvider: consent,
            outbox: outbox,
            materials: repository,
            mediaStore: files,
            transport: transport,
            reconcileMaterial: (operation, canonical) async {
              final result = await importGate.reconcileIfIdle(() async {
                if (!await consent.isCloudSyncEnabled(account.cloudUid)) {
                  throw const SyncFailure(
                    SyncFailureKind.permissionDenied,
                    'consent_required',
                  );
                }
                return SqliteAudioIdentityReconciler(
                  account,
                  db,
                  authorized: () =>
                      consent.isCloudSyncEnabled(account.cloudUid),
                  verifySidecars: (target, evidence) async {
                    if (evidence.learning case final document?) {
                      if (!await learning.verifyIdenticalCurrent(
                        target,
                        document,
                        allowMissing: true,
                      )) {
                        return false;
                      }
                    }
                    if (!await subtitles.reconcileTracks(target, evidence)) {
                      return false;
                    }
                    if (evidence.learning == null) return true;
                    if (!await learning.reconcileMissingCurrent(
                      target,
                      evidence.learning!,
                    )) {
                      return false;
                    }
                    return await subtitles.reconcileTracks(target, evidence) &&
                        await learning.verifyIdenticalCurrent(
                          target,
                          evidence.learning!,
                        );
                  },
                ).reconcile(operation, canonical);
              });
              if (result == null) {
                throw const SyncFailure(
                  SyncFailureKind.transient,
                  'material_import_in_progress',
                );
              }
              return result;
            },
            publishSubtitles: subtitles.publish,
            publishLearning: learning.publish,
            publishStandaloneSubtitle: standaloneSubtitles.publish,
          ),
    downloader: CloudMaterialDownloadService(
      scope: account,
      remoteOwnerUid: account.cloudUid,
      identityProvider: session,
      consentProvider: consent,
      transport: transport,
      repository: repository,
      mediaStore: files,
      backgroundDownloads: createBackgroundDownloadPort(),
    ),
    consent: consent,
    repository: repository,
    subtitles: subtitles,
    learning: learning,
    standaloneSubtitles: standaloneSubtitles,
    progress: progress,
    progressTransport: progressTransport,
    progressCoordinator: progressTransport == null || session.isReadOnly
        ? null
        : ProgressSyncCoordinator(
            scope: account,
            repository: progress,
            identityProvider: session,
            consentProvider: consent,
            transport: progressTransport,
            clock: DateTime.now,
            random: () => 0.5,
          ),
  );
}, retry: (_, _) => null);

final class _Consent implements SyncConsentProvider {
  const _Consent(this.enabled);

  final Future<bool> Function(String) enabled;

  @override
  Future<bool> isCloudSyncEnabled(String uid) => enabled(uid);
}

/// Recheck the current UID and consent on every remote request.
final class _GuardedSession implements FirebaseIdentitySession {
  const _GuardedSession(this.session, this.consent);
  final FirebaseIdentitySession session;
  final SyncConsentProvider consent;

  @override
  String? get uid => session.uid;

  @override
  String? get cloudUid => session.cloudUid;

  @override
  bool get isReadOnly => session.isReadOnly;

  @override
  Future<SyncIdentity?> currentIdentity() => session.currentIdentity();

  @override
  Future<String> tokenFor(String expectedUid) async {
    if (expectedUid != session.uid || session.cloudUid == null) {
      throw const SyncFailure(
        SyncFailureKind.unauthenticated,
        'account_changed',
      );
    }
    final token = await session.tokenFor(expectedUid);
    if (!await consent.isCloudSyncEnabled(session.cloudUid!)) {
      throw const SyncFailure(
        SyncFailureKind.permissionDenied,
        'consent_required',
      );
    }
    return token;
  }
}
