import 'dart:io';

import 'package:drift/native.dart';
import 'package:english_learning_player/core/db/local_database.dart';
import 'package:english_learning_player/features/dictionary/data/word_bank_repository.dart';
import 'package:english_learning_player/features/dictionary/domain/word.dart';
import 'package:english_learning_player/features/dictionary/domain/original_word_context.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test(
    'V3 recovery protects pending and changed local words until tail caught up',
    () async {
      final db = LocalDatabase(NativeDatabase.memory());
      addTearDown(db.close);
      final bank = WordBankRepository(db, ownerId: 'local');
      Future<void> seed(String word, int pending, int revision) =>
          db.customStatement(
            'INSERT INTO dictionary_saved_words(word,payload_json,saved_at_ms,revision,pending,op_id) VALUES(?,?,?,?,?,?)',
            [word, '', 1, revision, pending, 'op-$word-$revision'],
          );
      await seed('seen', 0, 1);
      await seed('absent', 0, 1);
      await seed('changed', 0, 1);
      await seed('pending', 1, 1);
      await bank.stageV3Recovery('project', 'cloud');
      await bank.markV3RecoverySeen('project', 'cloud', 'wordBank', 'seen');
      expect(
        await db.customSelect('SELECT word FROM dictionary_saved_words').get(),
        hasLength(4),
      );
      await db.customStatement(
        "UPDATE dictionary_saved_words SET revision=2,op_id='new' WHERE word='changed'",
      );
      expect(await bank.completeV3Recovery('project', 'cloud'), isTrue);
      final rows = await db
          .customSelect('SELECT word FROM dictionary_saved_words ORDER BY word')
          .get();
      expect(rows.map((r) => r.read<String>('word')), [
        'changed',
        'pending',
        'seen',
      ]);
      expect(
        await db
            .customSelect('SELECT * FROM sync_v3_word_recovery_candidates')
            .get(),
        isEmpty,
      );
    },
  );

  test(
    'same original cue saved for different words has distinct cloud identity',
    () async {
      final db = LocalDatabase(NativeDatabase.memory());
      addTearDown(db.close);
      final bank = WordBankRepository(db);
      const context = OriginalWordContext(
        materialId: 'm',
        materialTitle: 'Lesson',
        startMs: 10,
        endMs: 20,
        english: 'Refine and review.',
        translations: [],
      );
      await bank.save(_refine, context: context);
      await bank.save(
        const Word(
          word: 'review',
          pronunciations: WordPronunciations(),
          entries: [],
        ),
        context: context,
      );
      final rows = await bank.pendingContexts();
      expect(rows, hasLength(2));
      expect(rows.map((r) => r.contextId).toSet(), hasLength(2));
      for (final row in rows) {
        expect(
          WordBankRepository.validContextId(
            row.word,
            row.payload,
            row.contextId,
          ),
          isTrue,
        );
        expect(
          row.contextId,
          WordBankRepository.contextIdForPayload(row.payload, word: row.word),
        );
      }
      expect(await bank.attachContext('refine', context), isFalse);
    },
  );

  test(
    'upgrading v11 preserves saved words without replaying old removals',
    () async {
      final directory = await Directory.systemTemp.createTemp('word-bank-v11');
      addTearDown(() => directory.delete(recursive: true));
      final file = File('${directory.path}/words.sqlite');
      final old = LocalDatabase(NativeDatabase(file));
      await WordBankRepository(old).save(_refine);
      await old.customStatement('''
      CREATE TABLE old_saved_words (
        word TEXT PRIMARY KEY, payload_json TEXT NOT NULL, saved_at_ms INTEGER NOT NULL
      )
    ''');
      await old.customStatement(
        'INSERT INTO old_saved_words SELECT word, payload_json, saved_at_ms FROM dictionary_saved_words',
      );
      await old.customStatement('DROP TABLE dictionary_saved_words');
      await old.customStatement(
        'ALTER TABLE old_saved_words RENAME TO dictionary_saved_words',
      );
      await old.customStatement('PRAGMA user_version = 11');
      await old.close();

      final db = LocalDatabase(NativeDatabase(file));
      addTearDown(db.close);
      final bank = WordBankRepository(db);
      final entry = (await bank.pending()).single;
      expect(entry.migrated, isTrue);
      expect(entry.change.opId, matches(r'^[0-9a-f]{32}$'));
      expect((await bank.list()).single.word.word, 'refine');
      await bank.merge([
        (
          word: 'refine',
          payload: '',
          savedAtMs: 100,
          revision: 2,
          opId: 'remote',
        ),
      ]);
      expect(await bank.list(), isEmpty);
      expect(await bank.pending(), isEmpty);
    },
  );
  test(
    'v10 upgrades without clearing lookup cache or sharing favorites',
    () async {
      final directory = await Directory.systemTemp.createTemp('word-bank-test');
      addTearDown(() => directory.delete(recursive: true));
      final file = File('${directory.path}/owner-a.sqlite');
      final old = LocalDatabase(NativeDatabase(file));
      await old.customStatement('DROP TABLE dictionary_saved_words');
      await old.customStatement(
        "INSERT INTO dictionary_words VALUES ('refine', '{}', 100, 100)",
      );
      await old.customStatement('PRAGMA user_version = 10');
      await old.close();

      final first = LocalDatabase(NativeDatabase(file));
      final firstBank = WordBankRepository(first);
      expect(await firstBank.list(), isEmpty);
      expect(
        (await first
                .customSelect('SELECT word FROM dictionary_words')
                .getSingle())
            .read<String>('word'),
        'refine',
      );
      await firstBank.save(_refine);
      await firstBank.save(_refine);
      await first.close();

      final second = LocalDatabase(
        NativeDatabase(File('${directory.path}/owner-b.sqlite')),
      );
      try {
        expect(await WordBankRepository(second).list(), isEmpty);
      } finally {
        await second.close();
      }
      final reopened = LocalDatabase(NativeDatabase(file));
      addTearDown(reopened.close);
      final bank = WordBankRepository(reopened);
      final saved = (await bank.list()).single;
      expect(saved.word.word, 'refine');
      expect(saved.word.pronunciations.phonetic, '/rɪˈfaɪn/');
      expect(
        saved.word.entries.single.definitions.single.examples.single.text,
        'The factory refines sugar.\n工廠提煉砂糖。',
      );
      await bank.remove(' REFINE ');
      expect(await bank.list(), isEmpty);
      expect(
        await reopened.customSelect('SELECT word FROM dictionary_words').get(),
        hasLength(1),
      );
    },
  );

  test('retains multiple original contexts without changing the dictionary snapshot', () async {
    final db = LocalDatabase(NativeDatabase.memory());
    addTearDown(db.close);
    final bank = WordBankRepository(db);
    const first = OriginalWordContext(
      materialId: 'lesson-1',
      materialTitle: 'Lesson one',
      startMs: 45000,
      endMs: 48000,
      english: 'It is incredibly murky.',
      translations: ['非常模糊。'],
    );
    const second = OriginalWordContext(
      materialId: 'lesson-2',
      materialTitle: 'Lesson two',
      startMs: 8000,
      endMs: 12000,
      english: 'The water looks murky.',
      translations: [],
    );

    await bank.save(_refine);
    final savedAtBeforeAttach = (await bank.pending()).single.change.savedAtMs;
    expect(await bank.attachContext('refine', first), isTrue);
    final attached = (await bank.list()).single;
    expect(attached.originalContext?.materialId, 'lesson-1');
    expect(attached.word.entries.single.definitions.single.zhDefinition, '提煉。');
    final savedAtAfterAttach = (await bank.pending()).single.change.savedAtMs;
    expect(savedAtAfterAttach, savedAtBeforeAttach);

    await bank.save(_refine, context: second);
    expect((await bank.list()).single.originalContext?.materialId, 'lesson-1');
    expect(await bank.attachContext('refine', second), isFalse);
    expect((await bank.list()).single.originalContexts, hasLength(2));
    expect(await bank.attachContext('refine', second), isFalse);
    expect(
      (await bank.pending()).single.change.payload,
      contains('original_context'),
    );
  });

  test(
    'collects every matching subtitle sentence and respects time alignment',
    () async {
      final db = LocalDatabase(NativeDatabase.memory());
      addTearDown(db.close);
      const owner = 'account-a';
      final bank = WordBankRepository(db, ownerId: owner);
      await _insertMaterialAndTracks(db, owner);

      await bank.save(_refine);

      final saved = (await bank.list()).single;
      expect(saved.originalContexts, hasLength(2));
      expect(saved.originalContexts.map((context) => context.startMs), [
        1000,
        3000,
      ]);
      expect(saved.originalContexts.first.translations, ['這是第一句。']);
      expect(saved.originalContexts.last.translations, ['這是第二句。']);
      expect(await bank.pendingContexts(), hasLength(2));

      final dbOther = LocalDatabase(NativeDatabase.memory());
      addTearDown(dbOther.close);
      final otherAccount = WordBankRepository(dbOther, ownerId: 'account-b');
      expect(await otherAccount.list(), isEmpty);
      expect(await otherAccount.pendingContexts(), isEmpty);
    },
  );

  test(
    'backfills a saved word when subtitles arrive later and survives reopening',
    () async {
      final directory = await Directory.systemTemp.createTemp(
        'word-context-reopen',
      );
      addTearDown(() => directory.delete(recursive: true));
      final file = File('${directory.path}/words.sqlite');
      final db = LocalDatabase(NativeDatabase(file));
      final bank = WordBankRepository(db, ownerId: 'account-a');
      await bank.save(_refine);
      expect((await bank.list()).single.originalContexts, isEmpty);

      await _insertMaterialAndTracks(db, 'account-a');
      expect(
        await bank.backfillContextsFromSubtitles(queueForUpload: true),
        isTrue,
      );
      expect(
        await bank.backfillContextsFromSubtitles(queueForUpload: true),
        isFalse,
      );
      await db.close();

      final reopened = LocalDatabase(NativeDatabase(file));
      addTearDown(reopened.close);
      final reopenedBank = WordBankRepository(reopened, ownerId: 'account-a');
      expect((await reopenedBank.list()).single.originalContexts, hasLength(2));
      expect(await reopenedBank.pendingContexts(), hasLength(2));
    },
  );

  test(
    'v13 migration preserves word bank and creates account context tables',
    () async {
      final directory = await Directory.systemTemp.createTemp(
        'word-context-v13',
      );
      addTearDown(() => directory.delete(recursive: true));
      final file = File('${directory.path}/words.sqlite');
      final before = LocalDatabase(NativeDatabase(file));
      await WordBankRepository(before).save(_refine);
      await before.customStatement(
        'DROP TRIGGER IF EXISTS subtitle_tracks_context_insert',
      );
      await before.customStatement(
        'DROP TRIGGER IF EXISTS subtitle_tracks_context_update',
      );
      await before.customStatement(
        'DROP TRIGGER IF EXISTS subtitle_tracks_context_delete',
      );
      await before.customStatement(
        'DROP TRIGGER IF EXISTS subtitle_cues_context_insert',
      );
      await before.customStatement(
        'DROP TRIGGER IF EXISTS subtitle_cues_context_update',
      );
      await before.customStatement(
        'DROP TRIGGER IF EXISTS subtitle_cues_context_delete',
      );
      await before.customStatement('DROP TABLE dictionary_context_scan_state');
      await before.customStatement('DROP TABLE dictionary_word_contexts');
      await before.customStatement('PRAGMA user_version = 13');
      await before.close();

      final upgraded = LocalDatabase(NativeDatabase(file));
      addTearDown(upgraded.close);
      expect(
        (await WordBankRepository(upgraded).list()).single.word.word,
        'refine',
      );
      expect(
        await upgraded
            .customSelect(
              "SELECT name FROM sqlite_master WHERE type = 'table' AND name = 'dictionary_word_contexts'",
            )
            .get(),
        hasLength(1),
      );
    },
  );

  test(
    'remote projections replace legacy and appended snapshots after reopen',
    () async {
      final directory = await Directory.systemTemp.createTemp(
        'word-context-v18',
      );
      addTearDown(() => directory.delete(recursive: true));
      final file = File('${directory.path}/words.sqlite');
      const beforeContext = OriginalWordContext(
        materialId: 'remote',
        materialTitle: 'Remote lesson',
        startMs: 10,
        endMs: 40,
        english: 'We refine this.',
        translations: ['舊版'],
      );
      const current = OriginalWordContext(
        materialId: 'remote',
        materialTitle: 'Remote lesson',
        startMs: 10,
        endMs: 40,
        english: 'We refine this.',
        translations: ['新版'],
      );
      const independent = OriginalWordContext(
        materialId: 'other',
        materialTitle: 'Other lesson',
        startMs: 10,
        endMs: 40,
        english: 'We refine a separate lesson.',
        translations: [],
      );
      final before = LocalDatabase(NativeDatabase(file));
      final bank = WordBankRepository(before, ownerId: 'account');
      await bank.save(_refine, context: beforeContext);
      await bank.attachContext('refine', independent);
      final previousSnapshots = await bank.pendingContexts();
      await before.customStatement(
        'DROP TABLE dictionary_remote_context_projections',
      );
      await before.customStatement('PRAGMA user_version = 18');
      await before.close();

      final upgraded = LocalDatabase(NativeDatabase(file));
      final upgradedBank = WordBankRepository(upgraded, ownerId: 'account');
      await upgradedBank.replaceRemoteContexts('remote', 'first', 'words', {
        'refine': [current],
      });
      await upgraded.close();

      final reopened = LocalDatabase(NativeDatabase(file));
      addTearDown(reopened.close);
      final reopenedBank = WordBankRepository(reopened, ownerId: 'account');
      await reopenedBank.mergeContexts(previousSnapshots);
      final updated = (await reopenedBank.list()).single;
      expect(updated.originalContexts, hasLength(2));
      expect(
        updated.originalContexts
            .singleWhere((c) => c.materialId == 'remote')
            .translations,
        ['新版'],
      );
      await reopenedBank.replaceRemoteContexts('remote', 'second', 'words', {});
      final afterRemoval = (await reopenedBank.list()).single;
      expect(afterRemoval.word.word, 'refine');
      expect(afterRemoval.originalContexts.single.materialId, 'other');
    },
  );
}

Future<void> _insertMaterialAndTracks(LocalDatabase db, String owner) async {
  await db.customStatement(
    '''INSERT INTO media_assets
       (owner_id, id, sha256, byte_length, media_type, relative_path, created_at_ms)
       VALUES (?, 'asset', ?, 4, 'audio/mpeg', 'asset.mp3', 1)''',
    [owner, 'a' * 64],
  );
  await db.customStatement(
    '''INSERT INTO materials
       (owner_id, id, audio_asset_id, title, status, created_at_ms)
       VALUES (?, 'lesson', 'asset', 'Lesson', 'localReady', 1)''',
    [owner],
  );
  for (final track in const [
    (id: 'en', language: 'en', offset: 0),
    (id: 'zh', language: 'zh-TW', offset: 0),
  ]) {
    await db.customStatement(
      '''INSERT INTO subtitle_tracks
         (owner_id, id, material_id, language_tag, source_name, original_srt,
          revision, offset_ms, selection_mode, is_selected)
         VALUES (?, ?, 'lesson', ?, ?, X'', 1, ?, 'automatic', 1)''',
      [owner, track.id, track.language, '${track.id}.srt', track.offset],
    );
  }
  final cues = const [
    (
      track: 'en',
      id: 'en-1',
      sequence: 9,
      start: 1000,
      end: 2000,
      text: 'We refine the first thing.',
    ),
    (
      track: 'en',
      id: 'en-2',
      sequence: 2,
      start: 3000,
      end: 4000,
      text: 'Then we refine it again.',
    ),
    (
      track: 'zh',
      id: 'zh-1',
      sequence: 1,
      start: 1000,
      end: 2000,
      text: '這是第一句。',
    ),
    (
      track: 'zh',
      id: 'zh-2',
      sequence: 2,
      start: 3000,
      end: 4000,
      text: '這是第二句。',
    ),
  ];
  for (var index = 0; index < cues.length; index++) {
    final cue = cues[index];
    await db.customStatement(
      '''INSERT INTO subtitle_cues
         (owner_id, track_id, cue_id, ordinal, sequence, start_ms, end_ms, text)
         VALUES (?, ?, ?, ?, ?, ?, ?, ?)''',
      [
        owner,
        cue.track,
        cue.id,
        index,
        cue.sequence,
        cue.start,
        cue.end,
        cue.text,
      ],
    );
  }
}

const _refine = Word(
  word: 'refine',
  pronunciations: WordPronunciations(phonetic: '/rɪˈfaɪn/'),
  entries: [
    WordEntry(
      partOfSpeech: 'verb',
      definitions: [
        WordDefinition(
          enDefinition: 'To remove impurities.',
          zhDefinition: '提煉。',
          examples: [WordExample(text: 'The factory refines sugar.\n工廠提煉砂糖。')],
        ),
      ],
    ),
  ],
);
