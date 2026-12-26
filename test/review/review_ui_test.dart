import 'package:english_learning_player/features/review/domain/fsrs_scheduler.dart';
import 'package:english_learning_player/features/review/domain/review_models.dart';
import 'package:english_learning_player/features/review/review_providers.dart';
import 'package:english_learning_player/features/review/widgets/daily_habit_card.dart';
import 'package:english_learning_player/features/review/widgets/fsrs_review_page.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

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
    expect(find.text('今日 5 分鐘通勤任務'), findsOneWidget);
    expect(find.text('連續 6 天 · 護盾保護中'), findsOneWidget);
    await tester.tap(find.text('複習 3/3 詞'));
    expect(opened, isTrue);
  });

  testWidgets('FsrsReviewPage reveals answer, shows intervals, and completes queue', (
    tester,
  ) async {
    final submitted = <FsrsRating>[];
    final card = ReviewCard(
      cardId: 'b' * 64,
      ownerId: 'alice',
      sourceKind: ReviewSourceKind.newsroomVocab,
      sourceKey: 'vocab/1',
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
        child: MaterialApp(
          home: FsrsReviewPage(
            initialQueue: [card],
            onSubmit: (_, rating, _) async => submitted.add(rating),
          ),
        ),
      ),
    );
    expect(find.text('consumer confidence'), findsOneWidget);
    expect(find.text('新聞原音'), findsOneWidget);
    expect(find.text('消費者信心'), findsNothing);

    await tester.tap(find.text('揭曉意思與翻譯'));
    await tester.pumpAndSettle();
    expect(find.text('消費者信心'), findsOneWidget);
    expect(find.text('忘記'), findsOneWidget);
    expect(find.text('記得'), findsOneWidget);

    await tester.tap(find.byKey(const ValueKey('fsrs-rate-good')));
    await tester.pumpAndSettle();
    expect(submitted, [FsrsRating.good]);
    expect(find.text('已完成 1 張記憶卡'), findsOneWidget);
  });
}
