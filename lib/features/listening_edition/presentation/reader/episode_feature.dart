import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../../providers/edition_view_model.dart';
import '../widgets/edition_widgets.dart';
import 'article_player_route.dart';
import 'listening_guide.dart';
import '../../domain/listening_picks.dart';
import '../../domain/news_catalog.dart';
import '../../providers/news_view_model.dart';
import '../widgets/news_widgets.dart';
import '../catalog/pick_view.dart';
import 'missing_source_button.dart';
import '../widgets/share_card_sheet.dart';
import '../practice/vocabulary_page.dart';

class EpisodeFeature extends ConsumerWidget {
  const EpisodeFeature(this.article, this.items, {super.key});
  final Article article;
  final List<Article> items;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final j = ref.watch(editionProvider);
    final seeds = reviewSeeds(items, j, {});
    final matches =
        matchVerifiedRevisit(
            seeds,
            items,
            includeExamples: true,
          ).where((m) => m.hit.article.id == article.id).toList()
          ..sort((a, b) => a.hit.index.compareTo(b.hit.index));
    final saved = matches.where((m) => m.fromSavedSeed).length;
    final scenario = matches.firstOrNull?.link.scenarioZh ?? '';
    final date = article.issue?.issuedAt?.add(const Duration(hours: 8));
    final start = j.start(article.story);
    final header = Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        if (date != null)
          Overline(
            '${date.month} 月 ${date.day} 日　 /　 ${article.duration}　 /　 合成語音',
          ),
        const SizedBox(height: 12),
        Text(
          article.story.title,
          style: context
              .serif(32, height: 1.2)
              .copyWith(fontWeight: FontWeight.w600),
        ),
        const SizedBox(height: 12),
        if (scenario.isNotEmpty)
          Text(
            scenario,
            style: context.meta.copyWith(fontSize: 16, height: 1.65),
          ),
        const SizedBox(height: 18),
        Wrap(
          spacing: 8,
          runSpacing: 8,
          crossAxisAlignment: WrapCrossAlignment.center,
          children: [
            ActionButton(
              start == 0 ? '播放整集' : '繼續聽 ${clock(article.starts[start])}',
              Icons.play_arrow_rounded,
              () => openArticlePlayer(context, ref, article, index: start),
            ),
            if (start > 0)
              TextButton(
                onPressed: () =>
                    openArticlePlayer(context, ref, article, index: 0),
                child: const Text('從頭聽'),
              ),
            SaveButton(article.story.key),
            TextButton.icon(
              onPressed: () => showShareCardSheet(
                context,
                title: article.story.title,
                subtitle: [
                  if (article.publisher.isNotEmpty) article.publisher,
                  article.duration,
                ].join(' · '),
                highlights: [
                  for (final n in article.notes.take(3))
                    n.meaning.isEmpty ? n.term : '${n.term} — ${n.meaning}',
                ],
                shareUrl: buildArticleShareUri(
                  article,
                  challenge: article.feature != null,
                ),
                isPublicOriginal:
                    article.podcast &&
                    (article.issue?.analysis?.isSynthetic ?? false),
              ),
              icon: const Icon(Icons.share_outlined, size: 18),
              label: const Text('分享這集'),
            ),
            VocabularyLink(article),
            if (article.moments.isNotEmpty)
              GuideButton(
                article,
                onOpen: (h) =>
                    openArticlePlayer(context, ref, article, index: h.index),
              ),
          ],
        ),
      ],
    );
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        const SizedBox(height: 18),
        LayoutBuilder(
          builder: (context, box) {
            if (box.maxWidth < 780 || context.largeType) return header;
            return Row(
              children: [
                Expanded(flex: 6, child: header),
                const SizedBox(width: 36),
                Expanded(
                  flex: 4,
                  child: InkWell(
                    onTap: () =>
                        openArticlePlayer(context, ref, article, index: start),
                    child: Cover(article, ratio: 2.2),
                  ),
                ),
              ],
            );
          },
        ),
        const Divider(height: 36),
        if (matches.isNotEmpty) ...[
          Text('從新聞到生活', style: context.serif(23, height: 1.2)),
          const SizedBox(height: 6),
          Text(
            saved == 0 ? '先聽角色怎麼說，再回到新聞裡找同一個用法。' : '這集有 $saved 個你收藏的說法。',
            style: context.meta,
          ),
          const SizedBox(height: 8),
          for (final m in matches)
            _EpisodeMoment(m, key: ValueKey(m.link.senseId)),
        ],
        MissingSourceButton([article], items),
        const SizedBox(height: 10),
      ],
    );
  }
}

class _EpisodeMoment extends ConsumerWidget {
  const _EpisodeMoment(this.item, {super.key});
  final VerifiedReencounter item;
  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final source = item.original!;
    return Column(
      children: [
        Padding(
          padding: const EdgeInsets.symmetric(vertical: 10),
          child: Row(
            children: [
              ListenButton(item.hit, name: '聽對話 ${item.hit.timestamp}'),
              const SizedBox(width: 14),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      item.link.exactSpan,
                      style: context.serif(21, height: 1.18),
                    ),
                    Text(
                      '${item.hit.timestamp}　/　${source.article.publisher}',
                      style: context.meta,
                    ),
                  ],
                ),
              ),
              if (item.fromSavedSeed)
                Icon(
                  Icons.bookmark_rounded,
                  color: context.ink.primary,
                  size: 18,
                ),
              IconButton(
                tooltip: '回到新聞 ${source.timestamp}',
                icon: const Icon(Icons.newspaper_outlined),
                onPressed: () => openArticlePlayer(
                  context,
                  ref,
                  source.article,
                  index: source.index,
                ),
              ),
            ],
          ),
        ),
        const Divider(height: 1),
      ],
    );
  }
}

class RevisitDoor extends ConsumerWidget {
  const RevisitDoor(this.items, {super.key});
  final List<Article> items;
  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final journal = ref.watch(editionProvider);
    final available = items.any((a) => a.playable && a.issue != null);
    if (!available) return const SizedBox.shrink();
    final saved = matchVerifiedRevisit(reviewSeeds(items, journal, {}), items)
        .where(
          (m) => !journal.isRevisitSkipped(revisitSkipKey(m), DateTime.now()),
        )
        .length;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        const SizedBox(height: 18),
        Text(
          saved > 0 ? '有 $saved 個收藏說法可以換個情境聽' : '先聽一段，試試身手',
          style: context.serif(24, height: 1.24),
        ),
        const SizedBox(height: 8),
        Text(
          '同一個說法，換個人、換個場合，還聽得出來嗎？',
          style: context.meta.copyWith(fontSize: 15),
        ),
        const SizedBox(height: 14),
        ActionButton(
          '溫故知新',
          Icons.headphones_rounded,
          () => pushNews(context, ref, const _RevisitDesk()),
        ),
        const Divider(height: 36),
      ],
    );
  }
}

class _RevisitDesk extends ConsumerWidget {
  const _RevisitDesk();
  @override
  Widget build(BuildContext context, WidgetRef ref) => Desk(
    '溫故知新',
    PickView(
      ListeningLane.revisit,
      ref.watch(newsProvider).asData?.value ?? const [],
      archive: null,
      onReset: () => Navigator.pop(context),
    ),
  );
}
