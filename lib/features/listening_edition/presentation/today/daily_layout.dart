import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../../../library/domain/cloud_material_criteria.dart';
import '../../../player/player_page.dart';
import '../widgets/edition_widgets.dart';
import '../../domain/daily_catalog.dart';
import '../../domain/news_catalog.dart';
import '../practice/vocabulary_page.dart';
import '../widgets/news_widgets.dart';
import '../reader/article_player_route.dart';
import '../practice/gap_page.dart';
import '../reader/listening_guide.dart';

String shortDate(DateTime value) {
  final d = taipeiCalendarDay(value);
  return '${d.month}/${d.day}　';
}

class IssueBar extends StatelessWidget {
  const IssueBar({
    super.key,
    required this.issue,
    required this.refresh,
    required this.busy,
    required this.change,
    this.archiveDays = const [],
  });
  final List<DateTime> archiveDays;
  final IssueSelection issue;
  final VoidCallback refresh;
  final bool busy;
  final ValueChanged<DateTime?> change;
  @override
  Widget build(BuildContext context) {
    final days = {...issue.days, ...archiveDays}.toList()
      ..sort((a, b) => b.compareTo(a));
    final date = issue.day;
    final now = taipeiCalendarDay(DateTime.now());
    final label = issue.archive
        ? '歷史期刊'
        : date == now
        ? '今日精選'
        : date == null
        ? '每日新聞'
        : '最新一期';
    return Padding(
      padding: const EdgeInsets.only(top: 6, bottom: 12),
      child: Wrap(
        alignment: WrapAlignment.spaceBetween,
        crossAxisAlignment: WrapCrossAlignment.center,
        children: [
          Text(
            date == null ? label : '$label　 /　 ${issueDate(date)}',
            style: context.meta.copyWith(
              color: context.ink.primary,
              fontWeight: FontWeight.w600,
            ),
          ),
          Wrap(
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              if (issue.archive)
                TextButton(
                  onPressed: () => change(null),
                  child: const Text('回到最新'),
                ),
              if (days.isNotEmpty)
                TextButton.icon(
                  onPressed: () async {
                    final day = await showModalBottomSheet<DateTime>(
                      context: context,
                      showDragHandle: true,
                      builder: (context) => SafeArea(
                        child: ListView(
                          shrinkWrap: true,
                          children: [
                            for (final d in days)
                              ListTile(
                                leading: const Icon(
                                  Icons.calendar_today_outlined,
                                ),
                                title: Text(issueDate(d)),
                                selected: d == date,
                                onTap: () => Navigator.pop(context, d),
                              ),
                          ],
                        ),
                      ),
                    );
                    if (context.mounted && day != null) change(day);
                  },
                  icon: const Icon(Icons.calendar_month_outlined, size: 19),
                  label: const Text('往期'),
                ),
              IconButton(
                tooltip: '更新新聞',
                onPressed: busy ? null : refresh,
                icon: busy
                    ? const SizedBox.square(
                        dimension: 16,
                        child: CircularProgressIndicator(strokeWidth: 2),
                      )
                    : const Icon(Icons.refresh, size: 21),
              ),
            ],
          ),
        ],
      ),
    );
  }
}

void openRecording(BuildContext context, WidgetRef ref, DailyEntry row) {
  final article = row.article;
  if (article != null) {
    openArticlePlayer(context, ref, article, material: row.material);
  } else if (row.material case final material?) {
    pushPlayer(context, ref, PlayerPage(material: material));
  }
}

String _label(DailyEntry row) =>
    row.material != null ? '開始聽讀' : readingLabel(row.article!);

class CatalogLead extends ConsumerWidget {
  const CatalogLead(this.row, {super.key});
  final DailyEntry row;
  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final article = row.article;
    final source = row.material;
    final copy = Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Overline(
          [
            row.publisher,
            if (row.duration.isNotEmpty) row.duration,
          ].join('　 /　 '),
        ),
        const SizedBox(height: 16),
        Text(
          row.title,
          style: context.serif(
            MediaQuery.sizeOf(context).width < 670 ? 35 : 48,
            height: 1.07,
          ),
        ),
        const SizedBox(height: 18),
        Text(
          [
            source?.hasOfflineAudio == true ? '可離線播放' : '隨選播放',
            if (article != null ||
                (source?.cloudSubtitleLanguages.length ?? 0) >= 2)
              '雙語字幕',
            if (source?.hasCloudLearning == true) '單字與文法',
          ].join('　·　'),
          style: context.meta,
        ),
        const SizedBox(height: 20),
        Wrap(
          spacing: 12,
          runSpacing: 8,
          children: [
            ActionButton(
              _label(row),
              Icons.play_arrow_rounded,
              () => openRecording(context, ref, row),
            ),
            if (article != null && makeGaps(article, 0).isNotEmpty)
              TextButton(
                onPressed: () => pushNews(context, ref, GapPage(article, 0)),
                child: const Text('原句填空'),
              ),
          ],
        ),
      ],
    );
    return LayoutBuilder(
      builder: (context, box) {
        final cover = InkWell(
          onTap: () => openRecording(context, ref, row),
          child: article?.issue == null
              ? _ChannelArt(row)
              : Cover(article!, ratio: 16 / 9),
        );
        if (box.maxWidth < 740 || context.largeType) {
          return Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [cover, const SizedBox(height: 20), copy],
          );
        }
        return Row(
          children: [
            Expanded(flex: 46, child: copy),
            const SizedBox(width: 32),
            Expanded(flex: 54, child: cover),
          ],
        );
      },
    );
  }
}

class CatalogTile extends ConsumerWidget {
  const CatalogTile(this.row, {super.key});
  final DailyEntry row;
  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final article = row.article;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        InkWell(
          onTap: () => openRecording(context, ref, row),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              if (article?.issue == null)
                _ChannelArt(row)
              else
                Cover(article!, ratio: 16 / 9),
              const SizedBox(height: 12),
              Text(
                [
                  if (row.day != null) shortDate(row.published!).trim(),
                  row.publisher,
                  if (row.duration.isNotEmpty) row.duration,
                ].join('　/　'),
                style: context.meta,
              ),
              const SizedBox(height: 8),
              Text(row.title, style: context.serif(24, height: 1.18)),
            ],
          ),
        ),
        if (article != null && article.notes.isNotEmpty)
          VocabularyLink(article),
        if (article != null && article.moments.isNotEmpty)
          GuideButton(
            article,
            onOpen: (hit) =>
                openArticlePlayer(context, ref, hit.article, index: hit.index),
          ),
      ],
    );
  }
}

/// Channel typography is the fallback when no verified source artwork exists.
class _ChannelArt extends StatelessWidget {
  const _ChannelArt(this.row);
  final DailyEntry row;
  @override
  Widget build(BuildContext context) {
    final c = context.ink;
    final phrase = row.article?.story.lines.first.english;
    return AspectRatio(
      aspectRatio: 16 / 9,
      child: ColoredBox(
        color: c.primary,
        child: LayoutBuilder(
          builder: (context, box) => Padding(
            padding: EdgeInsets.all(box.maxWidth * .065),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Row(
                  children: [
                    Icon(
                      row.podcast ? Icons.podcasts : Icons.graphic_eq,
                      color: c.onPrimary,
                    ),
                    const SizedBox(width: 10),
                    Expanded(child: Divider(color: c.onPrimary)),
                    const SizedBox(width: 10),
                    Text(
                      'ELP',
                      style: context.serif(18).copyWith(color: c.onPrimary),
                    ),
                  ],
                ),
                Expanded(
                  child: Align(
                    alignment: Alignment.bottomLeft,
                    child: Text(
                      phrase == null ? row.publisher : '“$phrase”',
                      style: context
                          .serif(
                            (box.maxWidth * (phrase == null ? .112 : .062))
                                .clamp(18.0, 64.0),
                            height: 1.06,
                          )
                          .copyWith(color: c.onPrimary),
                      maxLines: 3,
                      overflow: TextOverflow.ellipsis,
                    ),
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class EmptyEdition extends StatelessWidget {
  const EmptyEdition({
    super.key,
    required this.signedIn,
    required this.select,
    required this.hasPodcast,
  });
  final bool signedIn, hasPodcast;
  final ValueChanged<int> select;
  @override
  Widget build(BuildContext context) => LayoutBuilder(
    builder: (context, box) {
      final art = AspectRatio(
        aspectRatio: 16 / 9,
        child: Image.asset(
          'design/news/cover.png',
          fit: BoxFit.cover,
          excludeFromSemantics: true,
        ),
      );
      final copy = Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const Overline('ELP　 /　 NEWSROOM'),
          const SizedBox(height: 18),
          Text(
            signedIn ? '目前沒有可用的新聞' : '從一則新聞開始。',
            style: context.serif(box.maxWidth < 720 ? 32 : 44, height: 1.25),
          ),
          const SizedBox(height: 12),
          Text(
            signedIn
                ? '可在「我的」確認同步狀態，或先聽裝置裡的教材。'
                : '登入並啟用同步後，就能瀏覽共用新聞。也可以先用自己的音檔和字幕練習。',
            style: context.meta.copyWith(fontSize: 16),
          ),
          const SizedBox(height: 20),
          Wrap(
            spacing: 10,
            runSpacing: 8,
            children: [
              ActionButton(
                signedIn ? '查看同步設定' : '登入與同步',
                Icons.account_circle_outlined,
                () => select(6),
              ),
              TextButton(onPressed: () => select(4), child: const Text('我的教材')),
              if (hasPodcast)
                TextButton(
                  onPressed: () => select(2),
                  child: const Text('收聽 Podcast'),
                ),
            ],
          ),
        ],
      );
      if (box.maxWidth < 720 || context.largeType) {
        return Column(children: [art, const SizedBox(height: 24), copy]);
      }
      return Row(
        children: [
          Expanded(child: copy),
          const SizedBox(width: 42),
          Expanded(child: art),
        ],
      );
    },
  );
}
