import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../../../../core/analytics/analytics_service.dart';
import '../../providers/edition_view_model.dart';
import '../widgets/edition_widgets.dart';
import '../reader/article_player_route.dart';
import '../../providers/commuter_playlist.dart';
import '../../domain/daily_catalog.dart';
import '../../domain/daily_lesson.dart';
import 'daily_lesson_page.dart';
import 'commuter_onboarding_card.dart';
import '../widgets/news_widgets.dart';
import '../../domain/news_catalog.dart';

/// Top hero action on `今日` giving both guests and signed-in commuters an
/// immediate zero-friction listening entry.
class CommuterHeroCard extends ConsumerWidget {
  const CommuterHeroCard({
    super.key,
    required this.rows,
    required this.signedIn,
    required this.onSignIn,
  });

  final List<DailyEntry> rows;
  final bool signedIn;
  final VoidCallback onSignIn;

  void _startQueue(
    BuildContext context,
    WidgetRef ref,
    List<DailyEntry> queue,
  ) {
    if (queue.isEmpty) return;
    if (!signedIn) {
      ref.read(analyticsServiceProvider).record(AnalyticsEvent.guestPlayStart);
    }
    final first = queue.first;
    final article = first.article;
    if (article == null) return;
    ref.read(commuterQueueProvider.notifier).start(queue);
    openArticlePlayer(
      context,
      ref,
      article,
      material: first.material,
      autoplay: true,
    );
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final journal = ref.watch(editionProvider);
    final queue = buildDailyCommuterQueue(
      rows,
      signedIn: signedIn,
      paceGoal: journal.paceGoal,
      targetMinutes: journal.dailyMinutesGoal,
    );
    final plan = dailyLesson(
      rows.map((e) => e.article).whereType<Article>().toList(),
      signedIn: signedIn,
      pace: journal.paceGoal,
      minutes: journal.dailyMinutesGoal,
    );
    final first = plan.firstOrNull;
    final article = first?.scene.article ?? queue.firstOrNull?.article;
    if (article == null) {
      return Padding(
        padding: const EdgeInsets.symmetric(vertical: 16),
        child: signedIn
            ? Text('暫無符合時間的短篇，請從下方選一則新聞。', style: context.meta)
            : Align(
                alignment: Alignment.centerLeft,
                child: ActionButton('登入聽新聞', Icons.login_rounded, onSignIn),
              ),
      );
    }
    final news = first?.news?.article;
    final seconds = plan.fold<int>(0, (n, m) => n + momentSeconds(m));
    final paired = news != null;
    final heading = paired
        ? '從新聞到生活'
        : article.podcast
        ? '情境聽力'
        : '新聞聽力';
    final duration = plan.isEmpty
        ? '約 ${estimateQueueMinutes(queue)} 分鐘'
        : '${plan.length} 句　·　約 ${(seconds / 60).ceil()} 分鐘';
    final cover = news ?? article;
    void begin() {
      if (plan.isEmpty) {
        _startQueue(context, ref, queue);
        return;
      }
      if (!signedIn) {
        ref
            .read(analyticsServiceProvider)
            .record(AnalyticsEvent.guestPlayStart);
      }
      ref.read(commuterQueueProvider.notifier).stop();
      pushNews(context, ref, DailyLessonPage(plan));
    }

    final copy = Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Overline('$heading  ·  $duration'),
        const SizedBox(height: 14),
        Text(
          article.story.title,
          style: context
              .serif(
                context.largeType || MediaQuery.sizeOf(context).width < 360
                    ? 26
                    : 30,
                height: 1.24,
              )
              .copyWith(fontWeight: FontWeight.w600),
        ),
        if (first != null) ...[
          const SizedBox(height: 10),
          Text(
            paired
                ? '先聽 ${news.publisher} 原音，再聽對話。你能認出同一個說法嗎？'
                : '先不看字幕，聽聽這句話在說什麼。',
            style: context.meta.copyWith(fontSize: 16, height: 1.55),
          ),
          const SizedBox(height: 14),
          Text(
            first.phrase,
            style: context
                .serif(23, height: 1.3)
                .copyWith(
                  fontStyle: FontStyle.italic,
                  color: context.ink.primary,
                ),
          ),
        ],
        const SizedBox(height: 20),
        Wrap(
          spacing: 12,
          runSpacing: 6,
          crossAxisAlignment: WrapCrossAlignment.center,
          children: [
            ActionButton(
              plan.isEmpty
                  ? '開始播放'
                  : signedIn
                  ? '開始練習'
                  : '免費試聽',
              Icons.play_arrow_rounded,
              begin,
            ),
            if (plan.isNotEmpty)
              TextButton(
                onPressed: () =>
                    openArticlePlayer(context, ref, article, autoplay: true),
                child: Text(article.podcast ? '聽完整對話' : '聽完整新聞'),
              ),
          ],
        ),
      ],
    );
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        _lead(context, cover, copy),
        const SizedBox(height: 16),
        const Divider(height: 1),
        Wrap(
          alignment: WrapAlignment.spaceBetween,
          crossAxisAlignment: WrapCrossAlignment.center,
          children: [
            if (!signedIn)
              TextButton.icon(
                onPressed: onSignIn,
                icon: const Icon(Icons.newspaper_outlined, size: 18),
                label: const Text('登入免費聽完整新聞'),
              )
            else ...[
              if (queue.isNotEmpty && plan.isNotEmpty)
                TextButton.icon(
                  onPressed: () => _startQueue(context, ref, queue),
                  icon: const Icon(Icons.playlist_play_rounded, size: 21),
                  label: Text(
                    queue.length == 1
                        ? '聽一篇 · 約 ${estimateQueueMinutes(queue)} 分鐘'
                        : '連播 ${queue.length} 篇 · 約 ${estimateQueueMinutes(queue)} 分鐘',
                  ),
                ),
              TextButton.icon(
                onPressed: () => showCommuterPreferences(context),
                icon: const Icon(Icons.tune_rounded, size: 18),
                label: Text('偏好 · ${journal.dailyMinutesGoal} 分鐘'),
              ),
            ],
          ],
        ),
        const Divider(height: 1),
        const SizedBox(height: 12),
      ],
    );
  }

  Widget _lead(BuildContext context, Article cover, Widget copy) {
    final hasCover =
        cover.issue?.cloudCover?.startsWith(
              'https://storage.googleapis.com/',
            ) ==
            true ||
        (cover.story.cloudMaterialId == null && !cover.podcast);
    return LayoutBuilder(
      builder: (context, box) {
        final wide = box.maxWidth >= 760 && !context.largeType;
        if (!hasCover) return copy;
        if (wide) {
          return Row(
            children: [
              Expanded(flex: 11, child: Cover(cover, ratio: 1.65)),
              const SizedBox(width: 32),
              Expanded(flex: 10, child: copy),
            ],
          );
        }
        return Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Cover(cover, ratio: cover.podcast ? 2.35 : 16 / 9),
            const SizedBox(height: 20),
            copy,
          ],
        );
      },
    );
  }
}
