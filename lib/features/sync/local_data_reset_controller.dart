import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/db/account_database_opener.dart';
import '../../core/db/account_database_providers.dart';
import '../../core/account/account_scope_providers.dart';
import '../../core/media_cache/media_cache_playback_gateway.dart';
import '../listening_edition/data/news_repository.dart';
import 'data/background_download_port.dart';
import 'firebase_sync_dependencies.dart';
import 'firebase_sync_view_model.dart';
import 'sync_preference.dart';

final localDataResetControllerProvider =
    NotifierProvider<LocalDataResetController, String?>(
      LocalDataResetController.new,
    );

/// Stop cloud work, leave the account, then purge its private storage. No
/// material deletion API or cloud outbox mutation is used.
final class LocalDataResetController extends Notifier<String?> {
  @override
  String? build() => null;

  void dismiss() => state = null;

  Future<void> reset(Future<void> Function() signOut) async {
    if (ref.read(localResetGateProvider)) return;
    if (!ref.read(firebaseSyncViewModelProvider.notifier).canResetLocalData) {
      state = '同步仍在進行，請稍後重試。';
      return;
    }
    final scope = ref.read(accountScopeProvider);
    final gate = ref.read(localResetGateProvider.notifier);
    gate.setBusy(true);
    state = null;
    try {
      final service = await ref.read(accountDatabaseServiceProvider.future);
      if (service is! AccountLocalDataResetter) {
        throw StateError('Local reset is unavailable.');
      }
      final resetter = service as AccountLocalDataResetter;
      final manager = ref.read(accountDatabaseManagerProvider);
      final endpoint = ref.read(firebaseMediaEndpointProvider);
      // Persist disabled consent before sign-out so a partial reset cannot
      // automatically resume the old account's upload queue.
      if (endpoint != null) {
        final store = await ref.read(syncPreferenceStoreProvider.future);
        await store.write((
          uid: scope.ownerId,
          project: endpoint.project,
        ), SyncPreference.disabled);
      }
      await resetBackgroundDownloads(scope.cloudUid);
      await signOut();
      if (ref.read(accountScopeProvider).ownerId == scope.ownerId) {
        throw StateError('Account did not sign out.');
      }
      await ref
          .read(mediaCachePlaybackGatewayProvider)
          ?.revokeProfile(scope.ownerId);
      await manager.purge(scope, resetter.resetLocalData);
      await NewsRepository.purge(scope.storageKey);
      state = '本機資料已重置。請重新登入並啟用同步，從雲端重新取得教材。';
    } catch (_) {
      state = '重置未完成。請確認其他 ELP 視窗已關閉，再登入並重試。';
    } finally {
      gate.setBusy(false);
    }
  }
}
