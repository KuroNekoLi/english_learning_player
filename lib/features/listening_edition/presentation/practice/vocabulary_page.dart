import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../../providers/edition_view_model.dart';
import '../widgets/edition_widgets.dart';
import '../reader/article_player_route.dart';
import '../../domain/news_catalog.dart';
import '../../providers/news_view_model.dart';
import '../widgets/news_widgets.dart';
import '../../domain/vocabulary.dart';
import '../reader/term_bookmark.dart';
import 'word_practice.dart';

class VocabularyLink extends ConsumerWidget {
  const VocabularyLink(this.article, {super.key});
  final Article article;
  @override
  Widget build(BuildContext context, WidgetRef ref) {
    if (article.notes.isEmpty) return const SizedBox.shrink();
    return TextButton.icon(
      icon: const Icon(Icons.menu_book_outlined, size: 18),
      label: Text('本篇詞彙 ${article.notes.length}'),
      onPressed: () => pushNews(context, ref, VocabularyPage([article])),
    );
  }
}

class VocabularyPage extends ConsumerStatefulWidget {
  const VocabularyPage(
    this.articles, {
    super.key,
    this.savedOnly = false,
    this.query = '',
  });
  final List<Article> articles;
  final bool savedOnly;
  final String query;
  @override
  ConsumerState<VocabularyPage> createState() => _VocabularyState();
}

class _VocabularyState extends ConsumerState<VocabularyPage> {
  late final all = vocabulary(widget.articles);
  late final search = TextEditingController(text: widget.query);
  int filter = 0;
  final scroll = ScrollController();
  late final List<WordUse> pool = widget.articles.length == 1
      ? vocabulary(ref.read(newsProvider).asData?.value ?? widget.articles)
      : all;
  @override
  void dispose() {
    search.dispose();
    scroll.dispose();
    super.dispose();
  }

  void reset(int tab) {
    setState(() => filter = tab);
    if (scroll.hasClients) scroll.jumpTo(0);
  }

  @override
  Widget build(BuildContext context) {
    final journal = ref.watch(editionProvider);
    final filtered = all
        .where(
          (w) =>
              (!widget.savedOnly || journal.saved.contains(w.key)) &&
              (filter == 0 ||
                  (filter == 1 && !w.phrase) ||
                  (filter == 2 && w.phrase)) &&
              w.matches(search.text),
        )
        .toList();
    final now = DateTime.now();
    final targets = widget.savedOnly
        ? filtered.where((w) => journal.due(w.key, now)).toList()
        : filtered;
    final title = widget.savedOnly
        ? '收藏詞彙'
        : widget.articles.length == 1
        ? '本篇詞彙'
        : '教材詞彙';
    return Scaffold(
      appBar: AppBar(
        title: Text(title),
        leading: IconButton(
          icon: const Icon(Icons.arrow_back),
          tooltip: '返回',
          onPressed: () => Navigator.pop(context),
        ),
      ),
      body: SafeArea(
        child: Center(
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 780),
            child: CustomScrollView(
              controller: scroll,
              slivers: [
                SliverToBoxAdapter(
                  child: Padding(
                    padding: const EdgeInsets.fromLTRB(20, 18, 20, 4),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        if (widget.articles.length == 1) ...[
                          Overline(widget.articles.first.publisher),
                          const SizedBox(height: 10),
                          Text(
                            widget.articles.first.story.title,
                            style: context.serif(26, height: 1.14),
                          ),
                          const SizedBox(height: 18),
                        ],
                        TextField(
                          controller: search,
                          onChanged: (_) => reset(filter),
                          decoration: InputDecoration(
                            prefixIcon: const Icon(Icons.search_rounded),
                            hintText: '搜尋英文或中文解釋',
                            suffixIcon: search.text.isEmpty
                                ? null
                                : IconButton(
                                    tooltip: '清除',
                                    icon: const Icon(Icons.close),
                                    onPressed: () {
                                      search.clear();
                                      reset(filter);
                                    },
                                  ),
                          ),
                        ),
                        const SizedBox(height: 12),
                        Wrap(
                          alignment: WrapAlignment.spaceBetween,
                          crossAxisAlignment: WrapCrossAlignment.center,
                          children: [
                            Wrap(
                              children: [
                                for (final (i, name) in [
                                  '全部',
                                  '單字',
                                  '片語',
                                ].indexed)
                                  TextButton(
                                    onPressed: () => reset(i),
                                    style: TextButton.styleFrom(
                                      foregroundColor: filter == i
                                          ? context.ink.primary
                                          : context.ink.textSecondary,
                                      backgroundColor: filter == i
                                          ? context.ink.activeSubtitle
                                          : null,
                                    ),
                                    child: Text(
                                      name,
                                      style: TextStyle(
                                        fontWeight: filter == i
                                            ? FontWeight.bold
                                            : FontWeight.normal,
                                      ),
                                    ),
                                  ),
                              ],
                            ),
                            Text('${filtered.length} 筆', style: context.meta),
                          ],
                        ),
                        if (filtered.isNotEmpty)
                          Padding(
                            padding: const EdgeInsets.symmetric(vertical: 12),
                            child: Wrap(
                              alignment: WrapAlignment.spaceBetween,
                              crossAxisAlignment: WrapCrossAlignment.center,
                              children: [
                                Text(
                                  widget.savedOnly
                                      ? '${targets.length} 筆待練'
                                      : '點詞語看原句',
                                  style: context.meta,
                                ),
                                RoundButton(
                                  targets,
                                  pool,
                                  revisit: widget.savedOnly,
                                ),
                              ],
                            ),
                          ),
                        if (filtered.isEmpty)
                          Padding(
                            padding: const EdgeInsets.symmetric(vertical: 24),
                            child: Text(
                              widget.savedOnly &&
                                      search.text.isEmpty &&
                                      filter == 0
                                  ? '還沒有收藏詞彙。'
                                  : '找不到符合的詞語，試試其他關鍵字或切到「全部」。',
                              style: context.meta,
                            ),
                          ),
                      ],
                    ),
                  ),
                ),
                SliverList.builder(
                  itemCount: filtered.length,
                  itemBuilder: (context, i) {
                    final w = filtered[i];
                    return Padding(
                      padding: const EdgeInsets.symmetric(horizontal: 20),
                      child: _WordRow(
                        w,
                        key: ValueKey(w.key),
                        source: widget.articles.length > 1,
                        tomorrow: widget.savedOnly && !journal.due(w.key, now),
                      ),
                    );
                  },
                ),
                const SliverToBoxAdapter(child: SizedBox(height: 48)),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class _WordRow extends ConsumerStatefulWidget {
  const _WordRow(
    this.use, {
    super.key,
    required this.source,
    required this.tomorrow,
  });
  final WordUse use;
  final bool source, tomorrow;
  @override
  ConsumerState<_WordRow> createState() => _WordRowState();
}

class _WordRowState extends ConsumerState<_WordRow> {
  bool open = false;
  @override
  Widget build(BuildContext context) {
    final use = widget.use, hit = use.hit, a = use.article;
    final other = open
        ? furtherExample(
            use,
            ref.read(newsProvider).asData?.value ?? const <Article>[],
          )
        : null;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        const Divider(height: 1),
        Padding(
          padding: const EdgeInsets.symmetric(vertical: 16),
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Column(
                children: [
                  if (a.playable) ListenButton(hit, name: '聽原句 ${use.term}'),
                  const SizedBox(height: 5),
                  Text(hit.timestamp, style: context.meta),
                ],
              ),
              const SizedBox(width: 14),
              Expanded(
                child: InkWell(
                  onTap: () => setState(() => open = !open),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      if (widget.source) Text(a.publisher, style: context.meta),
                      Text(use.term, style: context.serif(23, height: 1.2)),
                      const SizedBox(height: 6),
                      Text(
                        use.gloss,
                        style: context.meta.copyWith(
                          fontSize: 15,
                          height: 1.55,
                        ),
                      ),
                      if (widget.tomorrow)
                        Text(
                          '明天再練',
                          style: TextStyle(color: context.ink.primary),
                        ),
                    ],
                  ),
                ),
              ),
              TermBookmark(use),
            ],
          ),
        ),
        if (open)
          ColoredBox(
            color: context.ink.activeSubtitle,
            child: Padding(
              padding: const EdgeInsets.fromLTRB(16, 16, 16, 8),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  QuoteText(hit.clip.line.english, phrase: use.term, size: 20),
                  const SizedBox(height: 8),
                  Text(
                    hit.clip.line.chinese,
                    style: context.meta.copyWith(fontSize: 15),
                  ),
                  const SizedBox(height: 10),
                  if (widget.source) Text(a.story.title, style: context.meta),
                  Align(
                    alignment: Alignment.centerLeft,
                    child: TextButton.icon(
                      icon: const Icon(Icons.play_arrow_rounded),
                      label: Text('從 ${hit.timestamp} 聽前後文'),
                      onPressed: () =>
                          openArticlePlayer(context, ref, a, index: hit.index),
                    ),
                  ),
                  if (other != null) ...[
                    const Divider(height: 24),
                    Overline('換個情境聽　/　${other.article.publisher}'),
                    const SizedBox(height: 10),
                    Row(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        ListenButton(other, name: '聽另一篇原音'),
                        const SizedBox(width: 12),
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              QuoteText(
                                other.clip.line.english,
                                phrase: use.term,
                                size: 19,
                              ),
                              const SizedBox(height: 8),
                              Text(
                                other.clip.line.chinese,
                                style: context.meta.copyWith(fontSize: 15),
                              ),
                              TextButton(
                                onPressed: () => openArticlePlayer(
                                  context,
                                  ref,
                                  other.article,
                                  index: other.index,
                                ),
                                child: const Text('開啟這篇教材'),
                              ),
                            ],
                          ),
                        ),
                      ],
                    ),
                  ],
                  if (ref.watch(editionProvider).saved.contains(use.key) &&
                      ref.watch(editionProvider).due(use.key, DateTime.now()))
                    TextButton.icon(
                      onPressed: () => ref
                          .read(editionProvider.notifier)
                          .rateTerm(use.key, true, DateTime.now()),
                      icon: const Icon(Icons.done),
                      label: const Text('已記住，明天再練'),
                    ),
                ],
              ),
            ),
          ),
      ],
    );
  }
}

/// Visible in search and review, even when no sentences have been bookmarked.
class WordIndexLink extends ConsumerWidget {
  const WordIndexLink(
    this.items, {
    super.key,
    this.review = false,
    this.query = '',
  });
  final List<Article> items;
  final bool review;
  final String query;
  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final journal = ref.watch(editionProvider);
    final pool = vocabulary(items);
    final words = pool
        .where(
          (w) => (!review || journal.saved.contains(w.key)) && w.matches(query),
        )
        .toList();
    if (words.isEmpty) return const SizedBox.shrink();
    final now = DateTime.now();
    final due = review
        ? words.where((w) => journal.due(w.key, now)).toList()
        : words;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        const Divider(height: 28),
        InkWell(
          onTap: () => pushNews(
            context,
            ref,
            VocabularyPage(items, savedOnly: review, query: query),
          ),
          child: Row(
            children: [
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      '${review ? "收藏詞彙" : "教材詞彙"}　${words.length}',
                      style: context.serif(23),
                    ),
                    const SizedBox(height: 4),
                    Text(
                      words.take(3).map((w) => w.term).join('   /   '),
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: context.meta.copyWith(fontSize: 15),
                    ),
                  ],
                ),
              ),
              const Icon(Icons.arrow_forward_rounded),
            ],
          ),
        ),
        if (review)
          Padding(
            padding: const EdgeInsets.only(top: 12),
            child: Wrap(
              alignment: WrapAlignment.spaceBetween,
              crossAxisAlignment: WrapCrossAlignment.center,
              children: [
                Text(
                  due.isEmpty ? '今天已練完，明天再聽。' : '${due.length} 筆待練',
                  style: context.meta,
                ),
                RoundButton(due, pool, revisit: true),
              ],
            ),
          ),
        const Divider(height: 28),
      ],
    );
  }
}

class WordFocus extends ConsumerWidget {
  const WordFocus(this.today, this.all, {super.key, required this.archive});
  final List<Article> today, all;
  final bool archive;
  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final j = ref.watch(editionProvider);
    final now = DateTime.now();
    final pool = vocabulary(all);
    final hasSaved = !archive && j.saved.any((k) => k.startsWith('vocab/'));
    final due = hasSaved
        ? pool
              .where((w) => j.saved.contains(w.key) && j.due(w.key, now))
              .toList()
        : <WordUse>[];
    final targets = due.isEmpty ? vocabulary(today) : due;
    if (targets.isEmpty) return const SizedBox.shrink();
    final label = due.isEmpty ? '本期詞彙' : '今天再聽一次';
    return Column(
      children: [
        Padding(
          padding: const EdgeInsets.symmetric(vertical: 18),
          child: Wrap(
            spacing: 18,
            runSpacing: 10,
            alignment: WrapAlignment.spaceBetween,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              TextButton.icon(
                onPressed: () => pushNews(
                  context,
                  ref,
                  VocabularyPage(
                    due.isEmpty ? today : all,
                    savedOnly: due.isNotEmpty,
                  ),
                ),
                label: Text(
                  '$label　${targets.length} 筆',
                  style: context.serif(19),
                ),
                icon: const Icon(Icons.menu_book_outlined),
              ),
              RoundButton(targets, pool, revisit: due.isNotEmpty),
            ],
          ),
        ),
        const Divider(height: 1),
      ],
    );
  }
}

/// Read older issues only when the learner chooses a saved date.
class ArchiveWords extends ConsumerStatefulWidget {
  const ArchiveWords(this.items, {super.key});
  final List<Article> items;
  @override
  ConsumerState<ArchiveWords> createState() => _ArchiveState();
}

class _ArchiveState extends ConsumerState<ArchiveWords> {
  bool busy = false;
  final fetched = <DateTime>{};
  @override
  Widget build(BuildContext context) {
    final journal = ref.watch(editionProvider);
    final dates = ref.read(newsProvider.notifier).archiveDays;
    final loaded = widget.items
        .where((a) => a.notes.isNotEmpty)
        .map(
          (a) => a.issue?.issuedAt
              ?.add(const Duration(hours: 8))
              .toIso8601String()
              .split('T')
              .first,
        )
        .toSet();
    final pending = dates.where((d) {
      final day = d.toIso8601String().split('T').first;
      return !loaded.contains(day) &&
          !fetched.contains(d) &&
          journal.saved.any((key) => key.startsWith('vocab/$day/'));
    });
    return Column(
      children: [
        for (final day in pending)
          TextButton.icon(
            icon: const Icon(Icons.history),
            label: Text('載入 ${day.month}/${day.day} 收藏詞彙'),
            onPressed: busy
                ? null
                : () async {
                    setState(() => busy = true);
                    try {
                      await ref.read(newsProvider.notifier).loadDay(day);
                      if (mounted) fetched.add(day);
                    } catch (_) {
                      if (context.mounted) {
                        ScaffoldMessenger.of(context).showSnackBar(
                          const SnackBar(content: Text('這一期暫時無法讀取，請稍後再試。')),
                        );
                      }
                    } finally {
                      if (mounted) setState(() => busy = false);
                    }
                  },
          ),
      ],
    );
  }
}
