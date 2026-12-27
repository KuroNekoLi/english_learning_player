import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../../entitlements/entitlement_provider.dart';
import '../../listening_edition/presentation/widgets/edition_widgets.dart';
import '../review_providers.dart';
import 'fsrs_review_page.dart';
import 'rating_prompt_banner.dart';

/// Calm editorial strip summarizing today's 5-minute commuter habit & streak.
class DailyHabitCard extends ConsumerWidget {
  const DailyHabitCard({
    super.key,
    required this.onOpenReview,
    this.overrideState,
  });

  final VoidCallback onOpenReview;
  final ReviewDashboardState? overrideState;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final data =
        overrideState ?? ref.watch(reviewDashboardProvider).asData?.value;
    if (data == null) return const SizedBox.shrink();
    final streak = data.streak;
    final today = streak.today;
    if (today.listeningSeconds == 0 &&
        today.articlesDone == 0 &&
        today.reviewsDone == 0 &&
        streak.streakDays == 0) {
      return const SizedBox.shrink();
    }
    final seconds = today.listeningSeconds;
    final elapsed = seconds < 60
        ? '$seconds 秒'
        : '${seconds ~/ 60} 分 ${seconds % 60} 秒';
    final status = [
      if (today.goalCompleted) '今日目標已達成' else '已聽 $elapsed',
      if (streak.streakDays > 0) '連續 ${streak.streakDays} 天',
      if (streak.freezeUsedThisWeek) '護盾保護中',
    ];
    return Padding(
      padding: const EdgeInsets.only(bottom: 12),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Wrap(
            alignment: WrapAlignment.spaceBetween,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              Text(
                status.join(' · '),
                style: context.meta.copyWith(color: context.ink.primary),
              ),
              TextButton(
                onPressed: onOpenReview,
                child: Text(
                  data.dueCount > 0 ? '待複習 ${data.dueCount} 張' : '複習紀錄',
                ),
              ),
            ],
          ),
          LinearProgressIndicator(
            value: today.completionFraction,
            minHeight: 3,
            backgroundColor: Theme.of(context).dividerColor,
            color: context.ink.primary,
          ),
          const SizedBox(height: 8),
          Text(
            [
              if (today.goalCompleted) '已聽 $elapsed',
              '目標 ${today.goalMinutes} 分鐘',
              if (today.articlesDone > 0) '聽完 ${today.articlesDone} 篇',
              if (today.reviewsDone > 0) '複習 ${today.reviewsDone} 張',
            ].join('　·　'),
            style: context.meta,
          ),
          RatingPromptBanner(
            streakDays: streak.streakDays,
            completedToday: streak.completedToday,
          ),
        ],
      ),
    );
  }
}

/// Top summary banner shown inside the unified `複習` center.
class ReviewCenterHeader extends ConsumerWidget {
  const ReviewCenterHeader({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final async = ref.watch(reviewDashboardProvider);
    final data = async.asData?.value;
    if (data == null) return const SizedBox.shrink();
    if (data.totalCards == 0) {
      return Align(
        alignment: Alignment.centerRight,
        child: TextButton.icon(
          onPressed: () => ref.read(reviewDashboardProvider.notifier).syncNow(),
          icon: const Icon(Icons.sync_rounded, size: 18),
          label: Text(data.syncStatus ?? '同步其他裝置的進度'),
        ),
      );
    }
    final entitlement = ref.watch(userEntitlementProvider).asData?.value;
    final accuracyLabel = data.weeklyAccuracy == null
        ? '尚無本週紀錄'
        : '本週答對 ${(data.weeklyAccuracy! * 100).round()}%';

    return Container(
      margin: const EdgeInsets.only(bottom: 18),
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(
        color: context.ink.activeSubtitle,
        border: Border.all(color: Theme.of(context).dividerColor),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          const Overline('今天的複習'),
          const SizedBox(height: 6),
          Text(
            data.dueCount > 0
                ? '今日到期 ${data.dueCount} 張 · 約 ${data.estimatedMinutes} 分鐘'
                : '今天的複習都完成了',
            style: context.serif(22),
          ),
          const SizedBox(height: 6),
          Text(
            [
              '已掌握 ${data.masteredCards} / ${data.totalCards} 詞',
              '連續 ${data.streak.streakDays} 天',
              accuracyLabel,
              if (entitlement != null)
                entitlement.fsrsCardLimit == null
                    ? entitlement.label
                    : '${entitlement.label}（上限 ${entitlement.fsrsCardLimit} 詞）',
              if (data.syncStatus != null) data.syncStatus!,
            ].join('　·　'),
            style: context.meta,
          ),
          const SizedBox(height: 12),
          Wrap(
            spacing: 10,
            runSpacing: 8,
            children: [
              if (data.dueCount > 0)
                ActionButton(
                  '開始今日複習',
                  Icons.play_arrow_rounded,
                  () => Navigator.of(context).push(
                    MaterialPageRoute<void>(
                      builder: (_) =>
                          FsrsReviewPage(initialQueue: data.dueQueue),
                    ),
                  ),
                ),
              TextButton.icon(
                onPressed: () =>
                    ref.read(reviewDashboardProvider.notifier).syncNow(),
                icon: const Icon(Icons.sync_rounded, size: 18),
                label: const Text('同步進度'),
              ),
            ],
          ),
        ],
      ),
    );
  }
}
