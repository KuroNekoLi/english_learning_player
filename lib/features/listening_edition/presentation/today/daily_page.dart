import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../widgets/edition_widgets.dart';
import '../../domain/news_catalog.dart';
import '../../providers/news_view_model.dart';
import '../widgets/news_widgets.dart';
import '../reader/article_player_route.dart';

List<Hit> dailyPicks(List<Article> items, DateTime now) {
  final day =
      DateTime.utc(now.year, now.month, now.day).millisecondsSinceEpoch ~/
      Duration.millisecondsPerDay;
  final result = <Hit>[];
  final extras = <Hit>[];
  for (int n = 0; n < items.length && result.length < 3; n++) {
    final a = items[(day + n) % items.length];
    final candidates = <int>[];
    for (final (i, line) in a.story.lines.indexed) {
      if (line.phrase.isNotEmpty &&
          line.chinese.isNotEmpty &&
          line.english.length <= 165 &&
          a.ends[i] - a.starts[i] <= 12000 &&
          RegExp(r'^[A-Z].*[.?!]$').hasMatch(line.english)) {
        candidates.add(i);
      }
    }
    if (candidates.isNotEmpty) {
      final start = (day ~/ items.length) % candidates.length;
      result.add((article: a, index: candidates[start]));
      for (var i = 1; i < candidates.length && i < 4; i++) {
        extras.add((
          article: a,
          index: candidates[(start + i) % candidates.length],
        ));
      }
    }
  }
  return [...result, ...extras.take(3 - result.length)];
}

class DailyStrip extends ConsumerWidget {
  const DailyStrip(this.picks, {super.key});
  final List<Hit> picks;
  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final time = picks.fold<int>(
      0,
      (sum, h) => sum + h.article.ends[h.index] - h.article.starts[h.index],
    );
    final audio = picks.every((h) => h.article.playable);
    return DecoratedBox(
      decoration: BoxDecoration(
        border: Border(bottom: BorderSide(color: context.ink.textSecondary)),
      ),
      child: Padding(
        padding: const EdgeInsets.symmetric(vertical: 15),
        child: Wrap(
          alignment: WrapAlignment.spaceBetween,
          crossAxisAlignment: WrapCrossAlignment.center,
          spacing: 16,
          runSpacing: 8,
          children: [
            Wrap(
              crossAxisAlignment: WrapCrossAlignment.center,
              spacing: 18,
              runSpacing: 5,
              children: [
                Text(
                  '每日三句',
                  style: TextStyle(
                    fontWeight: FontWeight.bold,
                    fontSize: 19,
                    color: context.ink.primary,
                  ),
                ),
                Wrap(
                  spacing: 12,
                  runSpacing: 4,
                  children: [
                    for (final (i, h) in picks.indexed)
                      Text(
                        '${i == 0 ? "" : " /  "}${h.clip.line.phrase}',
                        style: context.serif(19),
                      ),
                  ],
                ),
              ],
            ),
            TextButton.icon(
              onPressed: () => pushNews(context, ref, DailyPage(picks)),
              icon: Icon(audio ? Icons.headphones : Icons.subject),
              label: Text(audio ? '聽 ${(time / 1000).round()} 秒原音' : '練習三句'),
            ),
          ],
        ),
      ),
    );
  }
}

class DailyPage extends ConsumerStatefulWidget {
  const DailyPage(this.picks, {super.key});
  final List<Hit> picks;
  @override
  ConsumerState<DailyPage> createState() => _DailyState();
}

class _DailyState extends ConsumerState<DailyPage> {
  int step = 0;
  bool shown = false;
  Hit get hit => widget.picks[step];
  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) ref.play(hit);
    });
  }

  void advance() {
    ref.stopNews();
    if (step == widget.picks.length - 1) {
      Navigator.pop(context);
      return;
    }
    setState(() {
      step++;
      shown = false;
    });
    ref.play(hit);
  }

  @override
  Widget build(BuildContext context) {
    final a = hit.article;
    final line = hit.clip.line;
    return Desk(
      '每日三句',
      Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Overline('0${step + 1}   /   03　　${a.publisher}'),
          const SizedBox(height: 16),
          Text(a.story.title, style: context.serif(32)),
          const SizedBox(height: 18),
          Cover(a, ratio: 2.5),
          const SizedBox(height: 20),
          if (!shown) ...[
            if (a.playable)
              Row(
                children: [
                  ListenButton(hit, name: '重聽這句'),
                  const SizedBox(width: 14),
                  const Expanded(child: Text('你聽到了哪個說法？')),
                ],
              )
            else
              QuoteText(line.english),
            const SizedBox(height: 24),
            ActionButton(
              '揭曉這一句',
              Icons.visibility_outlined,
              () => setState(() => shown = true),
            ),
          ] else ...[
            Example(
              hit,
              phrase: line.phrase,
              onOpen: () =>
                  openArticlePlayer(context, ref, a, index: hit.index),
            ),
            Text(line.note, style: const TextStyle(fontSize: 16, height: 1.65)),
            const SizedBox(height: 24),
            Wrap(
              spacing: 12,
              runSpacing: 8,
              children: [
                ActionButton(
                  step == 2 ? '完成三句' : '下一句',
                  Icons.arrow_forward,
                  advance,
                ),
                TextButton(
                  onPressed: () {
                    ref.markHard(hit);
                    advance();
                  },
                  child: const Text('加入複習並繼續'),
                ),
              ],
            ),
          ],
        ],
      ),
      width: 680,
    );
  }
}
