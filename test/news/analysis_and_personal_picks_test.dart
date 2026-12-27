import 'package:english_learning_player/features/listening_edition/providers/edition_view_model.dart';
import 'package:english_learning_player/features/listening_edition/domain/listening_picks.dart';
import 'package:english_learning_player/features/listening_edition/domain/news_catalog.dart';
import 'package:flutter_test/flutter_test.dart';

String _srtWithWords(
  int cueCount,
  int wordsPerCue,
  int cueMs, {
  bool withPivot = false,
}) {
  String fmt(int ms) {
    final h = (ms ~/ 3600000).toString().padLeft(2, '0');
    final m = ((ms % 3600000) ~/ 60000).toString().padLeft(2, '0');
    final s = ((ms % 60000) ~/ 1000).toString().padLeft(2, '0');
    final r = (ms % 1000).toString().padLeft(3, '0');
    return '$h:$m:$s,$r';
  }

  final buf = StringBuffer();
  for (var i = 0; i < cueCount; i++) {
    final start = i * cueMs;
    final end = start + cueMs;
    final prefix = withPivot && i == 1 ? 'However, ' : '';
    final en = '$prefix${List.filled(wordsPerCue, 'market').join(' ')} report.';
    if (i > 0) buf.write('\n\n');
    buf.write('${i + 1}\n${fmt(start)} --> ${fmt(end)}\n$en\n這是完整中文翻譯。');
  }
  return buf.toString();
}

Article _makeArticle({
  required int id,
  required String materialId,
  required int wpm,
  double meanWords = 12,
  int multiClause = 2,
  int assessed = 10,
  Map<String, dynamic>? overrideAnalysis,
  String issuedAt = '2026-12-23T00:00:00+08:00',
}) {
  final cueCount = 5;
  final cueMs = 6000;
  return Article.parse({
    'id': id,
    'materialId': materialId,
    'editionId': 'abcdef0123456789abcd',
    'audioSha256': 'a' * 64,
    'subtitleSha256': 'b' * 64,
    'issuedAt': issuedAt,
    'kind': 'news',
    'publisher': 'Bloomberg Television',
    'sourceTitle': 'Report $materialId',
    'name': 'Report $materialId',
    'cover': '',
    'sound': true,
    'srt': _srtWithWords(cueCount, 12, cueMs),
    'notes': <String, dynamic>{},
    'analysis':
        overrideAnalysis ??
        {
          'version': 1,
          'analyzer': 'elp-1',
          'voice': 'authentic',
          'pace': {'words': 60, 'spanMs': 30000, 'wpm': wpm, 'coverage': 0.95},
          'sentences': {
            'count': assessed,
            'meanWords': meanWords,
            'tokenRule': 'en-v1',
          },
          'vocabulary': {
            'lexicon': 'elp-core-v1',
            'total': 50,
            'bands': {
              'top1000': 35,
              'next2000': 10,
              'otherKnown': 0,
              'properNames': 2,
              'unknown': 3,
            },
          },
          'syntax': {
            'method': 'clause-proxy-v1',
            'multiClause': multiClause,
            'assessed': assessed,
          },
          'preview': {
            'firstCue': 1,
            'lastCue': 1,
            'startMs': 6000,
            'endMs': 12000,
          },
          'context': {
            'topics': ['利率'],
            'prerequisites': [
              {'textZh': '央行會透過利率調整來影響市場資金成本。', 'cue': 0},
            ],
          },
          'missing': <String, String>{},
        },
  });
}

List<FirstListenRecord> _historyForWpm(int wpm) => [
  for (var i = 0; i < 5; i++)
    FirstListenRecord(
      materialId: 'hist_$i',
      wpm: wpm + (i - 2) * 2,
      correct: true,
      assisted: false,
      slowed: false,
      replayed: false,
      contextType: 'news',
      atMs: 1700000000000 + i * 1000,
    ),
];

void main() {
  test(
    '120, 170 and 210 WPM listeners get different pools for identical words',
    () {
      final pool = [
        for (final w in [112, 135, 158, 183, 196])
          _makeArticle(id: w, materialId: 'm$w', wpm: w),
      ];
      PersonalRanking rank(int w) => personalRankNews(
        pool,
        Journal(personalRecommendations: true, firstListens: _historyForWpm(w)),
      );
      expect(rank(120).easy.single.profile.wpm, 112);
      expect(rank(170).easy.first.profile.wpm, 158);
      expect(rank(210).easy.first.profile.wpm, 196);
      expect(rank(120).stretch.every((r) => r.profile.wpm <= 162), isTrue);
      expect(rank(210).stretch, isEmpty);
      expect(rank(90).allFasterThanComfort, isTrue);
      expect(rank(90).easy.single.profile.wpm, 112);
    },
  );

  test('ArticleAnalysis parses V1 cleanly and ignores unknown versions or bad buckets', () {
    final valid = _makeArticle(id: 1, materialId: 'm1', wpm: 140);
    expect(valid.issue!.analysis?.pace?.wpm, 140);
    expect(valid.issue!.analysis?.vocabulary?.total, 50);
    expect(valid.issue!.analysis?.context?.prerequisites.first.cue, 0);

    final unknownVer = _makeArticle(
      id: 2,
      materialId: 'm2',
      wpm: 140,
      overrideAnalysis: {'version': 99, 'analyzer': 'future-x'},
    );
    expect(unknownVer.issue!.analysis, isNull);

    final badVocab = _makeArticle(
      id: 3,
      materialId: 'm3',
      wpm: 140,
      overrideAnalysis: {
        'version': 1,
        'analyzer': 'elp-1',
        'vocabulary': {
          'lexicon': 'elp-core-v1',
          'total': 999, // mismatch with sum
          'bands': {
            'top1000': 10,
            'next2000': 5,
            'otherKnown': 0,
            'properNames': 0,
            'unknown': 0,
          },
        },
      },
    );
    expect(badVocab.issue!.analysis?.vocabulary, isNull);
  });

  test('personalRankNews differs across Account A/B, off, cold-start, and flags all-faster batches', () {
    final pool = [
      _makeArticle(
        id: 10,
        materialId: 'slow',
        wpm: 118,
        meanWords: 9,
        multiClause: 1,
      ),
      _makeArticle(
        id: 11,
        materialId: 'mid',
        wpm: 142,
        meanWords: 12,
        multiClause: 2,
      ),
      _makeArticle(
        id: 12,
        materialId: 'stretch_a',
        wpm: 158,
        meanWords: 13,
        multiClause: 3,
      ),
      _makeArticle(
        id: 13,
        materialId: 'fast',
        wpm: 208,
        meanWords: 19,
        multiClause: 7,
      ),
    ];

    // Cold-start / disabled
    final off = personalRankNews(
      pool,
      const Journal(personalRecommendations: false),
    );
    expect(off.personalized, isFalse);

    final cold = personalRankNews(
      pool,
      Journal(
        personalRecommendations: true,
        firstListens: _historyForWpm(140).take(3).toList(),
      ),
    );
    expect(cold.personalized, isFalse);

    // Assisted/slowed/replayed attempts must NOT count as comfort samples
    final assistedOnly = personalRankNews(
      pool,
      Journal(
        personalRecommendations: true,
        firstListens: [
          for (var i = 0; i < 6; i++)
            FirstListenRecord(
              materialId: 'm_$i',
              wpm: 150,
              correct: true,
              assisted: i.isEven,
              slowed: i.isOdd,
              replayed: false,
              contextType: 'news',
              atMs: 1700000000000 + i,
            ),
        ],
      ),
    );
    expect(assistedOnly.personalized, isFalse);

    // Account A: comfort ~140 WPM -> stretch targets ~154 WPM (stretch_a), NOT 208 WPM
    final acctA = personalRankNews(
      pool,
      Journal(personalRecommendations: true, firstListens: _historyForWpm(140)),
    );
    expect(acctA.personalized, isTrue);
    expect(acctA.allFasterThanComfort, isFalse);
    expect(acctA.stretch.first.profile.article.issue!.materialId, 'stretch_a');
    expect(
      acctA.easy
          .map((r) => r.profile.article.id)
          .toSet()
          .intersection(acctA.stretch.map((r) => r.profile.article.id).toSet()),
      isEmpty,
    );

    // Account B: comfort ~105 WPM -> all articles in pool are faster than comfort
    final acctB = personalRankNews(
      pool,
      Journal(personalRecommendations: true, firstListens: _historyForWpm(105)),
    );
    expect(acctB.personalized, isTrue);
    expect(acctB.allFasterThanComfort, isTrue);
    expect(acctB.easy.first.reasons.first, contains('這批相對好跟上'));
  });
}
