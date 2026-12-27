import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/analytics/analytics_service.dart';
import '../../core/db/account_database_providers.dart';
import '../../core/account/account_scope_providers.dart';
import '../auth/data/firebase_identity_session.dart';
import '../auth/firebase_session_controller.dart';
import '../dictionary/dictionary_dependencies.dart';
import '../listening_edition/providers/edition_view_model.dart';
import '../../core/audio/audio_engine_provider.dart';
import 'domain/listening_meter.dart';
import '../listening_edition/providers/news_view_model.dart';
import '../sync/data/firebase_sync_session_native.dart'
    if (dart.library.js_interop) '../sync/data/firebase_sync_session_web.dart'
    as platform;
import 'data/review_repository.dart';
import 'domain/fsrs_scheduler.dart';
import 'domain/review_models.dart';
import 'services/review_cloud_sync.dart';
import 'services/review_legacy_backfill.dart';

// Own the subscription independently of dashboard rebuilds and page changes.
final listeningProgressProvider = Provider.autoDispose<void>((ref) {
  ref.watch(accountScopeProvider);
  final meter = ListeningMeter();
  final clock = Stopwatch()..start();
  final sub = ref.watch(audioEngineProvider).snapshots.listen((event) {
    final delta = meter.sample(event, clock.elapsedMilliseconds);
    if (delta == null || !ref.mounted) return;
    unawaited(
      ref
          .read(reviewDashboardProvider.notifier)
          .recordListening(
            addSeconds: delta.seconds,
            articleCompleted: delta.finished,
          ),
    );
  });
  ref.onDispose(() => unawaited(sub.cancel()));
});

final class ReviewDashboardState {
  const ReviewDashboardState({
    this.totalCards = 0,
    this.masteredCards = 0,
    this.dueQueue = const [],
    this.streak = const HabitStreakSummary(
      streakDays: 0,
      completedToday: false,
      freezeUsedThisWeek: false,
      today: DailyHabitActivity(localDay: ''),
    ),
    this.weeklyAccuracy,
    this.syncStatus,
  });

  final int totalCards;
  final int masteredCards;
  final List<ReviewCard> dueQueue;
  final HabitStreakSummary streak;
  final double? weeklyAccuracy;
  final String? syncStatus;

  int get dueCount => dueQueue.length;
  int get estimatedMinutes => (dueCount * 0.4).ceil().clamp(1, 15);
}

final _reviewSyncSessionProvider = Provider<FirebaseIdentitySession?>(
  (ref) => platform.watchSyncSession(ref),
);

final reviewRepositoryProvider = FutureProvider<ReviewRepository>((ref) async {
  final scope = ref.watch(accountScopeProvider);
  final db = await ref.watch(localDatabaseProvider.future);
  return ReviewRepository(db, ownerId: scope.ownerId);
});

final reviewDashboardProvider =
    AsyncNotifierProvider<ReviewDashboardNotifier, ReviewDashboardState>(
      ReviewDashboardNotifier.new,
    );

final class ReviewDashboardNotifier
    extends AsyncNotifier<ReviewDashboardState> {
  String? _syncStatus;

  @override
  Future<ReviewDashboardState> build() async {
    final scope = ref.watch(accountScopeProvider);
    final repo = await ref.watch(reviewRepositoryProvider.future);
    final journal = ref.watch(editionProvider);
    final articles = ref.watch(newsProvider).asData?.value ?? const [];
    final wordBank =
        ref.watch(savedDictionaryWordsProvider).asData?.value ?? const [];
    final now = DateTime.now();
    await backfillLegacyReviewCards(
      repository: repo,
      journal: journal,
      articles: articles,
      wordBank: wordBank,
      now: now,
    );
    if (ref.read(accountScopeProvider).ownerId != scope.ownerId) {
      return const ReviewDashboardState();
    }
    return _snapshot(repo, journal.dailyMinutesGoal, now);
  }

  Future<ReviewDashboardState> _snapshot(
    ReviewRepository repo,
    int goalMinutes,
    DateTime now,
  ) async {
    final all = await repo.listCards();
    final due = await repo.dueCards(now);
    final days = await repo.recentHabitDays();
    final logs = await repo.listLogs(limit: 120);
    final weekAgo = now
        .subtract(const Duration(days: 7))
        .millisecondsSinceEpoch;
    final weekLogs = logs.where((l) => l.reviewedAtMs >= weekAgo).toList();
    final accuracy = weekLogs.isEmpty
        ? null
        : weekLogs.where((l) => l.rating != FsrsRating.again).length /
              weekLogs.length;
    return ReviewDashboardState(
      totalCards: all.length,
      masteredCards: all.where((c) => c.fsrs.isMastered).length,
      dueQueue: due,
      streak: computeHabitStreak(days, now, defaultGoalMinutes: goalMinutes),
      weeklyAccuracy: accuracy,
      syncStatus: _syncStatus,
    );
  }

  Future<void> submitRating({
    required ReviewCard card,
    required FsrsRating rating,
    String contextType = 'vocab_recall',
    bool assisted = false,
    bool slowed = false,
  }) async {
    final scope = ref.read(accountScopeProvider);
    final repo = await ref.read(reviewRepositoryProvider.future);
    final journal = ref.read(editionProvider);
    final session = ref.read(_reviewSyncSessionProvider);
    final readOnly = session?.uid != null && scope.cloudUid != scope.ownerId;
    final prevDone = state.asData?.value.streak.completedToday ?? false;
    final now = DateTime.now();
    await repo.recordReview(
      card: card,
      rating: rating,
      now: now,
      contextType: contextType,
      assisted: assisted,
      slowed: slowed,
      goalMinutes: journal.dailyMinutesGoal,
      readOnly: readOnly,
    );
    await _emitDailyGoalIfNewlyCompleted(
      repo,
      journal.dailyMinutesGoal,
      now,
      prevDone,
    );
    ref.invalidateSelf();
    unawaited(syncNow());
  }

  Future<void> _emitDailyGoalIfNewlyCompleted(
    ReviewRepository repo,
    int goalMinutes,
    DateTime now,
    bool prevDone,
  ) async {
    if (prevDone) return;
    final days = await repo.recentHabitDays();
    final after = computeHabitStreak(
      days,
      now,
      defaultGoalMinutes: goalMinutes,
    );
    if (after.completedToday) {
      ref
          .read(analyticsServiceProvider)
          .record(AnalyticsEvent.dailyGoalComplete);
    }
  }

  Future<void> recordListening({
    required int addSeconds,
    bool articleCompleted = false,
  }) async {
    if (addSeconds <= 0 && !articleCompleted) return;
    final scope = ref.read(accountScopeProvider);
    final repo = await ref.read(reviewRepositoryProvider.future);
    if (!ref.mounted ||
        ref.read(accountScopeProvider).ownerId != scope.ownerId) {
      return;
    }
    final journal = ref.read(editionProvider);
    final session = ref.read(_reviewSyncSessionProvider);
    final readOnly = session?.uid != null && scope.cloudUid != scope.ownerId;
    final prevDone = state.asData?.value.streak.completedToday ?? false;
    final now = DateTime.now();
    await repo.recordListeningProgress(
      now: now,
      addSeconds: addSeconds,
      articleCompleted: articleCompleted,
      goalMinutes: journal.dailyMinutesGoal,
      readOnly: readOnly,
    );
    await _emitDailyGoalIfNewlyCompleted(
      repo,
      journal.dailyMinutesGoal,
      now,
      prevDone,
    );
    ref.invalidateSelf();
  }

  Future<void> syncNow() async {
    final scope = ref.read(accountScopeProvider);
    final session = ref.read(_reviewSyncSessionProvider);
    final endpoint = ref.read(platform.firebaseMediaEndpointProvider);
    if (session == null || endpoint == null || session.uid == null) return;
    final uid = session.uid!;
    final repo = await ref.read(reviewRepositoryProvider.future);
    final readOnly = scope.cloudUid != scope.ownerId;
    final syncer = ReviewCloudSync(
      endpoint: endpoint,
      session: session,
      http: ref.read(firebaseHttpProvider),
    );
    final res = await syncer.sync(
      repository: repo,
      uid: uid,
      readOnly: readOnly,
      isCurrent: () =>
          ref.mounted &&
          ref.read(accountScopeProvider).ownerId == scope.ownerId,
    );
    _syncStatus = res.available
        ? '已同步（${res.pushed}/${res.pulled}）'
        : '本機儲存中（雲端規則待啟用）';
    if (ref.mounted) {
      final journal = ref.read(editionProvider);
      state = AsyncData(
        await _snapshot(repo, journal.dailyMinutesGoal, DateTime.now()),
      );
    }
  }
}
