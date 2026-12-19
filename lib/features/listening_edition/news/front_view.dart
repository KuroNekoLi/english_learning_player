import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../edition_view_model.dart';
import '../edition_widgets.dart';
import 'challenge_page.dart';
import 'news_catalog.dart';
import 'news_widgets.dart';
import 'reader_page.dart';
import 'daily_page.dart';
import 'personal_lead.dart';

class FrontView extends ConsumerWidget {
  const FrontView(
    this.items, {
    super.key,
    this.library = const SizedBox.shrink(),
  });
  final Widget library;
  final List<Article> items;
  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final packed = items.where((a) => a.issue != null && !a.podcast).toList();
    final lead =
        packed.firstOrNull ?? items.where((a) => a.id == 100).firstOrNull;
    final secondary = packed.isEmpty
        ? items.where((a) => a.id == 101).firstOrNull
        : packed.skip(1).where((a) => a.paired).firstOrNull;
    final others = packed.isEmpty
        ? items.where((a) => a.id >= 102 && a.id <= 105)
        : packed.skip(1).where((a) => a != secondary);
    final daily = dailyPicks(packed, DateTime.now());
    final personal = items.where((a) => a.source != null).firstOrNull;
    const worker = bool.fromEnvironment('ELP_WORKER_ISSUE');
    final showPersonal = !worker && personal != null;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (showPersonal) ...[
          PersonalLead(personal),
          const Divider(height: 48),
        ],
        if (lead != null) ...[
          _Lead(lead, secondary != null),
          const SizedBox(height: 32),
          Divider(height: 1, thickness: 1.4, color: context.ink.textPrimary),
        ],
        library,
        if (daily.length == 3) DailyStrip(daily),
        if (others.isNotEmpty) ...[
          Padding(
            padding: const EdgeInsets.symmetric(vertical: 18),
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.center,
              children: [
                Text(
                  '新聞選讀',
                  style: Theme.of(context).textTheme.titleLarge
                      ?.copyWith(fontWeight: FontWeight.w600),
                ),
                const Spacer(),
                if (!context.largeType)
                  Text(
                    'THE BRIEFING',
                    style: context.meta.copyWith(
                      letterSpacing: 2,
                      fontSize: 11,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
              ],
            ),
          ),
          LayoutBuilder(
            builder: (context, box) {
              final count = box.maxWidth < 530 || context.largeType
                  ? 1
                  : box.maxWidth < 930
                  ? 2
                  : packed.isNotEmpty && others.length != 4
                  ? 3
                  : 4;
              const gap = 22.0;
              final width = (box.maxWidth - (count - 1) * gap) / count;
              return Wrap(
                spacing: gap,
                runSpacing: 28,
                children: [
                  for (final a in others)
                    SizedBox(width: width, child: _StoryTile(a)),
                ],
              );
            },
          ),
        ],
        if (secondary != null) ...[
          const Divider(height: 56),
          Overline(
            secondary.issue == null
                ? '另一個角度'
                : '另一個角度　 /　 ${secondary.publisher}',
          ),
          ArticleRow(secondary),
        ],
        if (lead == null && secondary == null && others.isEmpty)
          const Text('尚未載入新聞。可從「匯入字幕」開始。'),
      ],
    );
  }
}

class _Lead extends ConsumerWidget {
  const _Lead(this.a, this.hasPair);
  final Article a;
  final bool hasPair;
  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final done = ref.watch(
      editionProvider.select((s) => s.done.contains(a.story.key)),
    );
    return LayoutBuilder(
      builder: (context, box) {
        final stacked = box.maxWidth < 740 || context.largeType;
        final size = stacked
            ? (box.maxWidth * .12).clamp(40.0, 59.0)
            : (box.maxWidth * .057).clamp(46.0, 73.0);
        final art = InkWell(
          onTap: () => pushNews(context, ref, ChallengePage(a)),
          excludeFromSemantics: true,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Cover(
                a,
                ratio: a.issue == null ? (stacked ? 1.87 : 1.60) : 16 / 9,
              ),
              if (a.issue != null) ...[
                const SizedBox(height: 8),
                Text(
                  '${a.publisher}    /    ${a.playable ? "原音" : "原文"} ${clock(a.starts[a.target])} – ${clock(a.ends[a.target])}',
                  style: context.meta.copyWith(fontSize: 12),
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                ),
              ],
            ],
          ),
        );
        final copy = Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Overline(
              a.issue == null
                  ? '本期焦點　 /　 科技與社會'
                  : '本期焦點　 /　 ${a.story.category}　 /　 ${a.duration}',
            ),
            SizedBox(height: stacked ? 14 : 20),
            Text(
              a.story.title,
              style: context
                  .serif(size, height: 1.01)
                  .copyWith(
                    fontWeight: FontWeight.w600,
                    letterSpacing: -.046 * size,
                  ),
            ),
            const SizedBox(height: 14),
            Text(
              a.story.subtitle,
              style: TextStyle(
                fontSize: stacked ? 16 : 19,
                color: context.ink.textSecondary,
                height: 1.55,
              ),
            ),
            SizedBox(height: stacked ? 20 : 26),
            Wrap(
              spacing: 12,
              runSpacing: 6,
              crossAxisAlignment: WrapCrossAlignment.center,
              children: [
                ActionButton(
                  done
                      ? '再挑戰一次'
                      : a.playable
                      ? '聽 ${a.seconds} 秒，猜重點'
                      : '讀一段，猜重點',
                  a.playable
                      ? Icons.play_arrow_rounded
                      : Icons.menu_book_outlined,
                  () => pushNews(context, ref, ChallengePage(a)),
                ),
                TextButton(
                  onPressed: () => pushNews(context, ref, ReaderPage(a)),
                  child: const Text('完整雙語稿'),
                ),
                SaveButton(a.story.key),
              ],
            ),
            if (hasPair) ...[
              const SizedBox(height: 8),
              TextButton.icon(
                onPressed: () => pushNews(context, ref, const ComparePage()),
                icon: const Icon(Icons.compare_arrows_rounded),
                label: Text(
                  a.issue == null
                      ? '同題對聽　兩則報導怎麼說「失控」？'
                      : '${a.playable ? "同題對聽" : "同題對讀"}　${a.issue!.compare}',
                ),
              ),
            ],
          ],
        );
        if (stacked) {
          return Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [art, const SizedBox(height: 22), copy],
          );
        }
        return Row(
          children: [
            Expanded(flex: 46, child: copy),
            SizedBox(width: box.maxWidth * .035),
            Expanded(flex: 54, child: art),
          ],
        );
      },
    );
  }
}

class _StoryTile extends ConsumerWidget {
  const _StoryTile(this.a);
  final Article a;
  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final j = ref.watch(editionProvider);
    final s = a.story;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        InkWell(
          onTap: () => pushNews(context, ref, ReaderPage(a)),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Cover(a, ratio: a.issue == null ? 1.64 : 16 / 9),
              const SizedBox(height: 14),
              Text(
                '${s.category}　/　${a.publisher.isEmpty ? "" : "${a.publisher}　/　"}${a.duration}${j.progress.containsKey(s.key) ? "　·　續聽 ${clock(a.starts[j.start(s)])}" : ""}',
                style: context.meta.copyWith(
                  color: context.ink.primary,
                  fontWeight: FontWeight.w600,
                ),
              ),
              const SizedBox(height: 6),
              Text(s.title, style: context.serif(24, height: 1.15)),
              const SizedBox(height: 6),
              Text(s.subtitle, style: context.meta.copyWith(fontSize: 15)),
            ],
          ),
        ),
        Row(
          children: [
            Expanded(
              child: Align(
                alignment: Alignment.centerLeft,
                child: TextButton.icon(
                  onPressed: () => pushNews(context, ref, ChallengePage(a)),
                  icon: Icon(
                    j.done.contains(s.key)
                        ? Icons.check_circle_outline
                        : Icons.play_circle_outline_rounded,
                    size: 18,
                  ),
                  label: Text(j.done.contains(s.key) ? '再挑戰' : '一句挑戰'),
                ),
              ),
            ),
            SaveButton(s.key),
          ],
        ),
      ],
    );
  }
}

class ArticleRow extends ConsumerWidget {
  const ArticleRow(this.a, {super.key});
  final Article a;
  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final s = a.story;
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 18),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text(s.title, style: context.serif(32)),
          const SizedBox(height: 8),
          Text(s.subtitle, style: context.meta.copyWith(fontSize: 16)),
          const SizedBox(height: 12),
          Text(
            '${a.duration}　/　${s.lines.length} 段字幕　/　${a.playable ? "原音配對" : "純字幕"}',
            style: context.meta,
          ),
          const SizedBox(height: 16),
          Wrap(
            spacing: 12,
            runSpacing: 8,
            children: [
              ActionButton(
                a.playable || a.source != null ? '開啟雙語聽讀' : '開啟雙語稿',
                Icons.subject,
                () => pushNews(context, ref, ReaderPage(a)),
              ),
              if (a.feature != null)
                TextButton(
                  onPressed: () => pushNews(context, ref, ChallengePage(a)),
                  child: const Text('一句挑戰'),
                ),
              SaveButton(s.key),
            ],
          ),
        ],
      ),
    );
  }
}
