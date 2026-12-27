import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../widgets/edition_widgets.dart';
import '../../providers/edition_view_model.dart';
import '../../domain/news_catalog.dart';
import '../practice/vocabulary_page.dart';
import '../../providers/news_view_model.dart';
import '../widgets/news_widgets.dart';
import '../reader/article_player_route.dart';
import '../reader/episode_feature.dart';

class Concordance extends ConsumerStatefulWidget {
  const Concordance(this.items, {super.key});
  final List<Article> items;
  @override
  ConsumerState<Concordance> createState() => _ConcordanceState();
}

class _ConcordanceState extends ConsumerState<Concordance> {
  List<String> get suggestions =>
      {
            for (final a in widget.items) ...?a.issue?.queries,
            for (final a in widget.items)
              for (final line in a.story.lines)
                if (line.phrase.isNotEmpty) line.phrase,
          }
          .where(
            (term) =>
                term.isNotEmpty &&
                term.length <= 36 &&
                findLines(widget.items, term).isNotEmpty,
          )
          .take(5)
          .toList();
  late final query = TextEditingController();
  int limit = 12;
  bool chinese = true;
  @override
  void dispose() {
    query.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final term = query.text.trim();
    final hits = findLines(widget.items, term);
    final count = hits.map((h) => h.article.id).toSet().length;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        const Overline('跨篇查句'),
        const SizedBox(height: 12),
        Text('同一句話，在別篇怎麼用？', style: Theme.of(context).textTheme.headlineSmall),
        const SizedBox(height: 18),
        TextField(
          controller: query,
          onChanged: (_) => setState(() => limit = 12),
          decoration: InputDecoration(
            prefixIcon: const Icon(Icons.search_rounded),
            hintText: '搜尋英文片語或中文',
            suffixIcon: IconButton(
              onPressed: () => setState(query.clear),
              icon: const Icon(Icons.close),
              tooltip: '清除',
            ),
          ),
        ),
        Wrap(
          spacing: 16,
          children: [
            for (final s in suggestions)
              TextButton(
                onPressed: () => setState(() {
                  query.text = s;
                  limit = 12;
                }),
                child: Text(s),
              ),
          ],
        ),
        WordIndexLink(widget.items, query: term),
        if (term.isNotEmpty) ...[
          const SizedBox(height: 14),
          Wrap(
            alignment: WrapAlignment.spaceBetween,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              Text('$count 篇教材　·　${hits.length} 段字幕', style: context.meta),
              TextButton(
                onPressed: () => setState(() => chinese = !chinese),
                child: Text(chinese ? '隱藏翻譯' : '顯示翻譯'),
              ),
            ],
          ),
          if (hits.isEmpty)
            Padding(
              padding: const EdgeInsets.symmetric(vertical: 32),
              child: Text(
                widget.items.isEmpty
                    ? '有雙語稿的教材會在這裡一起搜尋。也可以到「我的」匯入字幕。'
                    : '輸入其他英文或中文關鍵字試試看。',
              ),
            ),
          for (final hit in hits.take(limit)) ...[
            const Divider(height: 1),
            Example(
              hit,
              phrase: term,
              showChinese: chinese,
              onOpen: () => openArticlePlayer(
                context,
                ref,
                hit.article,
                index: hit.index,
              ),
            ),
          ],
          if (hits.length > limit)
            OutlinedButton(
              onPressed: () => setState(() => limit += 12),
              child: const Text('更多例句'),
            ),
        ] else if (suggestions.isNotEmpty) ...[
          const SizedBox(height: 12),
          Text('選一個上方的說法，聽聽它在不同報導中怎麼用。', style: context.meta),
        ],
      ],
    );
  }
}

class Revisit extends ConsumerWidget {
  const Revisit(this.items, {super.key});
  final List<Article> items;
  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final j = ref.watch(editionProvider);
    final lines = savedHits(items, j);
    final now = DateTime.now();
    final todo = lines.where((h) => j.due(h.clip.key, now)).toList();
    final books = items.where((a) => j.saved.contains(a.story.key)).toList();
    final queue = todo.isEmpty ? lines : todo;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        const Overline('我的複習'),
        RevisitDoor(items),
        WordIndexLink(items, review: true),
        ArchiveWords(items),
        const SizedBox(height: 18),
        Wrap(
          alignment: WrapAlignment.spaceBetween,
          crossAxisAlignment: WrapCrossAlignment.center,
          runSpacing: 12,
          children: [
            Text(
              lines.isEmpty ? '把沒聽懂的那一句留下來。' : '收藏的句子　${lines.length}',
              style: Theme.of(context).textTheme.headlineSmall,
            ),
            if (lines.isNotEmpty)
              ActionButton(
                todo.isEmpty ? '全部再練一次' : '逐句回聽',
                Icons.play_arrow,
                () => pushNews(context, ref, RecallPage(queue)),
              ),
          ],
        ),
        const SizedBox(height: 20),
        if (lines.isEmpty)
          Text(
            '答錯的關鍵句會自動存到這裡。也可以在逐字稿按下書籤。',
            style: context.meta.copyWith(fontSize: 16),
          ),
        for (final hit in lines) ...[
          const Divider(height: 24),
          if (anotherVoice(hit, items) case final alternate?)
            TextButton.icon(
              icon: const Icon(Icons.hearing_outlined),
              label: Text(
                '換一篇聽「${hit.article.story.lines[hit.index].phrase}」　·　${alternate.article.publisher}',
              ),
              onPressed: () => openArticlePlayer(
                context,
                ref,
                alternate.article,
                index: alternate.index,
              ),
            ),
          if (!j.due(hit.clip.key, now)) Text('明天再練', style: context.meta),
          Example(
            hit,
            onOpen: () =>
                openArticlePlayer(context, ref, hit.article, index: hit.index),
          ),
        ],
        if (books.isNotEmpty) const Divider(height: 48),
        if (books.isNotEmpty)
          Text(
            '收藏文章　${books.length}',
            style: Theme.of(context).textTheme.titleLarge,
          ),
        for (final a in books)
          ListTile(
            contentPadding: EdgeInsets.zero,
            title: Text(a.story.title, style: context.serif(22)),
            subtitle: Text(a.story.subtitle),
            trailing: SaveButton(a.story.key),
            onTap: () => openArticlePlayer(context, ref, a),
          ),
      ],
    );
  }
}

class RecallPage extends ConsumerStatefulWidget {
  const RecallPage(this.queue, {super.key});
  final List<Hit> queue;
  @override
  ConsumerState<RecallPage> createState() => _RecallState();
}

class _RecallState extends ConsumerState<RecallPage> {
  int i = 0, good = 0;
  bool visible = false;
  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) ref.play(widget.queue.first);
    });
  }

  void rate(bool mastered) {
    ref
        .read(editionProvider.notifier)
        .rate(widget.queue[i].clip, mastered, reviewDay: DateTime.now());
    setState(() {
      if (mastered) good++;
      i++;
      visible = false;
    });
    if (i < widget.queue.length) {
      ref.stopNews();
      ref.play(widget.queue[i]);
    } else {
      ref.stopNews();
    }
  }

  @override
  Widget build(BuildContext context) {
    if (i == widget.queue.length) {
      return Desk(
        '複習完成',
        Column(
          children: [
            Text(
              '這次掌握 $good / $i 句',
              style: Theme.of(context).textTheme.headlineSmall,
            ),
            if (good > 0) const Text('已掌握的句子明天會再出現。'),
            const SizedBox(height: 24),
            ActionButton('回複習清單', Icons.check, () => Navigator.pop(context)),
          ],
        ),
      );
    }
    final hit = widget.queue[i];
    return Desk(
      '複習　${i + 1} / ${widget.queue.length}',
      Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          if (visible) ...[
            Example(hit, phrase: hit.clip.line.phrase),
            Text(
              hit.clip.line.note,
              style: context.meta.copyWith(fontSize: 16),
            ),
            const Divider(height: 40),
            Wrap(
              spacing: 18,
              runSpacing: 8,
              alignment: WrapAlignment.center,
              children: [
                OutlinedButton(
                  onPressed: () => rate(false),
                  child: const Text('下次再練'),
                ),
                ActionButton('已掌握', Icons.check, () => rate(true)),
              ],
            ),
          ] else ...[
            Text(hit.article.story.title, style: context.serif(32)),
            const SizedBox(height: 28),
            if (hit.article.playable)
              Center(child: ListenButton(hit, name: '重聽原音'))
            else
              QuoteText(hit.clip.line.english),
            const SizedBox(height: 28),
            Center(
              child: ActionButton(
                '揭曉原句與翻譯',
                Icons.subtitles_outlined,
                () => setState(() => visible = true),
              ),
            ),
          ],
        ],
      ),
      width: 700,
    );
  }
}
