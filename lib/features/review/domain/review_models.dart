import 'dart:convert';

import 'package:crypto/crypto.dart';

import 'fsrs_scheduler.dart';

enum ReviewSourceKind {
  newsroomVocab('newsroom_vocab'),
  newsroomSentence('newsroom_sentence'),
  wordBank('word_bank');

  const ReviewSourceKind(this.wire);
  final String wire;

  static ReviewSourceKind fromWire(String? wire) => switch (wire) {
    'newsroom_sentence' => ReviewSourceKind.newsroomSentence,
    'word_bank' => ReviewSourceKind.wordBank,
    _ => ReviewSourceKind.newsroomVocab,
  };
}

String reviewCardId(ReviewSourceKind kind, String sourceKey) =>
    sha256.convert(utf8.encode('${kind.wire}\n$sourceKey')).toString();

String localDayKey(DateTime dt) {
  final l = dt.toLocal();
  return '${l.year.toString().padLeft(4, '0')}-'
      '${l.month.toString().padLeft(2, '0')}-'
      '${l.day.toString().padLeft(2, '0')}';
}

/// Unified review card backed by Newsroom vocab/sentences or WordBank entries.
final class ReviewCard {
  const ReviewCard({
    required this.cardId,
    required this.ownerId,
    required this.sourceKind,
    required this.sourceKey,
    required this.term,
    required this.meaning,
    required this.englishSentence,
    required this.chineseSentence,
    required this.fsrs,
    required this.revision,
    required this.updatedAtMs,
    required this.opId,
    this.materialId = '',
    this.cueStartMs,
    this.cueEndMs,
    this.hasOriginalAudio = false,
    this.archived = false,
  });

  final String cardId;
  final String ownerId;
  final ReviewSourceKind sourceKind;
  final String sourceKey;
  final String term;
  final String meaning;
  final String englishSentence;
  final String chineseSentence;
  final String materialId;
  final int? cueStartMs;
  final int? cueEndMs;
  final bool hasOriginalAudio;
  final FsrsCardState fsrs;
  final bool archived;
  final int revision;
  final int updatedAtMs;
  final String opId;

  ReviewCard copyWith({
    FsrsCardState? fsrs,
    bool? archived,
    int? revision,
    int? updatedAtMs,
    String? opId,
  }) => ReviewCard(
    cardId: cardId,
    ownerId: ownerId,
    sourceKind: sourceKind,
    sourceKey: sourceKey,
    term: term,
    meaning: meaning,
    englishSentence: englishSentence,
    chineseSentence: chineseSentence,
    materialId: materialId,
    cueStartMs: cueStartMs,
    cueEndMs: cueEndMs,
    hasOriginalAudio: hasOriginalAudio,
    fsrs: fsrs ?? this.fsrs,
    archived: archived ?? this.archived,
    revision: revision ?? this.revision,
    updatedAtMs: updatedAtMs ?? this.updatedAtMs,
    opId: opId ?? this.opId,
  );
}

/// Append-only review event; UUID `logId` guarantees idempotent multi-device merge.
final class ReviewLogEntry {
  const ReviewLogEntry({
    required this.logId,
    required this.cardId,
    required this.rating,
    required this.contextType,
    required this.assisted,
    required this.slowed,
    required this.reviewedAtMs,
    this.synced = false,
  });

  final String logId;
  final String cardId;
  final FsrsRating rating;
  final String contextType;
  final bool assisted;
  final bool slowed;
  final int reviewedAtMs;
  final bool synced;

  Map<String, dynamic> toJson() => {
    'logId': logId,
    'cardId': cardId,
    'rating': rating.value,
    'contextType': contextType,
    'assisted': assisted,
    'slowed': slowed,
    'reviewedAtMs': reviewedAtMs,
  };
}

/// Daily commuter habit summary merged monotonically across devices.
final class DailyHabitActivity {
  const DailyHabitActivity({
    required this.localDay,
    this.listeningSeconds = 0,
    this.reviewsDone = 0,
    this.articlesDone = 0,
    this.goalMinutes = 5,
    this.updatedAtMs = 0,
  });

  final String localDay;
  final int listeningSeconds;
  final int reviewsDone;
  final int articlesDone;
  final int goalMinutes;
  final int updatedAtMs;

  bool get goalCompleted =>
      listeningSeconds >= goalMinutes * 60 ||
      (reviewsDone >= 3 && articlesDone >= 1) ||
      reviewsDone >= 5;

  double get completionFraction {
    final listenFrac = (listeningSeconds / (goalMinutes.clamp(5, 15) * 60))
        .clamp(0.0, 1.0);
    final reviews = (reviewsDone / 5).clamp(0.0, 1.0);
    final combined = articlesDone > 0 ? (reviewsDone / 3).clamp(0.0, 1.0) : 0.0;
    final best = combined > reviews ? combined : reviews;
    return listenFrac > best ? listenFrac : best;
  }
}

final class HabitStreakSummary {
  const HabitStreakSummary({
    required this.streakDays,
    required this.completedToday,
    required this.freezeUsedThisWeek,
    required this.today,
  });

  final int streakDays;
  final bool completedToday;
  final bool freezeUsedThisWeek;
  final DailyHabitActivity today;
}

String _isoWeekKey(DateTime day) {
  final thursday = day.add(Duration(days: DateTime.thursday - day.weekday));
  final firstJan = DateTime(thursday.year, 1, 1);
  final week = ((thursday.difference(firstJan).inDays) ~/ 7) + 1;
  return '${thursday.year}-W${week.toString().padLeft(2, '0')}';
}

/// Computes the learner's active commuter streak, allowing 1 automatic
/// Commuter Streak Freeze per ISO calendar week so a single busy day does not
/// erase long-term momentum.
HabitStreakSummary computeHabitStreak(
  Map<String, DailyHabitActivity> byDay,
  DateTime now, {
  int defaultGoalMinutes = 5,
}) {
  final todayDate = DateTime(now.year, now.month, now.day);
  final todayKey = localDayKey(todayDate);
  final today =
      byDay[todayKey] ??
      DailyHabitActivity(localDay: todayKey, goalMinutes: defaultGoalMinutes);

  final freezeByWeek = <String>{};
  var streak = 0;
  var cursor = todayDate;
  if (!today.goalCompleted) {
    cursor = todayDate.subtract(const Duration(days: 1));
  }

  for (var i = 0; i < 365; i++) {
    final key = localDayKey(cursor);
    final activity = byDay[key];
    if (activity != null && activity.goalCompleted) {
      streak++;
      cursor = cursor.subtract(const Duration(days: 1));
      continue;
    }
    final week = _isoWeekKey(cursor);
    final prevDay =
        byDay[localDayKey(cursor.subtract(const Duration(days: 1)))];
    if (!freezeByWeek.contains(week) &&
        streak > 0 &&
        prevDay != null &&
        prevDay.goalCompleted) {
      freezeByWeek.add(week);
      cursor = cursor.subtract(const Duration(days: 1));
      continue;
    }
    break;
  }

  return HabitStreakSummary(
    streakDays: streak,
    completedToday: today.goalCompleted,
    freezeUsedThisWeek: freezeByWeek.contains(_isoWeekKey(todayDate)),
    today: today,
  );
}

/// Deterministically replays deduplicated logs to converge offline devices
/// onto the exact same FSRS-5 state without last-write-wins data loss.
FsrsCardState replayLogsForCard(
  List<ReviewLogEntry> logs, {
  FsrsScheduler scheduler = const FsrsScheduler(),
  int initialDueAtMs = 0,
}) {
  final seen = <String>{};
  final unique = <ReviewLogEntry>[];
  for (final log in logs) {
    if (seen.add(log.logId)) unique.add(log);
  }
  unique.sort((a, b) {
    final cmp = a.reviewedAtMs.compareTo(b.reviewedAtMs);
    return cmp != 0 ? cmp : a.logId.compareTo(b.logId);
  });

  var state = FsrsCardState.initial(dueAtMs: initialDueAtMs);
  for (final log in unique) {
    state = scheduler.review(
      state,
      log.rating,
      DateTime.fromMillisecondsSinceEpoch(log.reviewedAtMs),
    );
  }
  return state;
}
