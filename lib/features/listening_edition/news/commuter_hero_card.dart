import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../../../core/analytics/analytics_service.dart';
import '../edition_view_model.dart';
import '../edition_widgets.dart';
import 'article_player_route.dart';
import 'commuter_playlist.dart';
import 'daily_catalog.dart';

/// Top hero action on `今日` giving both guests and signed-in commuters an
/// immediate zero-friction listening entry.
class CommuterHeroCard extends ConsumerWidget {
  const CommuterHeroCard({
    super.key,
    required this.rows,
    required this.signedIn,
    required this.dueCount,
    required this.onOpenReview,
    required this.onSignIn,
  });

  final List<DailyEntry> rows;
  final bool signedIn;
  final int dueCount;
  final VoidCallback onOpenReview;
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
    final minutes = estimateQueueMinutes(queue);
    return Container(
      margin: const EdgeInsets.only(bottom: 18),
      padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 16),
      decoration: BoxDecoration(
        color: context.ink.activeSubtitle,
        border: Border.all(color: Theme.of(context).dividerColor),
      ),
      child: signedIn
          ? _signedInBody(context, ref, queue, minutes)
          : _guestBody(context, ref, queue),
    );
  }

  Widget _guestBody(
    BuildContext context,
    WidgetRef ref,
    List<DailyEntry> queue,
  ) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        const Overline('ELP　 /　 每日通勤英文日報'),
        const SizedBox(height: 8),
        Text('每天通勤 5 分鐘，聽懂真實英文。', style: context.serif(28, height: 1.18)),
        const SizedBox(height: 6),
        Text(
          '零廣告、雙語精聽、點字秒懂。免登入即可先試聽今天的情境 Podcast。',
          style: context.meta.copyWith(fontSize: 15),
        ),
        const SizedBox(height: 14),
        Wrap(
          spacing: 12,
          runSpacing: 8,
          crossAxisAlignment: WrapCrossAlignment.center,
          children: [
            if (queue.isNotEmpty)
              ActionButton(
                '立即試聽原創情境 Podcast',
                Icons.play_arrow_rounded,
                () => _startQueue(context, ref, queue),
              )
            else
              ActionButton(
                '登入開始今日日報',
                Icons.login_rounded,
                () {
                  ref
                      .read(analyticsServiceProvider)
                      .record(AnalyticsEvent.guestSignupPrompt);
                  onSignIn();
                },
              ),
            if (queue.isNotEmpty)
              TextButton.icon(
                onPressed: () {
                  ref
                      .read(analyticsServiceProvider)
                      .record(AnalyticsEvent.guestSignupPrompt);
                  onSignIn();
                },
                icon: const Icon(Icons.newspaper_outlined, size: 18),
                label: const Text('登入解鎖每日完整新聞'),
              ),
          ],
        ),
      ],
    );
  }

  Widget _signedInBody(
    BuildContext context,
    WidgetRef ref,
    List<DailyEntry> queue,
    int minutes,
  ) {
    if (queue.isEmpty) {
      return Wrap(
        spacing: 12,
        runSpacing: 8,
        alignment: WrapAlignment.spaceBetween,
        crossAxisAlignment: WrapCrossAlignment.center,
        children: [
          Text('今日日報正在準備中', style: context.serif(20)),
          if (dueCount > 0)
            TextButton.icon(
              onPressed: onOpenReview,
              icon: const Icon(Icons.bookmarks_outlined, size: 18),
              label: Text('複習 $dueCount 詞'),
            ),
        ],
      );
    }
    return Wrap(
      spacing: 14,
      runSpacing: 10,
      alignment: WrapAlignment.spaceBetween,
      crossAxisAlignment: WrapCrossAlignment.center,
      children: [
        ActionButton(
          '播放今日通勤日報（${queue.length} 篇 · 約 $minutes 分鐘）',
          Icons.play_arrow_rounded,
          () => _startQueue(context, ref, queue),
        ),
        TextButton.icon(
          onPressed: onOpenReview,
          icon: const Icon(Icons.bookmarks_outlined, size: 18),
          label: Text(dueCount > 0 ? '今日到期複習 $dueCount 詞' : '複習中心'),
        ),
      ],
    );
  }
}
