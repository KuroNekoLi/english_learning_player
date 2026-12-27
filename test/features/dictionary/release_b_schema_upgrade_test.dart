import 'dart:io';

import 'package:drift/native.dart';
import 'package:english_learning_player/core/db/local_database.dart';
import 'package:english_learning_player/core/account/account_scope.dart';
import 'package:english_learning_player/features/dictionary/data/word_bank_repository.dart';
import 'package:english_learning_player/features/dictionary/data/sqlite_content_index_store.dart';
import 'package:english_learning_player/core/content/content_ref.dart';
import 'package:english_learning_player/core/content/content_manifest.dart';
import 'package:english_learning_player/features/dictionary/domain/word_occurrence.dart';
import 'package:english_learning_player/features/dictionary/domain/word.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  for (final predecessor in ['release-a', 'content-candidate']) {
    test(
      'v33 $predecessor upgrades to current schema with both v34 features without losing data',
      () async {
        final dir = await Directory.systemTemp.createTemp('elp-v33-');
        final file = File('${dir.path}/db.sqlite');
        LocalDatabase? disk;
        try {
          disk = LocalDatabase(NativeDatabase(file));
          final bank = WordBankRepository(disk, ownerId: 'alice');
          const word = Word(
            word: 'inflation',
            pronunciations: WordPronunciations(),
            entries: [],
          );
          await bank.save(word);
          final pending = (await bank.pending()).single.change;
          final remote = (
            word: pending.word,
            payload: '',
            savedAtMs: 1,
            revision: pending.revision + 1,
            opId: 'remote',
          );
          await bank.acceptConflict(pending, remote);
          await bank.save(
            const Word(
              word: 'economy',
              pronunciations: WordPronunciations(),
              entries: [],
            ),
          );
          final saved = (await bank.pending()).single.change;
          final content = ContentRef.private(
            ownerId: 'alice',
            materialId: 'fixture',
            releaseId: 'r1',
          );
          final manifest = ContentManifest(
            content: content,
            title: 'Fixture',
            artifacts: [
              ContentArtifact(
                slot: 'transcript-en',
                kind: 'transcript',
                sha256: 'a' * 64,
                byteLength: 12,
                mediaType: 'text/plain',
                schemaVersion: 1,
              ),
            ],
          );
          final posting = WordOccurrence(
            lemma: 'economy',
            content: content,
            transcriptSha256: 'a' * 64,
            segmentId: 'cue-1',
            startMs: 0,
            endMs: 1000,
          );
          final store = SqliteContentIndexStore(
            disk,
            AccountScope('alice'),
            projectId: 'demo',
          );
          await store.applyRelease(
            manifest,
            expectedGeneration: 0,
            generation: 1,
            occurrences: [posting],
          );
          if (predecessor == 'release-a') {
            for (final table in [
              'content_cache_occurrences',
              'content_cache_heads',
              'content_cache_releases',
            ]) {
              await disk.customStatement('DROP TABLE $table');
            }
          } else {
            await disk.customStatement('DROP TABLE dictionary_word_conflicts');
          }
          await disk.customStatement('PRAGMA user_version=33');
          await disk.close();
          disk = LocalDatabase(NativeDatabase(file));
          final reopened = WordBankRepository(disk, ownerId: 'alice');
          expect((await reopened.pending()).single.change, saved);
          final rebuilt = SqliteContentIndexStore(
            disk,
            AccountScope('alice'),
            projectId: 'demo',
          );
          if (predecessor == 'release-a') {
            expect((await reopened.conflicts.list()).single.local, pending);
            expect(
              await rebuilt.lookup('economy', platformGrants: {}),
              isEmpty,
            );
            await rebuilt.applyRelease(
              manifest,
              expectedGeneration: 0,
              generation: 1,
              occurrences: [posting],
            );
          } else {
            expect(await reopened.conflicts.list(), isEmpty);
            expect(
              (await rebuilt.lookup('economy', platformGrants: {})).single.key,
              posting.key,
            );
            await reopened.acceptConflict(saved, (
              word: saved.word,
              payload: '',
              savedAtMs: 2,
              revision: saved.revision + 1,
              opId: 'remote-2',
            ));
            expect((await reopened.conflicts.list()).single.local, saved);
          }
          expect(
            (await rebuilt.lookup('economy', platformGrants: {})).single.key,
            posting.key,
          );
          final version = await disk
              .customSelect('PRAGMA user_version')
              .getSingle();
          expect(version.read<int>('user_version'), disk.schemaVersion);
        } finally {
          await disk?.close();
          await dir.delete(recursive: true);
        }
      },
    );
  }
}
