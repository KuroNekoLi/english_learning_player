import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../edition_widgets.dart';
import '../edition_view_model.dart';
import 'front_view.dart';
import 'news_view_model.dart';
import 'news_library.dart';
import 'news_widgets.dart';
import 'reader_page.dart';

class NewsPage extends ConsumerStatefulWidget {
  const NewsPage({super.key});
  @override
  ConsumerState<NewsPage> createState() => _NewsState();
}

class _NewsState extends ConsumerState<NewsPage> {
  int section = 0;
  final scroll = ScrollController();
  @override
  void dispose() {
    scroll.dispose();
    super.dispose();
  }

  void select(int i) {
    ref.stopNews();
    if (scroll.hasClients) scroll.jumpTo(0);
    setState(() => section = i);
  }

  Future<void> _add() async {
    try {
      final a = await ref.read(newsProvider.notifier).add();
      if (!mounted || a == null) return;
      select(4);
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
          data: (items) {
            final podcasts = items.where((a) => a.podcast);
            final podcast = podcasts.firstOrNull;
            final imports = items.where((a) => a.imported);
            final content = switch (section) {
              0 => FrontView(items),
              1 => Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Overline(
                    podcast?.issue == null
                        ? 'PODCAST　 /　 長篇聽讀'
                        : 'PODCAST　 /　 ${podcast!.publisher}',
                  ),
                  if (podcast != null)
                    LayoutBuilder(
                      builder: (context, box) {
                        final cover = Cover(podcast, ratio: 1.2);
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
                  else
                    const Text('目前沒有可用的本機節目。'),
                  for (final episode in podcasts.skip(1)) ArticleRow(episode),
                  const Divider(height: 32),
                  Text(
                    '把 Gemini 自創節目的雙語字幕帶進來，和新聞一起查句、填空、複習。',
                    style: context.meta,
                  ),
                  Align(
                    alignment: Alignment.centerLeft,
                    child: TextButton.icon(
                      onPressed: _add,
                      icon: const Icon(Icons.upload_file),
                      label: const Text('匯入節目字幕'),
                    ),
                  ),
                ],
              ),
              2 => Concordance(items),
              3 => Revisit(items),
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
                    '選取每段都有中英文的 UTF-8 .srt，就能填空、查句和收藏。字幕只保存在這個瀏覽器。',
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
                          _masthead(compact, j),
                          Divider(height: 1, color: context.ink.textPrimary),
                          if (j.temporary) const Text('目前無法儲存，進度只會保留到關閉頁面。'),
                          Padding(
                            padding: EdgeInsets.only(
                              top: compact ? 22 : 36,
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

  Widget _masthead(bool small, Journal journal) {
    final brand = InkWell(
      onTap: () => select(0),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          for (final h in [10.0, 22.0, 31.0, 18.0, 9.0])
            Container(
              width: 3.5,
              height: h,
              margin: const EdgeInsets.only(right: 3),
              decoration: BoxDecoration(
                color: context.ink.primary,
                borderRadius: BorderRadius.circular(2),
              ),
            ),
          const SizedBox(width: 7),
          Text(
            'ELP',
            style: context
                .serif(small ? 30 : 35)
                .copyWith(
                  color: context.ink.primary,
                  fontWeight: FontWeight.bold,
                ),
          ),
          const SizedBox(width: 10),
          Text(
            'Newsroom',
            style: context
                .serif(small ? 22 : 25)
                .copyWith(fontStyle: FontStyle.italic),
          ),
        ],
      ),
    );
    final nav = Wrap(
      spacing: small ? 8 : 18,
      children: [
        for (final (i, t) in ['新聞', 'Podcast', '跨篇查句', '我的複習'].indexed)
          ModeButton(t, section == i, () => select(i)),
      ],
    );
    final actions = Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        if (!small)
          TextButton.icon(
            onPressed: () => select(4),
            icon: const Icon(Icons.upload_file_outlined, size: 20),
            label: const Text('匯入字幕'),
          )
        else
          IconButton(
            tooltip: '匯入字幕',
            onPressed: () => select(4),
            icon: const Icon(Icons.upload_file_outlined),
          ),
        IconButton(
          tooltip: journal.dark ? '切換淺色' : '切換深色',
          onPressed: ref.read(editionProvider.notifier).theme,
          icon: Icon(
            journal.dark ? Icons.light_mode_outlined : Icons.dark_mode_outlined,
          ),
        ),
      ],
    );
    if (small) {
      return Padding(
        padding: const EdgeInsets.only(top: 8),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Wrap(
              alignment: WrapAlignment.spaceBetween,
              crossAxisAlignment: WrapCrossAlignment.center,
              children: [brand, actions],
            ),
            nav,
          ],
        ),
      );
    }
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 14),
      child: Row(
        children: [brand, const Spacer(), nav, const Spacer(), actions],
      ),
    );
  }
}
