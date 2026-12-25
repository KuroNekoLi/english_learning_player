import 'package:english_learning_player/features/listening_edition/edition_view_model.dart';
import 'package:english_learning_player/features/listening_edition/news/listening_picks.dart';
import 'package:english_learning_player/features/listening_edition/news/news_catalog.dart';
import 'package:english_learning_player/features/listening_edition/news/study_modes.dart';
import 'package:flutter_test/flutter_test.dart';

Article _news({
  required String materialId,
  String audioSha = '1111111111111111111111111111111111111111111111111111111111111111',
  String subSha = '2222222222222222222222222222222222222222222222222222222222222222',
  bool withContrast = true,
  bool withSpeakers = false,
}) {
  final line0 = withSpeakers
      ? 'HOST: Retailers raised prices earlier this year.'
      : 'Retailers faced higher delivery costs earlier this year.';
  final line1 = withContrast
      ? (withSpeakers
          ? 'GUEST: However, at the end of the day, customers decide what to buy.'
          : 'However, at the end of the day, customers decide what to buy.')
      : 'Customers bought groceries during the weekend.';
  final line2 = withSpeakers
      ? 'HOST: That explains why stores watch demand every month.'
      : 'Stores therefore watch demand closely every month.';
  final srt =
      '1\n00:00:00,000 --> 00:00:06,000\n$line0\n第一句中文。\n\n'
      '2\n00:00:06,000 --> 00:00:13,000\n$line1\n第二句中文。\n\n'
      '3\n00:00:13,000 --> 00:00:20,000\n$line2\n第三句中文。';
  return Article.parse({
    'id': 1001,
    'materialId': materialId,
    'editionId': 'abcdef0123456789abcd',
    'audioSha256': audioSha,
    'subtitleSha256': subSha,
    'issuedAt': '2026-12-23T00:00:00+08:00',
    'kind': 'news',
    'publisher': 'Bloomberg Television',
    'sourceTitle': 'Retail Costs',
    'name': 'Retail Costs',
    'cover': '',
    'sound': true,
    'srt': srt,
    'notes': {
      '1': [
        ['at the end of the day', '到頭來；歸根結底'],
      ],
    },
  });
}

Article _podcast({
  required String sourceMaterialId,
  required String sourceAudioSha,
  required String sourceSubSha,
  String? availableFrom,
}) {
  final srt =
      '1\n00:00:00,000 --> 00:00:06,000\nMAYA: Milk arrived late again this morning.\n牛奶今天早上又遲到了。\n\n'
      '2\n00:00:06,000 --> 00:00:12,000\nLEO: Because at the end of the day, regulars care about speed.\n因為說到底，熟客在乎速度。\n\n'
      '3\n00:00:12,000 --> 00:00:18,000\nMAYA: Let us try the local dairy farm Monday.\n週一來試試在地牧場吧。';
  return Article.parse({
    'id': 2002,
    'materialId': 'orig_cafe001',
    'editionId': '1234567890abcdef1234',
    'audioSha256': 'aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa',
    'subtitleSha256': 'bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb',
    'issuedAt': '2026-12-24T00:00:00+08:00',
    'kind': 'podcast',
    'publisher': 'ELP Original · 原創情境・合成語音',
    'sourceTitle': 'Morning Milk',
    'name': 'Morning Milk',
    'cover': '',
    'sound': true,
    'srt': srt,
    'notes': {
      '1': [
        ['at the end of the day', '到頭來；歸根結底'],
      ],
    },
    'reviewLinks': [
      {
        'sourceMaterialId': sourceMaterialId,
        'sourceAudioSha256': sourceAudioSha,
        'sourceSubtitleSha256': sourceSubSha,
        'sourceCue': 1,
        'targetCue': 1,
        'term': 'at the end of the day',
        'exactSpan': 'at the end of the day',
        'senseId': 'at_the_end_of_the_day.038afe686ead',
        'whySameUseZh': '兩邊都表示衡量一切之後的最終關鍵。',
        'scenarioZh': '咖啡店店長與採購討論牛奶供應商',
        'voiceKind': 'synthetic',
        'verified': true,
        'availableFrom': ?availableFrom,
      },
    ],
  });
}

void main() {
  test('matchVerifiedRevisit links real News -> Podcast and drops stale or future links', () {
    final news = _news(materialId: 'bbc_src1');
    final pod = _podcast(
      sourceMaterialId: 'bbc_src1',
      sourceAudioSha: news.issue!.audioSha256,
      sourceSubSha: news.issue!.subtitleSha256,
    );
    final seeds = <ReviewSeed>[
      (term: 'at the end of the day', original: (article: news, index: 1), sourceIds: const {}),
    ];

    final matches = matchVerifiedRevisit(seeds, [news, pod], now: DateTime.utc(2026, 12, 24));
    expect(matches, hasLength(1));
    expect(matches.first.hit.article.podcast, isTrue);
    expect(matches.first.link.isSynthetic, isTrue);
    expect(matches.first.original!.index, 1);

    // Changed source audio hash invalidates link immediately
    final changedNews = _news(materialId: 'bbc_src1', audioSha: '9' * 64);
    expect(
      matchVerifiedRevisit(seeds, [changedNews, pod], now: DateTime.utc(2026, 12, 24)),
      isEmpty,
    );

    // Deleted source invalidates link immediately
    expect(matchVerifiedRevisit(seeds, [pod], now: DateTime.utc(2026, 12, 24)), isEmpty);

    // Future D+1 link stays hidden before availableFrom
    final futurePod = _podcast(
      sourceMaterialId: 'bbc_src1',
      sourceAudioSha: news.issue!.audioSha256,
      sourceSubSha: news.issue!.subtitleSha256,
      availableFrom: '2026-12-25T00:00:00+08:00',
    );
    expect(
      matchVerifiedRevisit(seeds, [news, futurePod], now: DateTime.utc(2026, 12, 24)),
      isEmpty,
    );
  });

  test('FirstListenRecord separates revisit_new from comfort news baseline', () {
    final records = [
      for (var i = 0; i < 6; i++)
        FirstListenRecord(
          materialId: 'pod_$i',
          wpm: 140,
          correct: true,
          assisted: false,
          slowed: false,
          replayed: false,
          contextType: 'revisit_new',
          atMs: 1700000000000 + i,
        ),
    ];
    expect(ComfortBaseline.compute(records), isNull);
  });

  test('study modes ground contrast and speaker turns and omit when evidence is missing', () {
    final withBoth = _news(materialId: 'm1', withContrast: true, withSpeakers: true);
    final contrast = buildContextContrast(withBoth);
    expect(contrast, isNotNull);
    expect(contrast!.marker.toLowerCase(), 'however');
    expect(contrast.prevCue, 0);
    expect(contrast.nextCue, 2);

    final speakers = buildSpeakerContrast(withBoth);
    expect(speakers.map((s) => s.speaker).toList(), ['HOST', 'GUEST']);

    final plain = _news(materialId: 'm2', withContrast: false, withSpeakers: false);
    expect(buildContextContrast(plain), isNull);
    expect(buildSpeakerContrast(plain), isEmpty);
  });
}
