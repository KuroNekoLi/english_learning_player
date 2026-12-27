import 'package:english_learning_player/features/listening_edition/providers/edition_view_model.dart';
import 'package:english_learning_player/features/listening_edition/domain/listening_picks.dart';
import 'package:english_learning_player/features/listening_edition/domain/news_catalog.dart';
import 'package:english_learning_player/features/listening_edition/domain/vocabulary.dart';
import 'package:flutter_test/flutter_test.dart';

import 'issue_test.dart' show example;
import 'vocabulary_test.dart' show item;

Article report(
  int id, {
  int seconds = 5,
  int? span,
  bool sound = true,
  String kind = 'news',
  String sentence = 'We saw the new train arrive at the station today.',
}) {
  String time(int n) => "00:00:${n.toString().padLeft(2, '0')},000";
  final raw = example(id)
    ..remove('feature')
    ..addAll({
      'name': 'Report $id',
      'kind': kind,
      'sound': sound,
      'materialId': 'm-$id',
      'issuedAt': '2026-12-22T00:00:00Z',
      'editionId': '0123456789abcdef1234',
      'notes': <String, dynamic>{},
      'srt': [
        for (var i = 0; i < 6; i++)
          '${i + 1}\n${time(i * seconds)} --> ${time(i * seconds + (span ?? seconds))}\n$sentence\n新聞原句。',
      ].join('\n\n'),
    });
  return Article.parse(raw);
}

void main() {
  final slow = report(801), quick = report(802, seconds: 4);
  test(
    'pace uses timed English and sentences, never the Chinese translation',
    () {
      final p = ListeningProfile.measure(slow)!;
      expect(p.wpm, 120);
      expect(p.sentenceWords, 10);
      expect(p.sample.article, slow);
      expect(ListeningProfile.measure(quick)!.wpm, 150);
      expect(
        ListeningProfile.measure(
          report(
            803,
            sentence: 'We saw the new train. We saw the station today.',
          ),
        )!.sentenceWords,
        5,
      );
    },
  );
  test('ineligible and sparse captions do not receive labels', () {
    for (final a in [
      report(804, sound: false),
      report(805, kind: 'podcast'),
      report(806, span: 2),
      report(807, seconds: 3),
      report(808, sentence: 'Hello.'),
      report(809, sentence: 'We saw the new train arrive at the station today'),
    ]) {
      expect(ListeningProfile.measure(a), isNull, reason: a.story.title);
    }
  });
  test(
    'rankings split, dominant pace difference survives rare topic words',
    () {
      final rare = report(
        810,
        seconds: 7,
        sentence: 'Novel probes observe distant galaxies between clusters near dwarf stars.',
      );
      final ranked = rankNews([quick, report(811), slow, rare]);
      final easy = laneNews(ranked, ListeningLane.easy),
          hard = laneNews(ranked, ListeningLane.stretch);
      expect(easy.first.profile.article, rare);
      expect(hard.first.profile.article, quick);
      expect(easy.toSet().intersection(hard.toSet()), isEmpty);
      expect(easy.last.difficulty, lessThan(hard.last.difficulty));
      expect(laneNews(rankNews([slow]), ListeningLane.easy), isEmpty);
      expect(
        laneNews(rankNews([slow, report(812)]), ListeningLane.stretch),
        isEmpty,
      );
    },
  );
  final original = item(830, 'They put off the launch.', [
    ['put off', '延後'],
  ]);
  final other = item(831, 'We put off the vote.', [], audio: 'b');
  final use = WordUse(original, original.notes.single);
  test('only saved terms or annotated review sentences become seeds', () {
    expect(reviewSeeds([original], const Journal(), {}), isEmpty);
    for (final key in [use.key, use.hit.clip.key]) {
      final seeds = reviewSeeds([original], Journal(saved: {key}), {});
      expect(matchReview(seeds, [original, other]).single.hit.article, other);
    }
  });
  test('cold-start example requires a different recording and sentence', () {
    expect(
      firstPair(
        [original],
        [
          original,
          item(832, 'We put off voting.', []),
          item(833, 'They put off the launch!', [], audio: 'c'),
          item(834, 'They put offers in.', [], audio: 'd'),
        ],
      ),
      isNull,
    );
    expect(firstPair([original], [other])!.term, 'put off');
  });
  test(
    'dictionary excludes source, highlights the full word, ignores substrings',
    () {
      final seeds = reviewSeeds([], const Journal(), {
        'car': {'media-840'},
      });
      final target = item(842, 'A scar on a car.', []);
      final pair = matchReview(seeds, [
        item(840, 'A car.', []),
        item(841, 'The cars.', []),
        target,
      ]).single;
      expect(pair.hit.article, target);
      expect(pair.offset, 12);
      expect(pair.original, isNull);
    },
  );
}
