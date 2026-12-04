import 'dart:async';

import 'package:drift/native.dart';
import 'package:english_learning_player/core/db/account_database_providers.dart';
import 'package:english_learning_player/core/db/account_scope.dart';
import 'package:english_learning_player/core/db/local_database.dart';
import 'package:english_learning_player/features/dictionary/data/word_bank_repository.dart';
import 'package:english_learning_player/features/dictionary/dictionary_dependencies.dart';
import 'package:english_learning_player/features/dictionary/domain/word.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

const _word = Word(
  word: 'example',
  pronunciations: WordPronunciations(),
  entries: [],
);

void main() {
  test(
    'remote word removal preserves pending edits and clears acknowledged rows',
    () async {
      final database = LocalDatabase(NativeDatabase.memory());
      addTearDown(database.close);
      final repository = WordBankRepository(database, ownerId: 'owner');
      await repository.save(_word);

      expect(await repository.removeRemoteWord('example'), isFalse);
      expect((await repository.list()).single.word.word, 'example');

      final pending = (await repository.pending()).single;
      await repository.acknowledge(pending.change, 1);
      expect(await repository.removeRemoteWord('example'), isTrue);
      expect(await repository.list(), isEmpty);
    },
  );

  test(
    'an account switch while awaiting the repository cancels the save',
    () async {
      final oldDb = LocalDatabase(NativeDatabase.memory());
      final newDb = LocalDatabase(NativeDatabase.memory());
      addTearDown(oldDb.close);
      addTearDown(newDb.close);
      final oldRepository = WordBankRepository(oldDb, ownerId: 'first');
      final newRepository = WordBankRepository(newDb, ownerId: 'second');
      final opened = Completer<WordBankRepository>();
      final container = ProviderContainer.test(
        overrides: [
          accountScopeProvider.overrideWith((ref) => ref.watch(_scopeProvider)),
          wordBankRepositoryProvider.overrideWith((ref) {
            return ref.watch(accountScopeProvider).ownerId == 'first'
                ? opened.future
                : Future.value(newRepository);
          }),
        ],
      );
      final update = container.read(updateSavedDictionaryWordProvider);
      final pendingSave = update(_word, save: true);
      final rejected = expectLater(pendingSave, throwsStateError);
      container.read(_scopeProvider.notifier).switchTo(AccountScope('second'));
      opened.complete(oldRepository);
      await rejected;

      expect(await oldRepository.list(), isEmpty);
      expect(await newRepository.list(), isEmpty);
      await update(_word, save: true);
      expect((await newRepository.list()).single.word.word, 'example');
    },
  );

  test('reader cannot open a write operation on the word bank', () async {
    final container = ProviderContainer.test(
      overrides: [
        accountScopeProvider.overrideWithValue(
          AccountScope('reader', cloudUid: 'owner'),
        ),
        wordBankRepositoryProvider.overrideWith((ref) {
          fail(
            'A read-only command should stop before loading the repository.',
          );
        }),
      ],
    );

    await expectLater(
      container.read(updateSavedDictionaryWordProvider)(_word, save: true),
      throwsStateError,
    );
  });
}

final _scopeProvider = NotifierProvider<_Scope, AccountScope>(_Scope.new);

final class _Scope extends Notifier<AccountScope> {
  @override
  AccountScope build() => AccountScope('first');

  void switchTo(AccountScope scope) => state = scope;
}
