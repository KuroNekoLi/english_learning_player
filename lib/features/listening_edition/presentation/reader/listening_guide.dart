import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../widgets/edition_widgets.dart';
import '../../domain/news_catalog.dart';
import '../../providers/news_view_model.dart';

class GuideButton extends ConsumerWidget {
  const GuideButton(
    this.article, {
    super.key,
    required this.onOpen,
    this.inReader = false,
  });
  final Article article;
  final ValueChanged<Hit> onOpen;
  final bool inReader;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    Future<void> show() async {
      final items = ref.read(newsProvider).asData?.value ?? const <Article>[];
      final result = await showModalBottomSheet<Hit>(
        context: context,
        useSafeArea: true,
        showDragHandle: true,
        isScrollControlled: true,
        builder: (context) => _Guide(article, items, allowRelated: !inReader),
      );
      if (result == null || !context.mounted) return;
      onOpen(result);
    }

    if (inReader) {
      return IconButton(
        tooltip: '聽前導讀',
        icon: const Icon(Icons.format_list_bulleted_rounded),
        onPressed: show,
      );
    }
    return TextButton(onPressed: show, child: const Text('聽前導讀'));
  }
}

// Old editions only have a transcript. Apply the same evidence checks on both.
int? backgroundFromTranscript(Article a) {
  if (a.podcast || a.issue == null) return null;
  final preferred = a.issue!.backgroundCue;
  final context = RegExp(
    r'\b(?:because|following|previously|last (?:month|year|week)|in the wake of|as a result of|since 20\d\d)\b',
    caseSensitive: false,
  );
  final lines = a.story.lines;
  for (final i in [?preferred, ...Iterable.generate(lines.length)]) {
    if (i < 0 || i >= lines.length || i == a.target || i == a.issue!.quote) {
      continue;
    }
    final en = lines[i].english.trim(), zh = lines[i].chinese.trim();
    if (RegExp(r'^[A-Z].{12,159}[.?!]$').hasMatch(en) &&
        RegExp(r'^.{6,67}[。？！]$').hasMatch(zh) &&
        context.hasMatch(en)) {
      return i;
    }
  }
  return null;
}

class _Guide extends StatelessWidget {
  const _Guide(this.article, this.items, {required this.allowRelated});
  final Article article;
  final List<Article> items;
  final bool allowRelated;

  @override
  Widget build(BuildContext context) {
    final a = article;
    final info = a.issue!;
    final quote = info.quote;
    final background = backgroundFromTranscript(a);
    final related = allowRelated
        ? a.moments
              .map((i) => anotherVoice((article: a, index: i), items))
              .whereType<Hit>()
              .firstOrNull
        : null;
    final pair = allowRelated && a.paired
        ? items.where(a.matchesPair).firstOrNull
        : null;
    final example = allowRelated ? crossFormatExample(a, items) : null;
    final other =
        example?.hit ??
        related ??
        (pair == null ? null : (article: pair, index: pair.target));
    return SafeArea(
      top: false,
      child: ConstrainedBox(
        constraints: BoxConstraints(
          maxHeight: MediaQuery.sizeOf(context).height * .82,
        ),
        child: ListView(
          shrinkWrap: true,
          padding: const EdgeInsets.fromLTRB(24, 0, 24, 24),
          children: [
            Overline('聽前導讀　 /　${a.publisher}'),
            const SizedBox(height: 12),
            Text(a.story.title, style: context.serif(28, height: 1.15)),
            if (info.topics.isNotEmpty)
              Padding(
                padding: const EdgeInsets.only(top: 12),
                child: Text(
                  info.topics.join('　／　'),
                  style: context.meta.copyWith(height: 1.6),
                ),
              ),
            if (info.analysis?.isSynthetic == true)
              Padding(
                padding: const EdgeInsets.only(top: 8),
                child: Text('原創情境・合成語音', style: context.meta),
              ),
            if (background != null) ...[
              const SizedBox(height: 20),
              const Overline('報導背景　 /　 原文摘錄'),
              ListTile(
                contentPadding: EdgeInsets.zero,
                title: Text(
                  a.story.lines[background].chinese,
                  style: const TextStyle(height: 1.55),
                ),
                subtitle: Text('聽原句　${clock(a.starts[background])}'),
                trailing: const Icon(Icons.play_circle_outline),
                onTap: () =>
                    Navigator.pop(context, (article: a, index: background)),
              ),
            ],
            const SizedBox(height: 18),
            const Overline('帶著問題聽'),
            const SizedBox(height: 8),
            Text(
              a.podcast
                  ? '對話裡的兩個人想解決什麼問題？他們最後怎麼決定？'
                  : background != null
                  ? '這段背景和今天的消息有什麼關係？留意報導怎麼交代前因後果。'
                  : '報導一開始提到誰？接下來，哪些細節解釋了這則消息為什麼重要？',
              style: const TextStyle(height: 1.55),
            ),
            if (info.analysis?.context?.prerequisites.isNotEmpty == true) ...[
              const SizedBox(height: 16),
              const Overline('先聽懂這幾個說法'),
              for (final p in info.analysis!.context!.prerequisites)
                ListTile(
                  contentPadding: EdgeInsets.zero,
                  leading: Text(
                    p.cue < a.starts.length ? clock(a.starts[p.cue]) : '--:--',
                    style: context.meta,
                  ),
                  title: Text(p.textZh, style: const TextStyle(height: 1.5)),
                  onTap: p.cue < a.starts.length
                      ? () => Navigator.pop(context, (article: a, index: p.cue))
                      : null,
                ),
            ],
            if (quote != null &&
                quote >= 0 &&
                quote < a.story.lines.length) ...[
              const SizedBox(height: 20),
              InkWell(
                onTap: () => Navigator.pop(context, (article: a, index: quote)),
                child: Padding(
                  padding: const EdgeInsets.symmetric(vertical: 8),
                  child: Text(
                    '原文摘錄　「${a.story.lines[quote].chinese}」',
                    style: Theme.of(context).textTheme.titleMedium
                        ?.copyWith(height: 1.65),
                  ),
                ),
              ),
            ],
            const SizedBox(height: 22),
            const Overline('重點原音　 /　 點選時間回到原文'),
            const SizedBox(height: 8),
            for (final i in a.moments) ...[
              const Divider(height: 1),
              _Moment((article: a, index: i)),
            ],
            if (!allowRelated && a.notes.isNotEmpty) ...[
              const SizedBox(height: 18),
              Overline('本篇詞彙　 /　 ${a.notes.length}'),
              for (final note in a.notes)
                ListTile(
                  contentPadding: EdgeInsets.zero,
                  leading: Text(
                    clock(a.starts[note.index]),
                    style: context.meta,
                  ),
                  title: Text(note.term, style: context.serif(19)),
                  subtitle: Text(note.meaning),
                  onTap: () =>
                      Navigator.pop(context, (article: a, index: note.index)),
                ),
            ],
            if (other != null) ...[
              const SizedBox(height: 18),
              Overline(
                other.article.podcast
                    ? '延伸收聽　 /　 Podcast'
                    : '延伸收聽　 /　${other.article.publisher}',
              ),
              if (example != null)
                Padding(
                  padding: const EdgeInsets.only(top: 10),
                  child: Text('換個情境聽「${example.term}」', style: context.meta),
                ),
              ListTile(
                contentPadding: EdgeInsets.zero,
                title: Text(
                  other.article.story.title,
                  style: context.serif(20),
                ),
                subtitle: Text(
                  other.article.story.lines[other.index].english,
                  maxLines: 3,
                  overflow: TextOverflow.ellipsis,
                ),
                trailing: const Icon(Icons.arrow_forward_rounded),
                onTap: () => Navigator.pop(context, other),
              ),
            ],
          ],
        ),
      ),
    );
  }
}

class _Moment extends StatelessWidget {
  const _Moment(this.hit);
  final Hit hit;
  @override
  Widget build(BuildContext context) {
    final line = hit.article.story.lines[hit.index];
    return InkWell(
      onTap: () => Navigator.pop(context, hit),
      child: Padding(
        padding: const EdgeInsets.symmetric(vertical: 14),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              hit.timestamp,
              style: context.meta.copyWith(color: context.ink.primary),
            ),
            const SizedBox(width: 14),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    line.phrase.isEmpty ? line.english : line.phrase,
                    style: context.serif(20, height: 1.24),
                  ),
                  const SizedBox(height: 5),
                  Text(
                    line.note.isEmpty ||
                            line.note.startsWith('對照原句') ||
                            line.note.startsWith('原句與另一段')
                        ? line.chinese
                        : line.note,
                    style: context.meta.copyWith(height: 1.5),
                  ),
                ],
              ),
            ),
            const Icon(Icons.play_arrow_rounded),
          ],
        ),
      ),
    );
  }
}
