import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/content/content_ref.dart';
import '../../../core/account/account_scope_providers.dart';
import '../../../core/firebase/firebase_endpoint.dart';
import '../../sync/data/firebase_sync_session_native.dart'
    if (dart.library.js_interop) '../../sync/data/firebase_sync_session_web.dart'
    as platform;
import '../../sync/sync_preference.dart';
import '../data/vocabulary_remote.dart';
import '../domain/word_occurrence.dart';

final vocabularyVNextEnabledProvider = Provider<bool>(
  (_) => const bool.fromEnvironment(
    'ELP_CONTENT_VNEXT_ENABLED',
    defaultValue: false,
  ),
);

final vocabularyRemoteProvider = FutureProvider.autoDispose<VocabularyRemote?>((
  ref,
) async {
  if (!ref.watch(vocabularyVNextEnabledProvider) ||
      ref.watch(localResetGateProvider)) {
    return null;
  }
  final account = ref.watch(accountScopeProvider);
  final endpoint = ref.watch(platform.firebaseMediaEndpointProvider);
  final session = platform.watchSyncSession(ref);
  if (endpoint == null ||
      session == null ||
      session.uid != account.ownerId ||
      session.cloudUid != account.cloudUid ||
      session.isReadOnly ||
      account.ownerId != account.cloudUid) {
    return null;
  }
  final key = (uid: account.ownerId, project: endpoint.project);
  final preference = ref.watch(syncPreferenceProvider(key).future);
  final store = ref.watch(syncPreferenceStoreProvider.future);
  if (await preference != SyncPreference.enabled || !ref.mounted) return null;
  final http = createFirebaseHttp();
  ref.onDispose(http.close);
  bool current() =>
      ref.mounted &&
      !ref.read(localResetGateProvider) &&
      ref.read(accountScopeProvider).ownerId == account.ownerId &&
      ref.read(accountScopeProvider).cloudUid == account.cloudUid &&
      platform.isCurrentSyncAccount(ref, account.ownerId) &&
      ref.read(syncPreferenceProvider(key)).asData?.value ==
          SyncPreference.enabled;
  Future<void> checkConsent() async {
    if (!current() ||
        await (await store).read(key) != SyncPreference.enabled ||
        !current()) {
      throw StateError('Content access changed');
    }
  }

  return VocabularyRemote(
    endpoint,
    http,
    () => session.tokenFor(account.ownerId),
    checkConsent,
  );
}, retry: (_, _) => null);

typedef VocabularyQueryKey = ({
  String ownerId,
  String cloudUid,
  String word,
  ContentScope scope,
  String? cursor,
});
final vocabularyPageProvider = FutureProvider.autoDispose
    .family<VocabularyPage?, VocabularyQueryKey>((ref, key) async {
      final account = ref.watch(accountScopeProvider);
      if (account.ownerId != key.ownerId || account.cloudUid != key.cloudUid) {
        return null;
      }
      final remote = await ref.watch(vocabularyRemoteProvider.future);
      return remote?.search(
        key.word,
        key.scope,
        key.cloudUid,
        cursor: key.cursor,
      );
    }, retry: (_, _) => null);

typedef VocabularySegmentKey = ({
  String ownerId,
  String cloudUid,
  WordOccurrence occurrence,
});
final vocabularySegmentProvider = FutureProvider.autoDispose
    .family<VocabularySegment?, VocabularySegmentKey>((ref, key) async {
      final account = ref.watch(accountScopeProvider);
      if (account.ownerId != key.ownerId || account.cloudUid != key.cloudUid) {
        return null;
      }
      final remote = await ref.watch(vocabularyRemoteProvider.future);
      return remote?.readSegment(key.occurrence);
    }, retry: (_, _) => null);
