import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'account_database_opener.dart';
import 'account_database_manager.dart';
import 'account_database_factory.dart';
import 'account_scope.dart';

final accountScopeProvider = Provider<AccountScope>(
  (ref) => AccountScope('local-default'),
);

final accountDatabaseServiceProvider = FutureProvider<AccountDatabaseOpener>(
  (ref) => createAccountDatabaseOpener(),
);

final accountDatabaseManagerProvider = Provider<AccountDatabaseManager>((ref) {
  final manager = AccountDatabaseManager((scope) async {
    final service = await ref.read(accountDatabaseServiceProvider.future);
    return service.openDatabase(scope);
  });
  ref.onDispose(() {
    // Disposal cannot await. The manager serializes cleanup and never allows
    // another selection after disposal. Do not leave an unhandled error.
    unawaited(manager.dispose().catchError((Object _, StackTrace _) {}));
  });
  return manager;
});

final localDatabaseProvider = FutureProvider((ref) async {
  final scope = ref.watch(accountScopeProvider);
  final manager = ref.watch(accountDatabaseManagerProvider);
  final database = await manager.select(scope);
  if (!ref.mounted ||
      ref.read(accountScopeProvider).ownerId != scope.ownerId ||
      ref.read(accountScopeProvider).cloudUid != scope.cloudUid) {
    throw StateError('The selected account has changed.');
  }
  return database;
}, retry: (_, _) => null);

/// Local reset is independent of account identity so it survives sign-out.
final localResetGateProvider = NotifierProvider<LocalResetGate, bool>(
  LocalResetGate.new,
);

final class LocalResetGate extends Notifier<bool> {
  @override
  bool build() => false;

  void setBusy(bool busy) => state = busy;
}
