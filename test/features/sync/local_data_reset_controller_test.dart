import 'dart:async';

import 'package:shared_preferences/shared_preferences.dart';
import 'package:english_learning_player/features/listening_edition/data/edition_repository.dart';
import 'package:english_learning_player/features/listening_edition/data/news_repository.dart';

import 'package:drift/native.dart';
import 'package:english_learning_player/core/db/account_database_opener.dart';
import 'package:english_learning_player/core/db/account_database_providers.dart';
import 'package:english_learning_player/core/account/account_scope_providers.dart';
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
      final owner = AccountScope('owner').storageKey;
      final other = AccountScope('other').storageKey;
      SharedPreferences.setMockInitialValues({
        EditionRepository.journalKey(owner): '{}',
        EditionRepository.journalKey(other): '{}',
        '${NewsRepository.storage}.$owner': <String>['{}'],
      });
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
      final prefs = await SharedPreferences.getInstance();
      expect(prefs.containsKey(EditionRepository.journalKey(owner)), isFalse);
      expect(prefs.containsKey('${NewsRepository.storage}.$owner'), isFalse);
      expect(prefs.containsKey(EditionRepository.journalKey(other)), isTrue);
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
