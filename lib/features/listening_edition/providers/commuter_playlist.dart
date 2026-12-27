import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/account/account_scope_providers.dart';
import '../domain/daily_catalog.dart';
import '../domain/listening_picks.dart';
import '../domain/news_catalog.dart';

int estimateEntrySeconds(DailyEntry entry) {
  final ends = entry.article?.ends;
  final ms = entry.material?.durationMs ?? 0;
  final last = ends == null || ends.isEmpty ? 0 : ends.last;
  final length = ms > last ? ms : last;
  return length > 0 ? (length / 1000).ceil() : 0;
}

int estimateQueueMinutes(List<DailyEntry> queue) {
  if (queue.isEmpty) return 0;
  final totalSec = queue.fold<int>(
    0,
    (sum, e) => sum + estimateEntrySeconds(e),
  );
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

  final targetSec = targetMinutes.clamp(1, 15) * 60;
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

  // A full recording must fit, including the first. Never pad a news
  // queue with an unrelated conversation. Linked clips live in the lesson.
  final queue = <DailyEntry>[];
  var remaining = targetSec;
  void fill(Iterable<DailyEntry> entries) {
    for (final item in entries) {
      if (queue.length >= maxItems) break;
      final seconds = estimateEntrySeconds(item);
      if (seconds <= 0 || seconds > remaining) continue;
      queue.add(item);
      remaining -= seconds;
    }
  }

  if (signedIn) fill(news);
  if (queue.isEmpty) fill(podcasts);
  return List.unmodifiable(queue);
}

class CommuterQueueState {
  const CommuterQueueState({
    this.items = const [],
    this.currentIndex = 0,
    this.active = false,
  });

  final List<DailyEntry> items;
  final int currentIndex;
  final bool active;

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
    if (!state.hasNext) {
      stop();
      return null;
    }
    final next = state.currentIndex + 1;
    state = CommuterQueueState(
      items: state.items,
      currentIndex: next,
      active: true,
    );
    return state.items[next];
  }

  void stop() {
    if (!state.active) return;
    state = const CommuterQueueState();
  }
}
