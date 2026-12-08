import 'dart:async';

import 'package:drift/native.dart';
import 'package:english_learning_player/core/db/account_database_opener.dart';
import 'package:english_learning_player/core/db/account_database_providers.dart';
import 'package:english_learning_player/core/db/account_scope.dart';
import 'package:english_learning_player/core/db/local_database.dart';
import 'package:english_learning_player/features/sync/firebase_sync_dependencies.dart';
import 'package:english_learning_player/features/sync/local_data_reset_controller.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

final _scopeProvider = NotifierProvider<_Scope, AccountScope>(_Scope.new);

class _Scope extends Notifier<AccountScope> {
  @override
  AccountScope build() => AccountScope('owner');
  void signOut() => state = AccountScope('local-default');
}

class _Storage implements AccountDatabaseOpener, AccountLocalDataResetter {
  final events = <String>[];
  @override
  Future<LocalDatabase> openDatabase(AccountScope scope) async =>
      LocalDatabase(NativeDatabase.memory());

  @override
  Future<void> resetLocalData(AccountScope scope) async {
    events.add('purge:${scope.ownerId}');
  }
}

void main() {
  test(
    'reset gates concurrent requests and purges only the signed-out scope',
    () async {
      final storage = _Storage();
      final container = ProviderContainer(
        overrides: [
          accountScopeProvider.overrideWith((ref) => ref.watch(_scopeProvider)),
          accountDatabaseServiceProvider.overrideWith((ref) async => storage),
          firebaseMediaEndpointProvider.overrideWithValue(null),
        ],
      );
      addTearDown(container.dispose);
      final manager = container.read(accountDatabaseManagerProvider);
      addTearDown(manager.dispose);
      await container.read(localDatabaseProvider.future);
      final controller = container.read(
        localDataResetControllerProvider.notifier,
      );
      final entered = Completer<void>();
      final proceed = Completer<void>();
      final result = controller.reset(() async {
        expect(container.read(localResetGateProvider), isTrue);
        storage.events.add('signOut');
        entered.complete();
        await proceed.future;
        container.read(_scopeProvider.notifier).signOut();
      });
      await entered.future;
      await controller.reset(() async => fail('second reset must not execute'));
      expect(storage.events, ['signOut']);
      proceed.complete();
      await result;
      expect(storage.events, ['signOut', 'purge:owner']);
      expect(container.read(localResetGateProvider), isFalse);
      expect(container.read(accountScopeProvider).ownerId, 'local-default');
    },
  );

  test('failed sign-out never deletes the selected profile', () async {
    final storage = _Storage();
    final container = ProviderContainer(
      overrides: [
        accountScopeProvider.overrideWith((ref) => ref.watch(_scopeProvider)),
        accountDatabaseServiceProvider.overrideWith((ref) async => storage),
        firebaseMediaEndpointProvider.overrideWithValue(null),
      ],
    );
    addTearDown(container.dispose);
    final controller = container.read(
      localDataResetControllerProvider.notifier,
    );
    await controller.reset(() async {});
    expect(storage.events, isEmpty);
    expect(container.read(accountScopeProvider).ownerId, 'owner');
    expect(container.read(localResetGateProvider), isFalse);
    expect(container.read(localDataResetControllerProvider), isNotNull);
  });
}
