import 'package:english_learning_player/features/review/domain/rating_prompt_policy.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  final now = DateTime.utc(2026, 12, 26, 12, 0);

  test('enforces 5-day streak, completed today, dismissal, and 90-day cooldown', () {
    expect(
      shouldShowRatingPrompt(
        streakDays: 4,
        completedToday: true,
        permanentlyDismissed: false,
        lastPromptedAtMs: null,
        now: now,
      ),
      isFalse,
    );
    expect(
      shouldShowRatingPrompt(
        streakDays: 6,
        completedToday: false,
        permanentlyDismissed: false,
        lastPromptedAtMs: null,
        now: now,
      ),
      isFalse,
    );
    expect(
      shouldShowRatingPrompt(
        streakDays: 5,
        completedToday: true,
        permanentlyDismissed: false,
        lastPromptedAtMs: null,
        now: now,
      ),
      isTrue,
    );
    expect(
      shouldShowRatingPrompt(
        streakDays: 10,
        completedToday: true,
        permanentlyDismissed: true,
        lastPromptedAtMs: null,
        now: now,
      ),
      isFalse,
    );
    expect(
      shouldShowRatingPrompt(
        streakDays: 10,
        completedToday: true,
        permanentlyDismissed: false,
        lastPromptedAtMs: now
            .subtract(const Duration(days: 89))
            .millisecondsSinceEpoch,
        now: now,
      ),
      isFalse,
    );
    expect(
      shouldShowRatingPrompt(
        streakDays: 10,
        completedToday: true,
        permanentlyDismissed: false,
        lastPromptedAtMs: now
            .subtract(const Duration(days: 90))
            .millisecondsSinceEpoch,
        now: now,
      ),
      isTrue,
    );
  });
}
