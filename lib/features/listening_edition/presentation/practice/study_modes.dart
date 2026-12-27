import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../widgets/edition_widgets.dart';
import '../../providers/news_navigation_coordinator.dart';
import 'challenge_page.dart';
import '../../domain/news_catalog.dart';
import '../widgets/news_widgets.dart';

final _contrastMarker = RegExp(
  r'\b(but|however|yet|although|though|instead|despite|nevertheless)\b',
  caseSensitive: false,
);
final _speakerPrefix = RegExp(
  r'^([A-Z][A-Z0-9_ .-]{1,20}|Speaker\s+\d+)\s*:\s*',
);

class ContextContrast {
  const ContextContrast({
    required this.article,
    required this.prevCue,
    required this.pivotCue,
    required this.nextCue,
    required this.marker,
  });
  final Article article;
  final int prevCue, pivotCue, nextCue;
  final String marker;
}

/// Locates a real discourse turn with bilingual context. Returns null rather than
/// fabricating contrast cues when evidence is absent.
ContextContrast? buildContextContrast(Article article) {
  final lines = article.story.lines;
  if (lines.length < 3 || article.issue == null) return null;
  for (var i = 1; i < lines.length - 1; i++) {
    final en = lines[i].english.trim();
    final zh = lines[i].chinese.trim();
    if (en.length < 16 || zh.isEmpty) continue;
    if (lines[i - 1].chinese.isEmpty || lines[i + 1].chinese.isEmpty) continue;
    final complete = RegExp(r'''[.!?][”"')]*$''');
    if (!complete.hasMatch(lines[i - 1].english.trim()) ||
        !complete.hasMatch(en) ||
        !complete.hasMatch(lines[i + 1].english.trim())) {
      continue;
    }
    final m = _contrastMarker.firstMatch(en);
    if (m == null) continue;
    return ContextContrast(
      article: article,
      prevCue: i - 1,
      pivotCue: i,
      nextCue: i + 1,
      marker: m.group(0)!,
    );
  }
  return null;
}

class SpeakerPerspective {
  const SpeakerPerspective({required this.speaker, required this.cue});
  final String speaker;
  final int cue;
}

/// Single-article speaker contrast ONLY when reliable distinct speaker prefixes exist.
List<SpeakerPerspective> buildSpeakerContrast(Article article) {
  final lines = article.story.lines;
  final seen = <String, int>{};
  for (var i = 0; i < lines.length; i++) {
    if (lines[i].chinese.isEmpty) continue;
    final m = _speakerPrefix.firstMatch(lines[i].english.trim());
    if (m == null) continue;
    final speaker = m.group(1)!.trim().toUpperCase();
    seen.putIfAbsent(speaker, () => i);
    if (seen.length == 2) break;
  }
  if (seen.length < 2) return const [];
  return [
    for (final e in seen.entries)
      SpeakerPerspective(speaker: e.key, cue: e.value),
  ];
}

class StudyModeStrip extends ConsumerWidget {
  const StudyModeStrip(this.article, {super.key, this.pairedArticle});
  final Article article;
  final Article? pairedArticle;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final contrast = buildContextContrast(article);
    final speakers = pairedArticle == null
        ? buildSpeakerContrast(article)
        : const <SpeakerPerspective>[];
    final has30s = article.feature != null;
    if (!has30s &&
        contrast == null &&
        pairedArticle == null &&
        speakers.length < 2) {
      return const SizedBox.shrink();
    }
    return Padding(
      padding: const EdgeInsets.only(top: 10, bottom: 6),
      child: Wrap(
        spacing: 8,
        runSpacing: 6,
        crossAxisAlignment: WrapCrossAlignment.center,
        children: [
          Text('延伸練習', style: context.meta),
          if (has30s)
            OutlinedButton.icon(
              icon: const Icon(Icons.bolt_rounded, size: 17),
              label: Text(article.playable ? '聽一句，選意思' : '讀一句，選意思'),
              onPressed: () => pushNews(context, ref, ChallengePage(article)),
            ),
          if (contrast != null)
            OutlinedButton.icon(
              icon: const Icon(Icons.swap_horiz_rounded, size: 17),
              label: const Text('聽懂轉折'),
              onPressed: () =>
                  pushNews(context, ref, ContextContrastPage(contrast)),
            ),
          if (pairedArticle != null)
            OutlinedButton.icon(
              icon: const Icon(Icons.compare_arrows_rounded, size: 17),
              label: Text(pairedArticle!.pairLabel),
              onPressed: () =>
                  pushNews(context, ref, ComparePage(pairedArticle!)),
            )
          else if (speakers.length >= 2)
            OutlinedButton.icon(
              icon: const Icon(Icons.record_voice_over_outlined, size: 17),
              label: const Text('兩人怎麼說'),
              onPressed: () => pushNews(
                context,
                ref,
                SpeakerContrastPage(article, speakers),
              ),
            ),
        ],
      ),
    );
  }
}

class ContextContrastPage extends ConsumerStatefulWidget {
  const ContextContrastPage(this.contrast, {super.key});
  final ContextContrast contrast;
  @override
  ConsumerState<ContextContrastPage> createState() =>
      _ContextContrastPageState();
}

class _ContextContrastPageState extends ConsumerState<ContextContrastPage> {
  bool showZh = false;
  String? picked;

  @override
  Widget build(BuildContext context) {
    final c = widget.contrast;
    final a = c.article;
    final middle = a.story.lines[c.pivotCue].english.toLowerCase();
    final choices = [
      c.marker.toLowerCase(),
      ...[
        'but',
        'however',
        'instead',
        'although',
        'yet',
      ].where((s) => !middle.contains(s)).take(2),
    ]..sort();
    final items = [
      (label: '轉折前', cue: c.prevCue),
      (label: '轉折句', cue: c.pivotCue),
      (label: '轉折後', cue: c.nextCue),
    ];
    return Desk(
      '聽懂轉折',
      Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Overline(a.publisher),
          const SizedBox(height: 10),
          Text(a.story.title, style: context.serif(26, height: 1.15)),
          const SizedBox(height: 10),
          Text('先依序聽完，找出語氣改變的位置。', style: context.meta.copyWith(fontSize: 15)),
          const Divider(height: 30),
          for (final (i, entry) in items.indexed) ...[
            Row(
              children: [
                ListenButton((
                  article: a,
                  index: entry.cue,
                ), name: '聽第 ${i + 1} 句'),
                const SizedBox(width: 12),
                Expanded(
                  child: Text('${entry.label}　${clock(a.starts[entry.cue])}'),
                ),
              ],
            ),
            if (picked != null || showZh) ...[
              const SizedBox(height: 8),
              QuoteText(
                a.story.lines[entry.cue].english,
                phrase: i == 1 ? c.marker : '',
                size: 20,
              ),
              if (showZh)
                Text(
                  a.story.lines[entry.cue].chinese,
                  style: context.meta.copyWith(fontSize: 16),
                ),
            ],
            const Divider(height: 18),
          ],
          if (picked == null && !showZh) ...[
            Text('第二句用了哪個轉折詞？', style: context.serif(21)),
            Wrap(
              spacing: 8,
              children: [
                for (final term in choices)
                  OutlinedButton(
                    onPressed: () => setState(() => picked = term),
                    child: Text(term),
                  ),
              ],
            ),
          ] else
            Text(
              '${picked == c.marker.toLowerCase() ? "聽對了。" : ""}「${c.marker}」帶出不同方向，對照第一句與第二句的意思。',
              style: context.meta.copyWith(fontSize: 16),
            ),
          Wrap(
            alignment: WrapAlignment.spaceBetween,
            runSpacing: 8,
            children: [
              TextButton(
                onPressed: () => setState(() => showZh = !showZh),
                child: Text(showZh ? '隱藏翻譯' : '顯示翻譯'),
              ),
              ActionButton(
                '從轉折前連聽原音',
                Icons.play_arrow_rounded,
                () =>
                    openArticleViaCoordinator(context, ref, a, index: c.prevCue),
              ),
            ],
          ),
        ],
      ),
      width: 720,
    );
  }
}

class SpeakerContrastPage extends ConsumerWidget {
  const SpeakerContrastPage(this.article, this.speakers, {super.key});
  final Article article;
  final List<SpeakerPerspective> speakers;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    return Desk(
      '通勤聽立場',
      Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Overline(article.publisher),
          const SizedBox(height: 10),
          Text(article.story.title, style: context.serif(26, height: 1.15)),
          const SizedBox(height: 10),
          Text(
            '同一篇教材中的不同說話者。點播放比較兩段說法與語氣。',
            style: context.meta.copyWith(fontSize: 15),
          ),
          const Divider(height: 30),
          for (final sp in speakers) ...[
            Overline('${sp.speaker}　/　${clock(article.starts[sp.cue])}'),
            Example(
              (article: article, index: sp.cue),
              onOpen: () => openArticleViaCoordinator(
                context,
                ref,
                article,
                index: sp.cue,
              ),
            ),
            const Divider(height: 24),
          ],
        ],
      ),
      width: 720,
    );
  }
}
