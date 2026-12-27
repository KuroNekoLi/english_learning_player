import 'dart:math';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../../providers/edition_view_model.dart';
import '../widgets/edition_widgets.dart';
import '../../providers/practice_view_model.dart';
import '../reader/article_player_route.dart';
import '../../domain/news_catalog.dart';
import '../../providers/news_view_model.dart';
import '../widgets/news_widgets.dart';
import '../../domain/vocabulary.dart';
import '../reader/term_bookmark.dart';

/// Build a round only when the filtered selection has valid questions.
class RoundButton extends ConsumerWidget {
  const RoundButton(this.targets, this.pool, {super.key, this.revisit = false});
  final List<WordUse> targets, pool;
  final bool revisit;
  @override
  Widget build(BuildContext context, WidgetRef ref) {
    if (targets.isEmpty) return const SizedBox.shrink();
    final seed =
        DateTime.now().millisecondsSinceEpoch ~/ Duration.millisecondsPerDay;
    final questions = listeningRound(
      targets,
      pool,
      seed: seed,
      revisit: revisit,
    );
    if (questions.isEmpty) return const SizedBox.shrink();
    return ActionButton(
      '聽辨 ${questions.length} 題',
      Icons.headphones_rounded,
      () {
        final run = DateTime.now().microsecondsSinceEpoch;
        final round = listeningRound(
          [...targets]..shuffle(Random(run)),
          pool,
          seed: run,
          revisit: revisit,
        );
        pushNews(
          context,
          ref,
          WordPractice(
            round.length == questions.length ? round : questions,
            revisit: revisit,
          ),
        );
      },
    );
  }
}

class WordPractice extends ConsumerStatefulWidget {
  const WordPractice(this.questions, {super.key, this.revisit = false});
  final List<ListeningQuestion> questions;
  final bool revisit;
  @override
  ConsumerState<WordPractice> createState() => _RoundState();
}

class _RoundState extends ConsumerState<WordPractice> {
  int index = 0;
  int skipped = 0;
  String? answer;
  bool hint = false;
  final missed = <ListeningQuestion>[];
  ListeningQuestion get current => widget.questions[index];

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) ref.play(current.heard.hit);
    });
  }

  int independent = 0;
  bool usedHint = false;
  bool _replayed = false;

  void choose(String option) {
    if (answer != null) return;
    final correct = option == current.heard.term;
    final playback = ref.read(practiceProvider);
    if (!playback.completed(current.heard.hit.clip.key)) return;
    final slowed = playback.modifiedSpeed || playback.speed != 1;
    final materialId = current.heard.article.issue?.materialId ?? '';
    final wpm = current.heard.article.issue?.analysis?.pace?.wpm ?? 0;
    final contextType = current.heard != current.original
        ? 'revisit_new'
        : (widget.revisit || current.heard.article.podcast
              ? 'revisit_same'
              : 'news');
    if (materialId.isNotEmpty) {
      ref
          .read(editionProvider.notifier)
          .recordFirstListen(
            FirstListenRecord(
              materialId: materialId,
              attemptKey:
                  '$materialId/${current.heard.article.issue?.subtitleSha256}/${current.heard.hit.index}',
              wpm: wpm,
              correct: correct,
              assisted: usedHint,
              slowed: slowed,
              replayed: _replayed || playback.replayed,
              contextType: contextType,
              atMs: DateTime.now().millisecondsSinceEpoch,
            ),
          );
    }
    ref
        .read(editionProvider.notifier)
        .rateTerm(current.original.key, correct, DateTime.now());
    setState(() {
      if (!correct) missed.add(current);
      if (correct && !usedHint && !_replayed && !playback.replayed && !slowed) {
        independent++;
      }
      answer = option;
    });
  }

  void advance() {
    ref.stopNews();
    setState(() {
      index++;
      answer = null;
      hint = false;
      usedHint = false;
      _replayed = false;
    });
    if (index < widget.questions.length) ref.play(current.heard.hit);
  }

  @override
  Widget build(BuildContext context) {
    final total = widget.questions.length;
    if (index == total) {
      return Desk(
        key: ValueKey(index),
        '原音聽辨',
        Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const Overline('本輪結果'),
            const SizedBox(height: 20),
            Text(
              '答對 ${total - missed.length - skipped} / $total',
              style: context.serif(40),
            ),
            const SizedBox(height: 14),
            Text('無提示答對 $independent 題', style: context.meta),
            if (skipped > 0) Text('跳過 $skipped 題', style: context.meta),
            Text(
              missed.isEmpty
                  ? (skipped > 0 ? '有空再回來聽一遍。' : '這輪全對。回到教材，試著跟上整段原音。')
                  : '以下詞語已加入「複習」。',
              style: context.meta.copyWith(fontSize: 16),
            ),
            for (final q in missed)
              ListTile(
                contentPadding: EdgeInsets.zero,
                leading: ListenButton(q.heard.hit),
                title: Text(q.original.term, style: context.serif(22)),
                subtitle: Text(q.original.note.meaning),
              ),
            const Divider(height: 44),
            ActionButton('完成', Icons.done, () => Navigator.pop(context)),
          ],
        ),
        width: 620,
      );
    }
    final q = current;
    final use = q.heard, hit = use.hit;
    ref.listen(practiceProvider, (prev, next) {
      if (next.completed(hit.clip.key) &&
          prev?.completed(hit.clip.key) != true) {
        _replayed =
            ref.read(editionProvider.notifier).previouslyHeard(hit.clip.key) ||
            _replayed;
      }
    });
    final revealed = answer != null;
    final correct = answer == use.term;
    final retained = ref.watch(
      editionProvider.select((j) => j.saved.contains(q.original.key)),
    );
    final practice = ref.watch(practiceProvider);
    final isCurrent =
        practice.queue.isNotEmpty && practice.current.key == hit.clip.key;
    return Desk(
      key: ValueKey(index),
      '原音聽辨',
      Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Overline('${index + 1}  /  $total　　${use.article.publisher}'),
          const SizedBox(height: 16),
          Text('剛才聽到了哪個說法？', style: context.serif(27, height: 1.25)),
          const SizedBox(height: 16),
          Row(
            children: [
              ListenButton(hit, name: '重聽原音'),
              TextButton.icon(
                onPressed: () {
                  _replayed = true;
                  ref.play(hit);
                },
                icon: const Icon(Icons.replay_rounded),
                label: const Text('從頭聽'),
              ),
              if (isCurrent)
                TextButton(
                  onPressed: ref.read(practiceProvider.notifier).speed,
                  child: Text('${practice.speed}×'),
                ),
            ],
          ),
          if (!revealed && !practice.error && !practice.completed(hit.clip.key))
            Text('聽完再選答案', style: context.meta),
          if (isCurrent && practice.error) const Text('原音載入失敗。請重試，或跳過這題。'),
          if (hint && !revealed)
            Padding(
              padding: const EdgeInsets.only(top: 16),
              child: Text(
                hit.clip.line.english.replaceAll(
                  RegExp(RegExp.escape(use.term), caseSensitive: false),
                  '_______',
                ),
                style: context.serif(21),
              ),
            ),
          const SizedBox(height: 20),
          for (final (i, option) in q.options.indexed) ...[
            const Divider(height: 1),
            Material(
              color: revealed && option == use.term
                  ? context.ink.activeSubtitle
                  : Colors.transparent,
              child: ListTile(
                onTap: revealed || !practice.completed(hit.clip.key)
                    ? null
                    : () => choose(option),
                leading: Text(['A', 'B', 'C'][i], style: context.meta),
                title: Text(option, style: context.serif(22)),
                trailing: revealed && (option == use.term || option == answer)
                    ? Icon(
                        option == use.term ? Icons.check_circle : Icons.close,
                        color: option == use.term
                            ? context.ink.primary
                            : Theme.of(context).colorScheme.error,
                      )
                    : null,
              ),
            ),
          ],
          const Divider(height: 1),
          const SizedBox(height: 18),
          if (!revealed)
            Wrap(
              alignment: WrapAlignment.spaceBetween,
              children: [
                TextButton(
                  onPressed: () => setState(() {
                    hint = !hint;
                    usedHint = true;
                  }),
                  child: Text(hint ? '收起提示' : '看挖空原句'),
                ),
                TextButton(
                  onPressed: () {
                    skipped++;
                    advance();
                  },
                  child: const Text('跳過'),
                ),
              ],
            )
          else ...[
            Row(
              children: [
                Expanded(
                  child: Text(
                    correct
                        ? (retained ? '答對了，明天再練' : '答對了')
                        : (retained ? '再聽一次，已加入複習' : '再聽一次'),
                    style: TextStyle(
                      color: context.ink.primary,
                      fontWeight: FontWeight.bold,
                    ),
                  ),
                ),
                TermBookmark(q.original),
              ],
            ),
            QuoteText(hit.clip.line.english, phrase: use.term),
            const SizedBox(height: 8),
            Text(
              hit.clip.line.chinese,
              style: context.meta.copyWith(fontSize: 16),
            ),
            const SizedBox(height: 10),
            Text(
              use.gloss,
              style: TextStyle(color: context.ink.primary, height: 1.6),
            ),
            if (use != q.original)
              ListTile(
                contentPadding: EdgeInsets.zero,
                leading: ListenButton(q.original.hit),
                title: const Text('比較收藏原音'),
                subtitle: Text(q.original.hit.clip.line.english),
              ),
            const SizedBox(height: 16),
            Wrap(
              alignment: WrapAlignment.spaceBetween,
              crossAxisAlignment: WrapCrossAlignment.center,
              children: [
                TextButton(
                  onPressed: () => openArticlePlayer(
                    context,
                    ref,
                    use.article,
                    index: hit.index,
                  ),
                  child: const Text('聽前後文'),
                ),
                ActionButton(
                  index + 1 == total ? '看結果' : '下一題',
                  Icons.arrow_forward,
                  advance,
                ),
              ],
            ),
          ],
        ],
      ),
      width: 620,
    );
  }
}
