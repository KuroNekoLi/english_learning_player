import 'package:english_learning_player/core/analytics/analytics_service.dart';
import 'package:english_learning_player/features/listening_edition/domain/edition.dart';
import 'package:english_learning_player/features/listening_edition/domain/news_catalog.dart';
import 'package:english_learning_player/features/listening_edition/presentation/widgets/share_card_sheet.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

Article _article({
  required String materialId,
  required bool podcast,
  required bool synthetic,
}) {
  const line = (
    english: 'Let us walk through the plan.',
    chinese: '我們來順過一次計畫。',
    phrase: 'walk through',
    note: '',
  );
  final story = Story(
    900,
    'Test Title',
    'Test Subtitle',
    'Podcast',
    'B1',
    'Teaser',
    const [line],
    (cue: 0, options: const ['a', 'b'], answer: 0, reason: 'reason'),
  );
  final issue = IssueInfo({
    'kind': podcast ? 'podcast' : 'news',
    'publisher': podcast ? 'ELP Original' : 'BBC',
    'sourceTitle': 'Test Source',
    'cover': '',
    'editionId': '1' * 20,
    'materialId': materialId,
    'audioSha256': 'a' * 64,
    'subtitleSha256': 'b' * 64,
    'issuedAt': '2026-12-26T00:00:00Z',
    'analysis': {
      'version': 1,
      'analyzer': 'test',
      'voice': synthetic ? 'synthetic' : 'authentic',
    },
  });
  return Article(story, const [0], const [5000], true, '', null, issue);
}

void main() {
  test('builds canonical share URIs respecting original vs news boundary', () {
    final orig = _article(
      materialId: 'orig_123',
      podcast: true,
      synthetic: true,
    );
    expect(
      buildArticleShareUri(orig, challenge: true).toString(),
      'https://english-learning-player-auth.web.app/#/challenge/orig_123?ref=share_challenge',
    );
    expect(
      buildArticleShareUri(orig, challenge: false).toString(),
      'https://english-learning-player-auth.web.app/#/podcast/orig_123?ref=share_podcast',
    );

    final news = _article(
      materialId: 'bbc_999',
      podcast: false,
      synthetic: false,
    );
    expect(
      buildArticleShareUri(news, challenge: true).toString(),
      'https://english-learning-player-auth.web.app/#/news/bbc_999?ref=share_news',
    );

    final caption = buildShareCaption(
      title: 'Coffee Deal',
      highlights: ['walk through — 順過一次'],
      url: Uri.parse(
        'https://english-learning-player-auth.web.app/#/challenge/orig_123',
      ),
      isPublicOriginal: true,
    );
    expect(caption, contains('免登入點開就能直接聽'));
    expect(caption, contains('walk through'));
  });

  testWidgets('copying share link fires analytics event', (tester) async {
    final events = <AnalyticsEvent>[];
    String? clipboardText;
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
      SystemChannels.platform,
      (call) async {
        if (call.method == 'Clipboard.setData') {
          clipboardText = (call.arguments as Map)['text'] as String?;
        }
        return null;
      },
    );
    addTearDown(
      () => tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
        SystemChannels.platform,
        null,
      ),
    );

    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          analyticsServiceProvider.overrideWithValue(
            AnalyticsService((e) async => events.add(e)),
          ),
        ],
        child: MaterialApp(
          home: Scaffold(
            body: Builder(
              builder: (context) => ElevatedButton(
                onPressed: () => showShareCardSheet(
                  context,
                  title: 'Morning Briefing',
                  subtitle: 'ELP Original · 02:00',
                  highlights: const ['cut corners — 偷工減料'],
                  shareUrl: Uri.parse(
                    'https://english-learning-player-auth.web.app/#/challenge/orig_1?ref=share_challenge',
                  ),
                  isPublicOriginal: true,
                ),
                child: const Text('OPEN'),
              ),
            ),
          ),
        ),
      ),
    );

    await tester.tap(find.text('OPEN'));
    await tester.pumpAndSettle();
    expect(find.text('免登入即可盲聽'), findsOneWidget);
    expect(find.textContaining('cut corners'), findsOneWidget);

    await tester.tap(find.text('複製挑戰連結'));
    await tester.pumpAndSettle();
    expect(
      clipboardText,
      'https://english-learning-player-auth.web.app/#/challenge/orig_1?ref=share_challenge',
    );
    expect(events, contains(AnalyticsEvent.shareLinkCopied));
  });
}
