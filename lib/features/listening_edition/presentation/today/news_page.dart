import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../widgets/edition_widgets.dart';
import '../../providers/edition_view_model.dart';
import '../../../../core/account/account_scope_providers.dart';
import '../../../../core/routing/app_deep_link.dart';
import '../../../library/library_view_model.dart';
import '../practice/challenge_page.dart';
import '../../domain/daily_catalog.dart';
import 'daily_layout.dart';
import 'front_view.dart';
import '../reader/episode_feature.dart';
import '../widgets/guest_sign_in_sheet.dart';
import '../../providers/library_reading.dart';
import '../../providers/news_view_model.dart';
import '../catalog/news_library.dart';
import '../widgets/news_widgets.dart';
import '../reader/reader_page.dart';
import '../reader/article_player_route.dart';
import '../practice/unified_review_view.dart';

class NewsPage extends ConsumerStatefulWidget {
  const NewsPage({
    super.key,
    required this.section,
    required this.select,
    required this.signedIn,
    this.initialLink,
    this.habitBanner,
    this.reviewHeader,
  });
  final int section;
  final ValueChanged<int> select;
  final bool signedIn;
  final AppDeepLink? initialLink;
  final Widget? habitBanner;
  final Widget? reviewHeader;
  @override
  ConsumerState<NewsPage> createState() => _NewsState();
}

class _NewsState extends ConsumerState<NewsPage> {
  String? _consumedDeepLinkKey;

  @override
  void didUpdateWidget(NewsPage oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.section != oldWidget.section && scroll.hasClients) {
      scroll.jumpTo(0);
    }
  }

  void _maybeHandleDeepLink(List<DailyEntry> rows) {
    final link = widget.initialLink;
    if (link == null ||
        !link.hasMaterialTarget ||
        _consumedDeepLinkKey == link.identityKey) {
      return;
    }
    _consumedDeepLinkKey = link.identityKey;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      final id = link.materialId!;
      final match = rows
          .where(
            (r) => r.article?.issue?.materialId == id || r.material?.id == id,
          )
          .firstOrNull;
      if (match?.article != null) {
        final article = match!.article!;
        if (link.kind == AppDeepLinkKind.challenge && article.feature != null) {
          pushNews(context, ref, ChallengePage(article));
        } else {
          openArticlePlayer(context, ref, article, material: match.material);
        }
        return;
      }
      if (!widget.signedIn) {
        showGuestSignInSheet(context, onSignIn: () => widget.select(6));
      } else {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('找不到這則教材，已回到今日日報。')),
        );
      }
    });
  }

  final scroll = ScrollController();
  @override
  void dispose() {
    scroll.dispose();
    super.dispose();
  }

  Future<void> _add({bool podcast = false}) async {
    try {
      final a = await ref.read(newsProvider.notifier).add(podcast: podcast);
      if (!mounted || a == null) return;
      widget.select(podcast ? 2 : 7);
      await pushNews(context, ref, ReaderPage(a));
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(
              e is FormatException ? e.message : '無法儲存檔案。請使用 UTF-8 雙語 SRT。',
            ),
          ),
        );
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final collection = ref.watch(newsProvider);
    final j = ref.watch(editionProvider);
    return Scaffold(
      body: SafeArea(
        child: collection.when(
          error: (_, stack) => Center(
            child: TextButton(
              onPressed: () => ref.invalidate(newsProvider),
              child: const Text('無法載入本機教材，按此重試'),
            ),
          ),
          loading: () => const Center(child: CircularProgressIndicator()),
          data: (base) {
            final local = ref.watch(readingsProvider).asData?.value ?? [];
            final catalog =
                ref.watch(libraryViewModelProvider).asData?.value ?? [];
            final owner = ref.watch(accountScopeProvider).ownerId;
            final rows = dailyCatalog([...base, ...local], catalog, owner);
            _maybeHandleDeepLink(rows);
            final packaged = rows
                .where((e) => e.article?.issue != null)
                .map((e) => e.material?.id)
                .whereType<String>()
                .toSet();
            final items = [
              for (final row in rows)
                if (row.article?.issue != null) row.article!,
              ...base.where((a) => a.imported),
              ...local.where((a) => !packaged.contains(a.source?.materialId)),
            ];
            final shows = rows.where((row) => row.podcast && !row.hasChallenge);
            final podcasts = [
              ...items.where((a) => a.podcast && a.feature != null),
              ...items.where((a) => a.importedPodcast).toList().reversed,
            ];
            final podcast = podcasts.firstOrNull;
            final imports = items.where((a) => a.imported);
            final content = switch (widget.section) {
              0 => FrontView(
                rows,
                select: widget.select,
                signedIn: widget.signedIn,
                habitBanner: widget.habitBanner,
              ),
              1 => UnifiedReviewView(items: items, header: widget.reviewHeader),
              2 => Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Overline(
                    podcast?.issue == null
                        ? '節目庫　 /　 原創 PODCAST'
                        : '節目庫　 /　 ${podcast!.publisher}',
                  ),
                  const SizedBox(height: 10),
                  Wrap(
                    spacing: 12,
                    runSpacing: 6,
                    children: [
                      TextButton.icon(
                        onPressed: () => widget.select(8),
                        icon: const Icon(Icons.manage_search_rounded, size: 18),
                        label: const Text('跨篇查句'),
                      ),
                      TextButton.icon(
                        onPressed: () => widget.select(5),
                        icon: const Icon(Icons.cloud_outlined, size: 18),
                        label: const Text('共用雲端目錄與離線'),
                      ),
                    ],
                  ),
                  const SizedBox(height: 6),
                  for (final show in shows) CatalogTile(show),
                  if (podcast != null &&
                      (podcast.issue?.reviewLinks.isNotEmpty ?? false))
                    EpisodeFeature(podcast, items)
                  else if (podcast != null)
                    LayoutBuilder(
                      builder: (context, box) {
                        final cover = InkWell(
                          onTap: () => openArticlePlayer(context, ref, podcast),
                          child: Cover(podcast, ratio: 1.6),
                        );
                        if (box.maxWidth < 700 || context.largeType) {
                          return Column(
                            children: [
                              const SizedBox(height: 16),
                              cover,
                              ArticleRow(podcast),
                            ],
                          );
                        }
                        return Padding(
                          padding: const EdgeInsets.only(top: 22),
                          child: Row(
                            children: [
                              Expanded(flex: 4, child: cover),
                              const SizedBox(width: 40),
                              Expanded(flex: 6, child: ArticleRow(podcast)),
                            ],
                          ),
                        );
                      },
                    )
                  else if (shows.isEmpty)
                    const Text('新節目上架後會出現在這裡。'),
                  for (final episode in podcasts.skip(1))
                    if (episode.issue?.reviewLinks.isNotEmpty ?? false)
                      EpisodeFeature(episode, items)
                    else
                      ArticleRow(episode),
                  const Divider(height: 32),
                  Text('匯入自製節目的雙語字幕，和新聞一起查句、填空、複習。', style: context.meta),
                  Align(
                    alignment: Alignment.centerLeft,
                    child: TextButton.icon(
                      onPressed: () => _add(podcast: true),
                      icon: const Icon(Icons.upload_file),
                      label: const Text('匯入節目字幕'),
                    ),
                  ),
                ],
              ),
              8 => Concordance(items),
              _ => Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  const Overline('我的字幕'),
                  const SizedBox(height: 16),
                  Text(
                    '手邊只有雙語字幕？',
                    style: Theme.of(context).textTheme.headlineSmall,
                  ),
                  const SizedBox(height: 10),
                  Text(
                    '選取每段都有中英文的 UTF-8 .srt，就能填空、查句和收藏。字幕只保存在這部裝置的目前帳號。',
                    style: context.meta.copyWith(fontSize: 16),
                  ),
                  const SizedBox(height: 20),
                  Align(
                    alignment: Alignment.centerLeft,
                    child: ActionButton('選擇雙語 SRT', Icons.upload_file, _add),
                  ),
                  for (final a in imports) ...[
                    const Divider(height: 32),
                    ArticleRow(a),
                  ],
                ],
              ),
            };
            return LayoutBuilder(
              builder: (context, box) {
                final compact = box.maxWidth < 900 || context.largeType;
                final w =
                    (box.maxWidth -
                            (box.maxWidth < 600 ? 36 : box.maxWidth * .10))
                        .clamp(0.0, 1160.0);
                return SingleChildScrollView(
                  controller: scroll,
                  child: Center(
                    child: SizedBox(
                      width: w,
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          if (j.temporary) const Text('目前無法儲存，進度只會保留到關閉頁面。'),
                          Padding(
                            padding: EdgeInsets.only(
                              top: widget.section == 0
                                  ? 0
                                  : compact
                                  ? 22
                                  : 36,
                              bottom: 64,
                            ),
                            child: content,
                          ),
                        ],
                      ),
                    ),
                  ),
                );
              },
            );
          },
        ),
      ),
    );
  }
}
