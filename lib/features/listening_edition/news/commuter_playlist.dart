import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/db/account_database_providers.dart';
import 'daily_catalog.dart';
import 'listening_picks.dart';
import 'news_catalog.dart';

int estimateEntrySeconds(DailyEntry entry) {
  final article = entry.article;
  if (article != null && article.ends.isNotEmpty) {
    return (article.ends.last / 1000).round().clamp(1, 3600);
  }
  final ms = entry.material?.durationMs;
  if (ms != null && ms > 0) return (ms / 1000).round().clamp(1, 3600);
  return 90;
}

int estimateQueueMinutes(List<DailyEntry> queue) {
  if (queue.isEmpty) return 0;
  final totalSec = queue.fold<int>(0, (sum, e) => sum + estimateEntrySeconds(e));
  return (totalSec / 60).ceil().clamp(1, 60);
}

bool _isPlayableEntry(DailyEntry entry) =>
    entry.article != null &&
    (entry.article!.playable || entry.material != null);

bool _isSyntheticPodcast(DailyEntry entry) =>
    entry.podcast && entry.article?.issue?.analysis?.isSynthetic == true;

/// Builds a daily commuter queue tailored to the learner's pace & time goal.
/// When unauthenticated, strictly includes ONLY playable Podcasts (preferring
/// verified synthetic originals).
List<DailyEntry> buildDailyCommuterQueue(
  List<DailyEntry> rows, {
  required bool signedIn,
  String paceGoal = 'balanced',
  int targetMinutes = 5,
  int maxItems = 4,
}) {
  final playable = rows.where(_isPlayableEntry).toList();
  if (playable.isEmpty || maxItems <= 0) return const [];

  if (!signedIn) {
    final podcasts = playable.where((e) => e.podcast).toList()
      ..sort((a, b) {
        final syn =
            (_isSyntheticPodcast(b) ? 1 : 0) - (_isSyntheticPodcast(a) ? 1 : 0);
        if (syn != 0) return syn;
        return (b.published?.millisecondsSinceEpoch ?? 0).compareTo(
          a.published?.millisecondsSinceEpoch ?? 0,
        );
      });
    return podcasts.take(2).toList(growable: false);
  }

  final news = playable.where((e) => !e.podcast).toList();
  final podcasts = playable.where((e) => e.podcast).toList()
    ..sort((a, b) {
      final syn =
          (_isSyntheticPodcast(b) ? 1 : 0) - (_isSyntheticPodcast(a) ? 1 : 0);
      if (syn != 0) return syn;
      return (b.published?.millisecondsSinceEpoch ?? 0).compareTo(
        a.published?.millisecondsSinceEpoch ?? 0,
      );
    });

  if (paceGoal == 'easy' || paceGoal == 'challenge') {
    int wpmOf(DailyEntry entry) {
      final article = entry.article!;
      return article.issue?.analysis?.pace?.wpm ??
          ListeningProfile.measure(article)?.wpm ??
          160;
    }

    news.sort((a, b) {
      final wa = wpmOf(a);
      final wb = wpmOf(b);
      return paceGoal == 'easy' ? wa.compareTo(wb) : wb.compareTo(wa);
    });
  }

  final targetSec = targetMinutes.clamp(5, 15) * 60;
  final queue = <DailyEntry>[];
  var elapsed = 0;

  // Lead with news reports matching the learner's pace, reserving a slot for
  // the latest contextual Podcast when available.
  final reservedPodcast = podcasts.firstOrNull;
  final newsLimit = reservedPodcast != null && maxItems > 1
      ? maxItems - 1
      : maxItems;
  for (final item in news) {
    if (queue.length >= newsLimit) break;
    final sec = estimateEntrySeconds(item);
    if (queue.isNotEmpty && elapsed + sec > targetSec + 90) break;
    queue.add(item);
    elapsed += sec;
  }
  if (reservedPodcast != null && queue.length < maxItems) {
    queue.add(reservedPodcast);
  }
  return List.unmodifiable(queue);
}

class CommuterQueueState {
  const CommuterQueueState({
    this.items = const [],
    this.currentIndex = 0,
    this.active = false,
    this.completedCount = 0,
    this.lastCompletedSeconds = 0,
  });

  final List<DailyEntry> items;
  final int currentIndex;
  final bool active;
  final int completedCount;
  final int lastCompletedSeconds;

  DailyEntry? get current =>
      active && currentIndex >= 0 && currentIndex < items.length
      ? items[currentIndex]
      : null;

  bool get hasNext => active && currentIndex + 1 < items.length;

  DailyEntry? get nextItem => hasNext ? items[currentIndex + 1] : null;

  bool matchesArticle(Article article) {
    final cur = current;
    if (cur == null) return false;
    final curMat = cur.article?.issue?.materialId ?? cur.material?.id;
    final mat = article.issue?.materialId;
    if (curMat != null && curMat.isNotEmpty && curMat == mat) return true;
    return cur.article?.id == article.id;
  }
}

final commuterQueueProvider =
    NotifierProvider<CommuterQueueNotifier, CommuterQueueState>(
      CommuterQueueNotifier.new,
    );

class CommuterQueueNotifier extends Notifier<CommuterQueueState> {
  @override
  CommuterQueueState build() {
    ref.listen(accountScopeProvider, (prev, next) {
      if (prev != null &&
          (prev.ownerId != next.ownerId || prev.cloudUid != next.cloudUid)) {
        state = const CommuterQueueState();
      }
    });
    return const CommuterQueueState();
  }

  void start(List<DailyEntry> items) {
    if (items.isEmpty) {
      state = const CommuterQueueState();
      return;
    }
    state = CommuterQueueState(
      items: List.unmodifiable(items),
      currentIndex: 0,
      active: true,
    );
  }

  DailyEntry? advance() {
    final finished = state.current;
    final finishedSec = finished == null ? 0 : estimateEntrySeconds(finished);
    final nextCount = state.completedCount + (finished == null ? 0 : 1);
    if (!state.hasNext) {
      state = CommuterQueueState(
        completedCount: nextCount,
        lastCompletedSeconds: finishedSec,
      );
      return null;
    }
    final next = state.currentIndex + 1;
    state = CommuterQueueState(
      items: state.items,
      currentIndex: next,
      active: true,
      completedCount: nextCount,
      lastCompletedSeconds: finishedSec,
    );
    return state.items[next];
  }

  void stop() {
    if (!state.active) return;
    state = const CommuterQueueState();
  }
}
