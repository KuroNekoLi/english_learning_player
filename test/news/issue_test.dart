import 'package:flutter_test/flutter_test.dart';
import 'package:english_learning_player/features/listening_edition/news/news_catalog.dart';
import 'package:english_learning_player/features/listening_edition/news/daily_page.dart';

Map<String, dynamic> example(int id) => {
  'id': id,
  'publisher': 'Radio',
  'sourceTitle': 'Original',
  'kind': 'news',
  'cover': '',
  'srt': '1\n00:00:02,300 --> 00:00:04,300\nOn hold.\n暫停。',
  'sound': true,
  'notes': {
    '0': [
      ['On hold', '暫停'],
    ],
  },
  'feature': {
    'title': 'Live $id',
    'zh': '現場',
    'section': '時事',
    'options': ['a', 'b', 'c'],
    'question': 'How?',
    'answer': 1,
    'why': 'source',
    'cue': 0,
    'anchor': 'On hold',
  },
};

void main() {
  test('The bundle controls titles, sources and time-accurate clips', () {
    final a = Article.parse(example(1035000928694537));
    expect(a.story.title, 'Live 1035000928694537');
    expect(a.publisher, 'Radio');
    expect(a.seconds, 2);
    expect(a.sampleIndex, 0);
    expect(a.story.clip(0).uri.path, endsWith('/1035000928694537-0.wav'));
    expect(a.imported, false);
  });
  test('Bad evidence cannot become a challenge', () {
    final m = example(888);
    m['feature']['anchor'] = 'absent';
    expect(() => Article.parse(m), throwsFormatException);
  });
  test(
    'Daily selections are stable today, use different sources and rotate',
    () {
      final list = List.generate(5, (i) => Article.parse(example(500 + i)));
      List<int> ids(int d, int h) => dailyPicks(
        list,
        DateTime(2026, 12, d, h),
      ).map((v) => v.article.id).toList();
      expect(ids(1, 0).toSet(), hasLength(3));
      expect(ids(1, 0), ids(1, 23));
      expect(ids(2, 0), isNot(ids(1, 23)));
      expect(dailyPicks([], DateTime.now()), isEmpty);
    },
  );
}
