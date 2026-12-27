import 'dart:math';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../widgets/edition_widgets.dart';
import '../../domain/news_catalog.dart';
import '../../providers/news_view_model.dart';
import '../widgets/news_widgets.dart';

typedef Gap = ({Hit hit, String missing, String masked, List<String> options});

/// Source-bound recall: every possible answer is a word from this transcript.
List<Gap> makeGaps(Article article, int start) {
  final lines = article.story.lines;
  final pattern = RegExp(r"\b[A-Za-z]{4,}\b");
  final vocabulary = {
    for (final l in lines)
      for (final m in pattern.allMatches(l.english)) m[0]!.toLowerCase(),
  };
  final result = <Gap>[];
  if (vocabulary.length < 3) return result;
  for (int n = 0; n < lines.length && result.length < 3; n++) {
    final i = (start + n) % lines.length;
    final line = lines[i];
    if (line.chinese.isEmpty) continue;
    final words = pattern
        .allMatches(line.english)
        .where((m) => m[0]![0] == m[0]![0].toLowerCase())
        .toList();
    if (words.isEmpty) continue;
    words.sort((a, b) => b[0]!.length.compareTo(a[0]!.length));
    final word = words.first;
    final answer = word[0]!;
    final others = vocabulary
        .where((x) => x != answer && !line.english.toLowerCase().contains(x))
        .toList();
    if (others.length < 2) continue;
    final random = Random(i + article.id % 999);
    others.shuffle(random);
    result.add((
      hit: (article: article, index: i),
      missing: answer,
      masked: line.english.replaceRange(word.start, word.end, '_____'),
      options: [answer, ...others.take(2)]..shuffle(random),
    ));
  }
  return result;
}

class GapPage extends ConsumerStatefulWidget {
  const GapPage(this.article, this.start, {super.key});
  final Article article;
  final int start;
  @override
  ConsumerState<GapPage> createState() => _GapState();
}

class _GapState extends ConsumerState<GapPage> {
  late final gaps = makeGaps(widget.article, widget.start);
  int index = 0, score = 0;
  bool solved = false;
  final wrong = <String>{};
  void choose(String s) {
    final g = gaps[index];
    if (s == g.missing) {
      setState(() {
        solved = true;
        if (wrong.isEmpty) score++;
      });
    } else {
      ref.markHard(g.hit);
      setState(() => wrong.add(s));
    }
  }

  @override
  Widget build(BuildContext context) {
    if (gaps.isEmpty) {
      return const Desk('原句填空', Text('這份字幕裡可配對的英文單字太少。可以先把句子加入收藏，遮住翻譯自測。'));
    }
    if (index == gaps.length) {
      return Desk(
        '原句填空',
        Column(
          children: [
            Text(
              '第一次就答對了 $score / $index 題',
              style: Theme.of(context).textTheme.headlineSmall,
            ),
            const SizedBox(height: 16),
            Text(score < index ? '答錯的句子已加入「我的複習」。' : '這一組都掌握了！'),
            const SizedBox(height: 24),
            ActionButton('回雙語稿', Icons.check, () => Navigator.pop(context)),
          ],
        ),
      );
    }
    final gap = gaps[index];
    final hit = gap.hit;
    return Desk(
      '原句填空　${index + 1} / ${gaps.length}',
      Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Overline('${widget.article.story.title}　 /　 ${hit.timestamp}'),
          const SizedBox(height: 20),
          QuoteText(
            solved ? hit.clip.line.english : gap.masked,
            phrase: solved ? gap.missing : '',
            size: 28,
          ),
          const SizedBox(height: 18),
          Text(
            hit.clip.line.chinese,
            style: context.meta.copyWith(fontSize: 17),
          ),
          const Divider(height: 40),
          if (!solved) ...[
            Wrap(
              spacing: 12,
              runSpacing: 10,
              children: [
                for (final word in gap.options)
                  OutlinedButton(
                    onPressed: wrong.contains(word) ? null : () => choose(word),
                    child: Text(
                      word,
                      style: TextStyle(
                        fontSize: 18,
                        decoration: wrong.contains(word)
                            ? TextDecoration.lineThrough
                            : null,
                      ),
                    ),
                  ),
              ],
            ),
            const SizedBox(height: 16),
            Text(
              wrong.isEmpty ? '根據中文提示，選出英文原句裡的字。' : '再試一次。這句已加入「我的複習」。',
              style: context.meta,
            ),
          ] else
            Wrap(
              spacing: 12,
              runSpacing: 12,
              children: [
                ActionButton(
                  index + 1 == gaps.length ? '看結果' : '下一題',
                  Icons.arrow_forward,
                  () {
                    ref.stopNews();
                    setState(() {
                      index++;
                      wrong.clear();
                      solved = false;
                    });
                  },
                ),
                SaveButton(hit.clip.key, sentence: true),
              ],
            ),
          if (widget.article.playable)
            Padding(
              padding: const EdgeInsets.only(top: 20),
              child: Align(
                alignment: Alignment.centerLeft,
                child: ListenButton(hit),
              ),
            ),
        ],
      ),
      width: 760,
    );
  }
}
