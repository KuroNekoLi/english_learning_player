import 'dart:io';

import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:english_learning_player/core/db/local_database.dart';
import 'package:english_learning_player/features/dictionary/data/word_bank_repository.dart';
import 'package:english_learning_player/features/dictionary/domain/word.dart';

const word = Word(
  word: 'inflation',
  pronunciations: WordPronunciations(),
  entries: [],
);
WordBankChange deleted(WordBankChange local) => (
  word: local.word,
  payload: '',
  savedAtMs: 100,
  revision: local.revision + 1,
  opId: 'remote-delete',
);

void main() {
  test(
    'remote deletion wins but local intent survives restart and explicit retry',
    () async {
      final dir = await Directory.systemTemp.createTemp(
        'word-conflict-fixture-',
      );
      final file = File('${dir.path}/db.sqlite');
      LocalDatabase? db;
      try {
        db = LocalDatabase(NativeDatabase(file));
        final bank = WordBankRepository(db, ownerId: 'alice');
        await bank.save(word);
        final local = (await bank.pending()).single.change;
        await bank.acceptConflict(local, deleted(local));
        await bank.acceptConflict(local, deleted(local));
        expect(await bank.list(), isEmpty);
        expect(await bank.pending(), isEmpty);
        expect((await bank.conflicts.list()).single.local, local);
        expect(
          await WordBankRepository(db, ownerId: 'bob').conflicts.list(),
          isEmpty,
        );
        await db.close();
        db = LocalDatabase(NativeDatabase(file));
        final reopened = WordBankRepository(db, ownerId: 'alice');
        expect((await reopened.conflicts.list()).single.local, local);
        expect(await reopened.conflicts.retry(local.opId), isTrue);
        final retry = (await reopened.pending()).single.change;
        expect(retry.payload, local.payload);
        expect(retry.revision, deleted(local).revision);
        expect(retry.opId, isNot(local.opId));
        expect(await reopened.conflicts.list(), isEmpty);
      } finally {
        await db?.close();
        await dir.delete(recursive: true);
      }
    },
  );
  test(
    'late response cannot overwrite newer user edit or retry stale conflict',
    () async {
      final db = LocalDatabase(NativeDatabase.memory());
      addTearDown(db.close);
      final bank = WordBankRepository(db, ownerId: 'alice');
      await bank.save(word);
      final first = (await bank.pending()).single.change;
      await bank.remove('inflation');
      final second = (await bank.pending()).single.change;
      await bank.acceptConflict(first, deleted(first));
      expect((await bank.pending()).single.change, second);
      expect(await bank.conflicts.list(), isEmpty);
      await bank.save(word);
      final third = (await bank.pending()).single.change;
      await bank.acceptConflict(third, deleted(third));
      await bank.save(word);
      final fourth = (await bank.pending()).single.change;
      expect(await bank.conflicts.retry(third.opId), isFalse);
      expect((await bank.pending()).single.change, fourth);
      expect((await bank.conflicts.list()).single.local, third);
      await bank.conflicts.dismiss(third.opId);
      expect(await bank.conflicts.list(), isEmpty);
    },
  );
  test(
    'journal failure rolls back acceptance; operation remains pending',
    () async {
      final db = LocalDatabase(NativeDatabase.memory());
      addTearDown(db.close);
      final bank = WordBankRepository(db);
      await bank.save(word);
      final local = (await bank.pending()).single.change;
      await db.customStatement(
        "CREATE TRIGGER fixture_failure BEFORE INSERT ON dictionary_word_conflicts BEGIN SELECT RAISE(ABORT,'injected'); END",
      );
      await expectLater(
        bank.acceptConflict(local, deleted(local)),
        throwsA(anything),
      );
      expect((await bank.pending()).single.change, local);
      expect(await bank.conflicts.list(), isEmpty);
    },
  );
  test(
    'v32 upgrade creates conflict journal without clearing pending intent',
    () async {
      final dir = await Directory.systemTemp.createTemp(
        'word-conflict-migration-',
      );
      final file = File('${dir.path}/db.sqlite');
      LocalDatabase? db;
      try {
        db = LocalDatabase(NativeDatabase(file));
        final bank = WordBankRepository(db);
        await bank.save(word);
        final local = (await bank.pending()).single.change;
        await db.customStatement('DROP TABLE dictionary_word_conflicts');
        await db.customStatement('PRAGMA user_version=32');
        await db.close();
        db = LocalDatabase(NativeDatabase(file));
        final reopened = WordBankRepository(db);
        expect((await reopened.pending()).single.change, local);
        await reopened.acceptConflict(local, deleted(local));
        expect((await reopened.conflicts.list()).single.local, local);
      } finally {
        await db?.close();
        await dir.delete(recursive: true);
      }
    },
  );
}
