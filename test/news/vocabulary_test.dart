import 'package:english_learning_player/features/listening_edition/providers/edition_view_model.dart';
import 'package:english_learning_player/features/listening_edition/domain/news_catalog.dart';
import 'package:english_learning_player/features/listening_edition/domain/vocabulary.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import 'issue_test.dart' show example;

Article item(
  int id,
  String sentence,
  List<List<String>> entries, {
  bool sound = true,
  String audio = 'a',
  String edition = '0123456789abcdef1234',
}) {
  final raw = example(id)
    ..remove('feature')
    ..addAll({
      'name': 'Report $id',
      'issuedAt': '2026-12-21T17:00:00Z',
      'materialId': 'media-$id',
      'audioSha256': audio,
      'editionId': edition,
      'srt': '1\n00:00:02,300 --> 00:00:07,300\n$sentence\n這是原句。',
      'sound': sound,
      'notes': {'0': entries},
    });
  return Article.parse(raw);
}

void main() {
  final first = item(700, 'They put off the launch and went home.', [
    ['put off', '延後'],
    ['the launch', '發射'],
    ['put off', '延後'],
    ['launch', '發射'],
    ['bad', '無對應'],
    ['went', ''],
  ]);
  final other = item(701, 'We put off the vote.', [
    ['put off', '延後'],
  ], audio: 'b');
  final second = item(702, 'She will take over.', [
    ['take over', '接手'],
  ]);
  final third = item(703, 'They turn down the volume.', [
    ['turn down', '調小'],
  ]);
  final pool = vocabulary([first, other, second, third]);
  test(
    'same cue retains every distinct verified gloss and the original highlight',
    () {
      expect(first.notes.map((e) => e.term), [
        'put off',
        'the launch',
        'launch',
      ]);
      expect(first.story.lines.single.phrase, 'put off');
      expect(pool[1].matches('發射'), isTrue);
      expect(pool[0].matches('PUT OFF'), isTrue);
      expect(pool.map((e) => e.key).toSet(), hasLength(pool.length));
      expect(pool.first.key, startsWith('vocab/2026-12-22/'));
      expect(pool.first.key, isNot(contains('put off')));
    },
  );
  test('generic challenge instructions are not definitions and cross-format lookup checks word boundaries', () {
    final sample = item(708, 'On hold today.', [
      ['On hold', '對照原句中的「On hold」，再回到段落聽一次。'],
      ['today', 'today 指今天。'],
    ]);
    expect(sample.notes.single.term, 'today');
    final word = vocabulary([sample]).single;
    expect(word.gloss, '指今天。');
    final other = item(709, 'Not today!', [], audio: 'new');
    expect(
      furtherExample(word, [
        item(710, 'Not todayy!', [], audio: 'new'),
        other,
      ])?.article,
      other,
    );
  });
  test('one correct literal answer per cue and no duplicate prompt', () {
    final round = listeningRound(pool, pool, seed: 1);
    expect(round, hasLength(3));
    for (final q in round) {
      expect(q.options.toSet(), hasLength(3));
      expect(q.options.where(q.heard.hit.clip.line.english.contains), [
        q.heard.term,
      ]);
    }
    expect(
      listeningRound(pool.take(1).toList(), pool.take(2).toList(), seed: 1),
      isEmpty,
    );
  });
  test(
    'new audio requires independent usage evidence, otherwise retain original',
    () {
      final heard = parallelUse(pool.first, pool);
      expect(heard?.article.id, 701);
      final ambiguous = item(704, 'Many people are put off by it.', [
        ['put off', '使反感'],
      ], audio: 'c');
      final copy = item(705, 'We put off the vote.', [
        ['put off', '延後'],
      ]);
      final silent = item(
        706,
        'We put off the vote.',
        [
          ['put off', '延後'],
        ],
        audio: 'd',
        sound: false,
      );
      expect(
        parallelUse(pool.first, vocabulary([ambiguous, copy, silent])),
        isNull,
      );
      final q = listeningRound(
        [pool.first],
        pool,
        seed: 1,
        revisit: true,
      ).single;
      expect(q.heard.article.id, 701);
      expect(q.original.article.id, 700);
      expect(listeningRound(vocabulary([silent]), pool, seed: 1), isEmpty);
    },
  );
  test('misses enter review, success schedules tomorrow, and removing a word clears its state', () {
    final c = ProviderContainer();
    addTearDown(c.dispose);
    final vm = c.read(editionProvider.notifier);
    final now = DateTime(2026, 12, 22, 23, 58);
    final k = pool.first.key;
    vm.rateTerm(k, true, now);
    expect(c.read(editionProvider).saved, isEmpty);
    vm.rateTerm(k, false, now);
    expect(c.read(editionProvider).saved, contains(k));
    vm.rateTerm(k, true, now);
    expect(c.read(editionProvider).due(k, now), isFalse);
    expect(c.read(editionProvider).due(k, DateTime(2026, 12, 23)), isTrue);
    vm.bookmark(k);
    expect(c.read(editionProvider).reviewAfter, isEmpty);
    expect(c.read(editionProvider).saved, isEmpty);
  });
}
