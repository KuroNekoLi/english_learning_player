import 'dart:math' as math;

/// Rating submitted after actively recalling a review card.
enum FsrsRating {
  again(1, '忘記'),
  hard(2, '困難'),
  good(3, '記得'),
  easy(4, '簡單');

  const FsrsRating(this.value, this.label);
  final int value;
  final String label;

  static FsrsRating fromValue(int value) => switch (value) {
    1 => FsrsRating.again,
    2 => FsrsRating.hard,
    4 => FsrsRating.easy,
    _ => FsrsRating.good,
  };
}

enum FsrsCardStage {
  newCard('new'),
  learning('learning'),
  review('review'),
  relearning('relearning');

  const FsrsCardStage(this.wire);
  final String wire;

  static FsrsCardStage fromWire(String? wire) => switch (wire) {
    'learning' => FsrsCardStage.learning,
    'review' => FsrsCardStage.review,
    'relearning' => FsrsCardStage.relearning,
    _ => FsrsCardStage.newCard,
  };
}

/// Immutable memory state for a single FSRS-5 card.
final class FsrsCardState {
  const FsrsCardState({
    required this.stability,
    required this.difficulty,
    required this.reps,
    required this.lapses,
    required this.stage,
    required this.dueAtMs,
    this.lastReviewMs,
  });

  factory FsrsCardState.initial({int dueAtMs = 0}) => FsrsCardState(
    stability: 0,
    difficulty: 0,
    reps: 0,
    lapses: 0,
    stage: FsrsCardStage.newCard,
    dueAtMs: dueAtMs,
  );

  final double stability;
  final double difficulty;
  final int reps;
  final int lapses;
  final FsrsCardStage stage;
  final int dueAtMs;
  final int? lastReviewMs;

  bool isDueAt(DateTime now) => dueAtMs <= now.millisecondsSinceEpoch;

  bool get isMastered => stage == FsrsCardStage.review && stability >= 14.0;

  Map<String, dynamic> toJson() => {
    's': stability,
    'd': difficulty,
    'r': reps,
    'l': lapses,
    'g': stage.wire,
    'due': dueAtMs,
    if (lastReviewMs != null) 'last': lastReviewMs,
  };

  static FsrsCardState fromJson(Map<String, dynamic> raw) {
    final s = (raw['s'] as num?)?.toDouble() ?? 0;
    final d = (raw['d'] as num?)?.toDouble() ?? 0;
    final r = (raw['r'] as num?)?.toInt() ?? 0;
    final l = (raw['l'] as num?)?.toInt() ?? 0;
    final due = (raw['due'] as num?)?.toInt() ?? 0;
    final last = (raw['last'] as num?)?.toInt();
    return FsrsCardState(
      stability: s.isFinite && s >= 0 ? s : 0,
      difficulty: d.isFinite && d >= 0 ? d.clamp(0.0, 10.0) : 0,
      reps: r < 0 ? 0 : r,
      lapses: l < 0 ? 0 : l,
      stage: FsrsCardStage.fromWire(raw['g'] as String?),
      dueAtMs: due,
      lastReviewMs: last,
    );
  }
}

/// Pure Dart implementation of the FSRS-5 spaced repetition scheduler.
/// Uses the official 19 default weights and avoids external black-box packages.
final class FsrsScheduler {
  const FsrsScheduler({
    this.weights = defaultWeights,
    this.desiredRetention = 0.90,
    this.maxIntervalDays = 36500,
  });

  static const List<double> defaultWeights = [
    0.40255,
    1.18385,
    3.173,
    15.69105,
    7.1949,
    0.5345,
    1.4604,
    0.0046,
    1.54575,
    0.1192,
    1.01925,
    1.9395,
    0.11,
    0.29605,
    2.2698,
    0.2315,
    2.9898,
    0.51655,
    0.6621,
  ];

  static const _decay = -0.5;
  static const _factor = 19.0 / 81.0;

  final List<double> weights;
  final double desiredRetention;
  final int maxIntervalDays;

  double retrievability(double elapsedDays, double stability) {
    if (stability <= 0) return 0;
    return math.pow(1.0 + _factor * (elapsedDays / stability), _decay)
        .toDouble();
  }

  int _nextIntervalDays(double stability) {
    final safeRetention = desiredRetention.clamp(0.70, 0.98);
    final raw =
        (stability / _factor) * (math.pow(safeRetention, 1.0 / _decay) - 1.0);
    return raw.round().clamp(1, maxIntervalDays);
  }

  double _initialStability(FsrsRating rating) =>
      math.max(0.1, weights[rating.value - 1]);

  double _initialDifficulty(FsrsRating rating) =>
      (weights[4] - math.exp(weights[5] * (rating.value - 1)) + 1.0)
          .clamp(1.0, 10.0);

  double _nextDifficulty(double currentD, FsrsRating rating) {
    final d0Easy = _initialDifficulty(FsrsRating.easy);
    final delta = -weights[6] * (rating.value - 3);
    final linearDamping = currentD + delta * ((10.0 - currentD) / 9.0);
    final reverted = weights[7] * d0Easy + (1.0 - weights[7]) * linearDamping;
    return reverted.clamp(1.0, 10.0);
  }

  double _shortTermStability(double s, FsrsRating rating) =>
      math.max(0.1, s * math.exp(weights[17] * (rating.value - 3 + weights[18])));

  double _recallStability(
    double d,
    double s,
    double r,
    FsrsRating rating,
  ) {
    final hardPenalty = rating == FsrsRating.hard ? weights[15] : 1.0;
    final easyBonus = rating == FsrsRating.easy ? weights[16] : 1.0;
    final gain =
        math.exp(weights[8]) *
        (11.0 - d) *
        math.pow(s, -weights[9]) *
        (math.exp((1.0 - r) * weights[10]) - 1.0) *
        hardPenalty *
        easyBonus;
    return math.max(0.1, s * (1.0 + gain));
  }

  double _forgetStability(double d, double s, double r) {
    final val =
        weights[11] *
        math.pow(d, -weights[12]) *
        (math.pow(s + 1.0, weights[13]) - 1.0) *
        math.exp((1.0 - r) * weights[14]);
    return math.min(s, math.max(0.1, val));
  }

  FsrsCardState review(
    FsrsCardState current,
    FsrsRating rating,
    DateTime now,
  ) {
    final nowMs = now.millisecondsSinceEpoch;
    final reps = current.reps + 1;
    final isNew = current.stage == FsrsCardStage.newCard || current.stability <= 0;

    if (isNew) {
      final s = _initialStability(rating);
      final d = _initialDifficulty(rating);
      final (stage, dueMs) = switch (rating) {
        FsrsRating.again => (FsrsCardStage.learning, nowMs + 10 * 60 * 1000),
        FsrsRating.hard => (FsrsCardStage.learning, nowMs + 15 * 60 * 1000),
        FsrsRating.good => (
          FsrsCardStage.review,
          nowMs + _nextIntervalDays(s) * Duration.millisecondsPerDay,
        ),
        FsrsRating.easy => (
          FsrsCardStage.review,
          nowMs + _nextIntervalDays(s) * Duration.millisecondsPerDay,
        ),
      };
      return FsrsCardState(
        stability: s,
        difficulty: d,
        reps: reps,
        lapses: current.lapses + (rating == FsrsRating.again ? 1 : 0),
        stage: stage,
        lastReviewMs: nowMs,
        dueAtMs: dueMs,
      );
    }

    final elapsedDays = current.lastReviewMs == null
        ? 0.0
        : math.max(0.0, (nowMs - current.lastReviewMs!) / Duration.millisecondsPerDay);
    final d = _nextDifficulty(current.difficulty, rating);

    if (elapsedDays < 1.0 && current.stage != FsrsCardStage.review) {
      final s = _shortTermStability(current.stability, rating);
      final (stage, dueMs) = switch (rating) {
        FsrsRating.again => (FsrsCardStage.relearning, nowMs + 10 * 60 * 1000),
        FsrsRating.hard => (FsrsCardStage.learning, nowMs + 15 * 60 * 1000),
        _ => (
          FsrsCardStage.review,
          nowMs + _nextIntervalDays(s) * Duration.millisecondsPerDay,
        ),
      };
      return FsrsCardState(
        stability: s,
        difficulty: d,
        reps: reps,
        lapses: current.lapses + (rating == FsrsRating.again ? 1 : 0),
        stage: stage,
        lastReviewMs: nowMs,
        dueAtMs: dueMs,
      );
    }

    final r = retrievability(elapsedDays, current.stability);
    if (rating == FsrsRating.again) {
      final s = _forgetStability(d, current.stability, r);
      return FsrsCardState(
        stability: s,
        difficulty: d,
        reps: reps,
        lapses: current.lapses + 1,
        stage: FsrsCardStage.relearning,
        lastReviewMs: nowMs,
        dueAtMs: nowMs + 10 * 60 * 1000,
      );
    }

    final s = _recallStability(d, current.stability, r, rating);
    final days = _nextIntervalDays(s);
    return FsrsCardState(
      stability: s,
      difficulty: d,
      reps: reps,
      lapses: current.lapses,
      stage: FsrsCardStage.review,
      lastReviewMs: nowMs,
      dueAtMs: nowMs + days * Duration.millisecondsPerDay,
    );
  }

  String previewIntervalLabel(
    FsrsCardState current,
    FsrsRating rating,
    DateTime now,
  ) {
    final next = review(current, rating, now);
    final diffMs = math.max(0, next.dueAtMs - now.millisecondsSinceEpoch);
    if (diffMs < Duration.millisecondsPerHour) {
      final mins = (diffMs / Duration.millisecondsPerMinute).round().clamp(1, 59);
      return '$mins 分鐘';
    }
    final days = (diffMs / Duration.millisecondsPerDay).round().clamp(1, maxIntervalDays);
    if (days >= 365) {
      final years = (days / 365).toStringAsFixed(days % 365 < 36 ? 0 : 1);
      return '$years 年';
    }
    if (days >= 30) {
      final months = (days / 30).round();
      return '$months 個月';
    }
    return '$days 天';
  }
}
