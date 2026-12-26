/// Pure policy determining when to show the gentle inline rating prompt.
/// Shown only after a learner builds a 5-day streak and completes today's goal.
const kRatingPromptMinStreakDays = 5;
const kRatingPromptCooldownDays = 90;

bool shouldShowRatingPrompt({
  required int streakDays,
  required bool completedToday,
  required bool permanentlyDismissed,
  required int? lastPromptedAtMs,
  required DateTime now,
}) {
  if (permanentlyDismissed) return false;
  if (!completedToday || streakDays < kRatingPromptMinStreakDays) return false;
  if (lastPromptedAtMs == null) return true;
  final elapsedMs = now.millisecondsSinceEpoch - lastPromptedAtMs;
  return elapsedMs >=
      const Duration(days: kRatingPromptCooldownDays).inMilliseconds;
}
