import 'package:english_learning_player/features/listening_edition/domain/news_catalog.dart';
import 'package:english_learning_player/features/listening_edition/providers/news_view_model.dart';
import 'package:english_learning_player/features/listening_edition/domain/vocabulary.dart';
import 'package:english_learning_player/features/review/domain/fsrs_scheduler.dart';
import 'package:english_learning_player/features/review/domain/review_models.dart';
import 'package:english_learning_player/features/review/review_providers.dart';
import 'package:english_learning_player/features/review/widgets/daily_habit_card.dart';
import 'package:english_learning_player/features/review/widgets/fsrs_review_page.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

class _StaticNewsCatalog extends NewsCatalog {
  _StaticNewsCatalog(this._articles);
  final List<Article> _articles;

  @override
  Future<List<Article>> build() async => _articles;
}

Article _playableArticle() => Article.parse({
  'id': 301,
  'materialId': 'bbc_fsrs_test',
  'editionId': '1' * 20,
  'issuedAt': '2026-12-26T00:00:00+08:00',
  'kind': 'news',
  'publisher': 'BBC',
  'sourceTitle': 'Confidence Report',
  'sound': true,
  'srt':
      '1\n00:00:00,000 --> 00:00:03,000\n'
      'Consumer confidence rose slightly.\n消費者信心小幅回升。\n',
  'notes': {
    '0': [
      ['Consumer confidence', '消費者信心'],
    ],
  },
  'cover': '',
  'audioSha256': 'a' * 64,
  'subtitleSha256': 'b' * 64,
  'name': 'Confidence Report',
}, shared: true);

void main() {
  testWidgets('DailyHabitCard renders progress, streak, and freeze label', (
    tester,
  ) async {
    var opened = false;
    const state = ReviewDashboardState(
      totalCards: 12,
      masteredCards: 4,
      streak: HabitStreakSummary(
        streakDays: 6,
        completedToday: true,
        freezeUsedThisWeek: true,
        today: DailyHabitActivity(
          localDay: '2026-12-26',
          listeningSeconds: 240,
          reviewsDone: 3,
          articlesDone: 1,
          goalMinutes: 5,
        ),
      ),
    );
    await tester.pumpWidget(
      ProviderScope(
        child: MaterialApp(
          home: Scaffold(
            body: DailyHabitCard(
              overrideState: state,
              onOpenReview: () => opened = true,
            ),
          ),
        ),
      ),
    );
    expect(find.text('今日目標已達成 · 連續 6 天 · 護盾保護中'), findsOneWidget);
    expect(find.textContaining('複習 3 張'), findsOneWidget);
    await tester.tap(find.text('複習紀錄'));
    expect(opened, isTrue);
  });

  testWidgets(
    'FsrsReviewPage labels TTS truthfully when no live original clip exists',
    (tester) async {
      final submitted = <(FsrsRating, bool, bool)>[];
      final card = ReviewCard(
        cardId: 'b' * 64,
        ownerId: 'alice',
        sourceKind: ReviewSourceKind.newsroomVocab,
        sourceKey: 'vocab/missing',
        term: 'consumer confidence',
        meaning: '消費者信心',
        englishSentence: 'Consumer confidence rose slightly.',
        chineseSentence: '消費者信心小幅回升。',
        hasOriginalAudio: true,
        fsrs: FsrsCardState.initial(),
        revision: 1,
        updatedAtMs: 1000,
        opId: '11111111-1111-1111-1111-111111111111',
      );
      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            newsProvider.overrideWith(() => _StaticNewsCatalog(const [])),
          ],
          child: MaterialApp(
            home: FsrsReviewPage(
              initialQueue: [card],
              onSubmit: (_, rating, assisted, slowed) async =>
                  submitted.add((rating, assisted, slowed)),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.text('consumer confidence'), findsOneWidget);
      expect(find.text('TTS 語音備援'), findsOneWidget);
      expect(find.text('朗讀發音 (TTS)'), findsOneWidget);
      expect(find.text('消費者信心'), findsNothing);

      await tester.tap(find.text('揭曉意思與翻譯'));
      await tester.pumpAndSettle();
      expect(find.text('消費者信心'), findsOneWidget);
      expect(find.text('忘記'), findsOneWidget);
      expect(find.text('記得'), findsOneWidget);

      await tester.tap(find.byKey(const ValueKey('fsrs-rate-good')));
      await tester.pumpAndSettle();
      expect(submitted, [(FsrsRating.good, true, false)]);
      expect(find.text('已完成 1 張記憶卡'), findsOneWidget);
    },
  );

  testWidgets(
    'FsrsReviewPage shows original clip and 0.8x slow buttons when live clip exists',
    (tester) async {
      final article = _playableArticle();
      final use = vocabulary([article]).single;
      final card = ReviewCard(
        cardId: 'c' * 64,
        ownerId: 'alice',
        sourceKind: ReviewSourceKind.newsroomVocab,
        sourceKey: use.key,
        term: use.term,
        meaning: use.gloss,
        englishSentence: use.hit.clip.line.english,
        chineseSentence: use.hit.clip.line.chinese,
        hasOriginalAudio: true,
        fsrs: FsrsCardState.initial(),
        revision: 1,
        updatedAtMs: 1000,
        opId: '22222222-2222-2222-2222-222222222222',
      );
      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            newsProvider.overrideWith(() => _StaticNewsCatalog([article])),
          ],
          child: MaterialApp(home: FsrsReviewPage(initialQueue: [card])),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.text('新聞原音'), findsOneWidget);
      expect(find.byKey(const ValueKey('fsrs-play-original')), findsOneWidget);
      expect(find.byKey(const ValueKey('fsrs-play-slow')), findsOneWidget);
    },
  );
}
