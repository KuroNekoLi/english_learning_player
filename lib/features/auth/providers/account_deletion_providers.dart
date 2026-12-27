import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/account/account_scope_providers.dart';
import '../../sync/data/firebase_sync_session_native.dart'
    if (dart.library.js_interop) '../../sync/data/firebase_sync_session_web.dart'
    as sync_platform;
import '../../sync/local_data_reset_controller.dart';
import '../data/firebase_identity_session.dart';
import '../firebase_session_controller.dart';
import '../services/account_deletion_service.dart';

final _accountDeletionSessionProvider = Provider<FirebaseIdentitySession?>(
  (ref) => sync_platform.watchSyncSession(ref),
);

/// True when the active signed-in session owns the personal account and can
/// permanently delete it through the server-side Cloud Function.
final canDeleteAccountProvider = Provider<bool>((ref) {
  final scope = ref.watch(accountScopeProvider);
  final session = ref.watch(_accountDeletionSessionProvider);
  final endpoint = ref.watch(sync_platform.firebaseMediaEndpointProvider);
  return session?.uid != null &&
      endpoint != null &&
      scope.cloudUid == scope.ownerId;
});

/// Deletes the signed-in user's remote account data and resets local state.
final deleteAccountCommandProvider =
    Provider<Future<void> Function(Future<void> Function() onSignOut)>((ref) {
      return (onSignOut) async {
        final session = ref.read(_accountDeletionSessionProvider);
        final endpoint = ref.read(sync_platform.firebaseMediaEndpointProvider);
        final uid = session?.uid;
        if (session == null || endpoint == null || uid == null) {
          throw StateError('Account deletion requires an active session.');
        }
        await executeAccountDeletion(
          endpoint: endpoint,
          http: ref.read(firebaseHttpProvider),
          session: session,
          uid: uid,
        );
        await ref.read(localDataResetControllerProvider.notifier).reset(
          onSignOut,
        );
      };
    });
