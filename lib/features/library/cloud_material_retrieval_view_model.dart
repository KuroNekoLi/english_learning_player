import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/db/account_database_providers.dart';
import '../../core/db/account_scope.dart';
import '../../core/sync/sync_contracts.dart';
import '../sync/firebase_sync_view_model.dart';
import '../learning_content/learning_content_dependencies.dart';
import 'library_dependencies.dart';
import 'services/offline_material_verifier.dart';
import 'domain/cloud_material_criteria.dart';
import 'library_view_model.dart';
import 'material_repository.dart';

typedef RetrievalQuery = ({
  String ownerId,
  String cloudUid,
  CloudMaterialCriteria criteria,
});
final cloudMaterialResultsProvider = Provider.autoDispose
    .family<AsyncValue<List<LearningMaterial>>, RetrievalQuery>((ref, query) {
      final scope = ref.watch(accountScopeProvider);
      final owner = scope.ownerId;
      if (owner != query.ownerId || scope.cloudUid != query.cloudUid) {
        return const AsyncData([]);
      }
      return ref
          .watch(libraryViewModelProvider)
          .whenData((items) => query.criteria.apply(items, owner));
    });

bool sameRetrievalAccount(AccountScope a, AccountScope b) =>
    a.ownerId == b.ownerId && a.cloudUid == b.cloudUid;

typedef OfflineCheck = Future<OfflineMaterialReadiness> Function(
  AccountScope,
  String,
);
final retrievalOfflineCheckProvider = Provider<OfflineCheck>((ref) {
  // Retain the account-scoped repository while asynchronous verification runs.
  final learningFuture = ref.watch(learningContentRepositoryProvider.future);
  return (scope, id) async {
    bool current() =>
        ref.mounted &&
        sameRetrievalAccount(scope, ref.read(accountScopeProvider)) &&
        !ref.read(localResetGateProvider);
    if (!current()) return OfflineMaterialReadiness.unknown;
    try {
      final repository = await ref.read(
        sqliteMaterialRepositoryProvider.future,
      );
      final media = await ref.read(mediaStoreProvider.future);
      final learning = await learningFuture;
      if (!current()) return OfflineMaterialReadiness.unknown;
      final result = await verifyOfflineMaterial(
        materialId: id,
        repository: repository,
        media: media,
        learning: learning,
      );
      return current() ? result : OfflineMaterialReadiness.unknown;
    } catch (_) {
      return OfflineMaterialReadiness.unknown;
    }
  };
});

/// Read only the matched, already cached materials, sequentially. No Firebase,
/// no remote media or downloads as part of catalog search.
final retrievalOfflineStatusesProvider = FutureProvider.autoDispose
    .family<Map<String, OfflineMaterialReadiness>, RetrievalQuery>((
      ref,
      query,
    ) async {
      final scope = ref.watch(accountScopeProvider);
      final results = ref.watch(cloudMaterialResultsProvider(query));
      final check = ref.watch(retrievalOfflineCheckProvider);
      if (scope.ownerId != query.ownerId || scope.cloudUid != query.cloudUid) {
        return const {};
      }
      final statuses = <String, OfflineMaterialReadiness>{};
      for (final m in results.value ?? const <LearningMaterial>[]) {
        if (!ref.mounted) return const {};
        if (!m.hasOfflineAudio || m.cloudAudioUpdateAvailable) continue;
        statuses[m.id] = await check(scope, m.id);
      }
      return Map.unmodifiable(statuses);
    }, retry: (_, _) => null);

bool canDownloadCloudMaterial(
  LearningMaterial material,
  CloudDownloadProgress? progress, {
  OfflineMaterialReadiness? readiness,
}) {
  if (material.status != MaterialStatus.cloudReady) return false;
  if (progress != null) return progress.phase == CloudDownloadPhase.failed;
  return !material.hasOfflineAudio ||
      material.cloudAudioUpdateAvailable ||
      (readiness != null && readiness != OfflineMaterialReadiness.ready);
}

/// Sequence existing per-material downloads; check account and current eligibility
/// before each dispatch. Does not create a new outbox or download service.
final retrievalDownloadProvider =
    NotifierProvider<RetrievalDownloadController, Set<String>>(
      RetrievalDownloadController.new,
    );

final class RetrievalDownloadController extends Notifier<Set<String>> {
  Object? _run;
  @override
  Set<String> build() {
    ref.watch(accountScopeProvider);
    _run = null;
    return const {};
  }

  Future<int> download(AccountScope scope, Set<String> ids) async {
    if (_run != null ||
        ids.isEmpty ||
        !sameRetrievalAccount(scope, ref.read(accountScopeProvider))) {
      return 0;
    }
    final run = _run = Object();
    state = Set.unmodifiable(ids);
    bool current() =>
        ref.mounted &&
        identical(_run, run) &&
        sameRetrievalAccount(scope, ref.read(accountScopeProvider)) &&
        !ref.read(localResetGateProvider);
    var failures = 0;
    try {
      for (final id in ids) {
        if (!current()) break;
        try {
          final items = await ref.read(libraryViewModelProvider.future);
          if (!current()) break;
          final material = items
              .where((m) => m.id == id && m.ownerId == scope.ownerId)
              .firstOrNull;
          if (material == null) continue;
          final progress = ref
              .read(firebaseSyncViewModelProvider)
              .downloadProgress[id];
          final readiness =
              material.hasOfflineAudio &&
                  !material.cloudAudioUpdateAvailable &&
                  progress == null
              ? await ref.read(retrievalOfflineCheckProvider)(scope, id)
              : null;
          if (!current()) break;
          if (!canDownloadCloudMaterial(
            material,
            ref.read(firebaseSyncViewModelProvider).downloadProgress[id],
            readiness: readiness,
          )) {
            continue;
          }
          await ref
              .read(firebaseSyncViewModelProvider.notifier)
              .downloadOffline(id);
          if (!current()) break;
          if (ref
                  .read(firebaseSyncViewModelProvider)
                  .downloadProgress[id]
                  ?.phase ==
              CloudDownloadPhase.failed) {
            failures++;
          }
        } catch (_) {
          failures++;
        } finally {
          if (current()) state = Set.unmodifiable(state.difference({id}));
        }
      }
      return failures;
    } finally {
      if (ref.mounted && identical(_run, run)) {
        _run = null;
        state = const {};
      }
    }
  }
}
