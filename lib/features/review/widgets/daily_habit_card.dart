import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../../entitlements/entitlement_provider.dart';
import '../../listening_edition/edition_widgets.dart';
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
    final mins = (today.listeningSeconds / 60).floor();
    final goal = today.goalMinutes;

    return Container(
      margin: const EdgeInsets.only(bottom: 18),
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 14),
      decoration: BoxDecoration(
        color: context.ink.background,
        border: Border.all(color: Theme.of(context).dividerColor),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Wrap(
            alignment: WrapAlignment.spaceBetween,
            crossAxisAlignment: WrapCrossAlignment.center,
            spacing: 12,
            runSpacing: 6,
            children: [
              Text(
                '今日 $goal 分鐘通勤任務',
                style: context.serif(18),
              ),
              Text(
                [
                  '連續 ${streak.streakDays} 天',
                  if (streak.freezeUsedThisWeek)
                    '護盾保護中'
                  else
                    '每週 1 次護盾',
                ].join(' · '),
                style: context.meta.copyWith(color: context.ink.primary),
              ),
            ],
          ),
          const SizedBox(height: 10),
          LinearProgressIndicator(
            value: today.completionFraction,
            minHeight: 4,
            backgroundColor: Theme.of(context).dividerColor,
            color: context.ink.primary,
          ),
          const SizedBox(height: 10),
          Wrap(
            spacing: 12,
            runSpacing: 6,
            children: [
              _TaskChip(
                done: today.reviewsDone >= 3,
                label: '複習 ${today.reviewsDone}/3 詞',
                onTap: onOpenReview,
              ),
              _TaskChip(
                done: today.articlesDone >= 1,
                label: '聽完 ${today.articlesDone}/1 篇',
              ),
              _TaskChip(
                done: mins >= goal,
                label: '聽力 $mins/$goal 分鐘',
              ),
            ],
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

class _TaskChip extends StatelessWidget {
  const _TaskChip({required this.done, required this.label, this.onTap});
  final bool done;
  final String label;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    final child = Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        Icon(
          done ? Icons.check_circle_rounded : Icons.radio_button_unchecked,
          size: 16,
          color: done ? context.ink.primary : context.ink.textSecondary,
        ),
        const SizedBox(width: 6),
        Text(
          label,
          style: context.meta.copyWith(
            color: done ? context.ink.textPrimary : context.ink.textSecondary,
          ),
        ),
      ],
    );
    if (onTap == null) return child;
    return InkWell(onTap: onTap, child: child);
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
          const Overline('FSRS-5　 /　 智慧間隔複習'),
          const SizedBox(height: 6),
          Text(
            data.dueCount > 0
                ? '今日到期 ${data.dueCount} 張 · 約 ${data.estimatedMinutes} 分鐘'
                : '今天到期卡片已清空',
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
                  '開始 FSRS 複習',
                  Icons.play_arrow_rounded,
                  () => Navigator.of(context).push(
                    MaterialPageRoute<void>(
                      builder: (_) => FsrsReviewPage(initialQueue: data.dueQueue),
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
