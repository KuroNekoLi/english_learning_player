import 'package:english_learning_player/features/review/domain/fsrs_scheduler.dart';
import 'package:english_learning_player/features/review/domain/review_models.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  const scheduler = FsrsScheduler();
  final t0 = DateTime.utc(2026, 12, 26, 8, 15);

  test('new card ratings produce strictly increasing stability and intervals', () {
    final init = FsrsCardState.initial(dueAtMs: t0.millisecondsSinceEpoch);
    final again = scheduler.review(init, FsrsRating.again, t0);
    final hard = scheduler.review(init, FsrsRating.hard, t0);
    final good = scheduler.review(init, FsrsRating.good, t0);
    final easy = scheduler.review(init, FsrsRating.easy, t0);

    expect(again.stability < hard.stability, isTrue);
    expect(hard.stability < good.stability, isTrue);
    expect(good.stability < easy.stability, isTrue);
    expect(again.dueAtMs < hard.dueAtMs, isTrue);
    expect(hard.dueAtMs < good.dueAtMs, isTrue);
    expect(good.dueAtMs < easy.dueAtMs, isTrue);
    expect(again.lapses, 1);
    expect(good.stage, FsrsCardStage.review);
    expect(
      scheduler.previewIntervalLabel(init, FsrsRating.again, t0),
      '10 分鐘',
    );
    expect(
      scheduler.previewIntervalLabel(init, FsrsRating.hard, t0),
      '15 分鐘',
    );
  });

  test('repeated recalls grow stability while lapse shrinks stability and increments lapses', () {
    var state = FsrsCardState.initial(dueAtMs: t0.millisecondsSinceEpoch);
    var now = t0;
    state = scheduler.review(state, FsrsRating.good, now);
    final firstStability = state.stability;

    now = DateTime.fromMillisecondsSinceEpoch(state.dueAtMs);
    state = scheduler.review(state, FsrsRating.good, now);
    expect(state.stability > firstStability, isTrue);
    expect(state.difficulty >= 1.0 && state.difficulty <= 10.0, isTrue);

    final beforeLapse = state.stability;
    now = DateTime.fromMillisecondsSinceEpoch(state.dueAtMs);
    final lapsed = scheduler.review(state, FsrsRating.again, now);
    expect(lapsed.lapses, 1);
    expect(lapsed.stability <= beforeLapse, isTrue);
    expect(lapsed.stage, FsrsCardStage.relearning);
  });

  test('replayLogsForCard deduplicates logIds and converges regardless of input order', () {
    final l1 = ReviewLogEntry(
      logId: '11111111-1111-1111-1111-111111111111',
      cardId: 'c' * 64,
      rating: FsrsRating.good,
      contextType: 'vocab_recall',
      assisted: false,
      slowed: false,
      reviewedAtMs: t0.millisecondsSinceEpoch,
    );
    final l2 = ReviewLogEntry(
      logId: '22222222-2222-2222-2222-222222222222',
      cardId: 'c' * 64,
      rating: FsrsRating.easy,
      contextType: 'revisit_new',
      assisted: false,
      slowed: false,
      reviewedAtMs: t0.add(const Duration(days: 3)).millisecondsSinceEpoch,
    );
    final forward = replayLogsForCard([l1, l2]);
    final reversedWithDup = replayLogsForCard([l2, l1, l2]);
    expect(forward.toJson(), reversedWithDup.toJson());
    expect(forward.reps, 2);
  });

  test('computeHabitStreak bridges 1 missed day per ISO week via automatic freeze', () {
    final days = <String, DailyHabitActivity>{
      '2026-12-23': const DailyHabitActivity(
        localDay: '2026-12-23',
        listeningSeconds: 300,
      ),
      // 2026-12-24 missed -> automatic weekly freeze bridges it!
      '2026-12-25': const DailyHabitActivity(
        localDay: '2026-12-25',
        reviewsDone: 3,
        articlesDone: 1,
      ),
      '2026-12-26': const DailyHabitActivity(
        localDay: '2026-12-26',
        listeningSeconds: 360,
      ),
    };
    final summary = computeHabitStreak(days, DateTime(2026, 12, 26, 9));
    expect(summary.completedToday, isTrue);
    expect(summary.streakDays, 3);
    expect(summary.freezeUsedThisWeek, isTrue);
  });

  test('computeHabitStreak breaks when two days are missed in the same week', () {
    final days = <String, DailyHabitActivity>{
      '2026-12-22': const DailyHabitActivity(
        localDay: '2026-12-22',
        listeningSeconds: 300,
      ),
      // 2026-12-23 and 2026-12-24 both missed
      '2026-12-25': const DailyHabitActivity(
        localDay: '2026-12-25',
        listeningSeconds: 300,
      ),
      '2026-12-26': const DailyHabitActivity(
        localDay: '2026-12-26',
        listeningSeconds: 300,
      ),
    };
    final summary = computeHabitStreak(days, DateTime(2026, 12, 26, 9));
    expect(summary.streakDays, 2);
  });
}
