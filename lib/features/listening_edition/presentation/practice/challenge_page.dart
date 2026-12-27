import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../widgets/edition_widgets.dart';
import '../../providers/edition_view_model.dart';
import '../../providers/practice_view_model.dart';
import '../../domain/listening_picks.dart';
import '../../domain/news_catalog.dart';
import '../../providers/news_view_model.dart';
import '../widgets/news_widgets.dart';
import '../../providers/news_navigation_coordinator.dart';

class ChallengePage extends ConsumerStatefulWidget {
  const ChallengePage(this.item, {super.key});
  final Article item;
  @override
  ConsumerState<ChallengePage> createState() => _ChallengeState();
}

class _ChallengeState extends ConsumerState<ChallengePage> {
  Article get a => widget.item;
  Feature get task => a.feature!;
  Hit get sample => (article: a, index: a.sampleIndex);
  Hit get evidence => (article: a, index: a.target);
  final misses = <int>{};
  bool solved = false;
  bool _recorded = false;
  bool _replayed = false;
  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted && a.playable) ref.play(sample);
    });
  }

  void _recordAttempt(bool correct) {
    if (_recorded || a.podcast || a.issue == null) return;
    _recorded = true;
    final wpm =
        a.issue?.analysis?.pace?.wpm ?? ListeningProfile.measure(a)?.wpm ?? 0;
    final playback = ref.read(practiceProvider);
    if (!playback.completed(sample.clip.key)) return;
    final slowed = playback.modifiedSpeed || playback.speed != 1;
    ref
        .read(editionProvider.notifier)
        .recordFirstListen(
          FirstListenRecord(
            materialId: a.issue!.materialId,
            attemptKey:
                '${a.issue!.materialId}/${a.issue!.subtitleSha256}/${sample.index}',
            wpm: wpm,
            correct: correct,
            assisted: misses.isNotEmpty || !a.playable,
            slowed: slowed,
            replayed: _replayed || playback.replayed,
            contextType: 'news',
            atMs: DateTime.now().millisecondsSinceEpoch,
          ),
        );
  }

  void _answer(int i) {
    if (solved) return;
    if (i == task.answer) {
      _recordAttempt(true);
      ref.read(editionProvider.notifier).finish(a.story);
      setState(() => solved = true);
    } else {
      _recordAttempt(false);
      ref.markHard(evidence);
      setState(() => misses.add(i));
      ref.play(evidence);
    }
  }

  @override
  Widget build(BuildContext context) {
    final ready =
        !a.playable || ref.watch(practiceProvider).completed(sample.clip.key);
    ref.listen(practiceProvider, (prev, next) {
      if (next.completed(sample.clip.key) &&
          prev?.completed(sample.clip.key) != true) {
        _replayed =
            ref
                .read(editionProvider.notifier)
                .previouslyHeard(sample.clip.key) ||
            _replayed;
      }
    });
    final compact = MediaQuery.sizeOf(context).width < 600 || context.largeType;
    return Desk(
      a.podcast ? '節目挑戰' : '新聞挑戰',
      Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              SizedBox(width: compact ? 90 : 162, child: Cover(a, ratio: 1.55)),
              const SizedBox(width: 18),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      a.story.title,
                      style: context.serif(compact ? 22 : 31),
                    ),
                    const SizedBox(height: 6),
                    Text(
                      a.playable
                          ? '${a.issue?.publisher ?? "新聞原音"}　/　${a.seconds} 秒'
                          : '閱讀題　/　雙語字幕',
                      style: context.meta,
                    ),
                  ],
                ),
              ),
              if (a.playable)
                OutlinedButton.icon(
                  onPressed: () {
                    setState(() => _replayed = true);
                    ref.play(sample);
                  },
                  icon: const Icon(Icons.replay_rounded, size: 18),
                  label: const Text('重聽題目'),
                ),
            ],
          ),
          const Divider(height: 40),
          if (!a.playable) QuoteText(evidence.clip.line.english),
          Text(
            task.question,
            style: TextStyle(
              fontSize: compact ? 22 : 27,
              fontWeight: FontWeight.w600,
              height: 1.45,
            ),
          ),
          const SizedBox(height: 20),
          if (!solved && !ready)
            Text(
              ref.watch(practiceProvider).error ? "原音無法播放，請按重聽題目。" : "聽完再選答案",
              style: context.meta,
            ),
          if (!solved) ...[
            for (final (i, label) in task.options.indexed)
              Padding(
                padding: const EdgeInsets.only(bottom: 12),
                child: OutlinedButton(
                  style: OutlinedButton.styleFrom(
                    alignment: Alignment.centerLeft,
                    padding: const EdgeInsets.symmetric(
                      horizontal: 18,
                      vertical: 16,
                    ),
                  ),
                  onPressed: !ready || misses.contains(i)
                      ? null
                      : () => _answer(i),
                  child: Text(
                    '${"ABC"[i]}　　 $label',
                    style: TextStyle(
                      fontSize: 17,
                      decoration: misses.contains(i)
                          ? TextDecoration.lineThrough
                          : null,
                    ),
                  ),
                ),
              ),
            if (misses.isNotEmpty)
              Semantics(
                liveRegion: true,
                child: Text(
                  a.playable ? '再聽一次關鍵句。這句已放進「我的複習」。' : '再讀一次。這句已放進「我的複習」。',
                  style: TextStyle(color: context.ink.primary),
                ),
              ),
          ] else ...[
            Text(
              '答對了　·　${task.options[task.answer]}',
              style: TextStyle(
                color: context.ink.primary,
                fontSize: 18,
                fontWeight: FontWeight.w600,
              ),
            ),
            const SizedBox(height: 18),
            ColoredBox(
              color: context.ink.activeSubtitle,
              child: Padding(
                padding: const EdgeInsets.symmetric(horizontal: 18),
                child: Example(evidence, phrase: evidence.clip.line.phrase),
              ),
            ),
            const SizedBox(height: 16),
            Text(task.why, style: const TextStyle(fontSize: 16, height: 1.6)),
            if (a.issue != null) ...[
              const SizedBox(height: 14),
              Text(
                '${a.publisher}  /  ${a.issue!.original}',
                style: context.meta,
              ),
            ],
            const SizedBox(height: 20),
            Wrap(
              spacing: 14,
              runSpacing: 8,
              children: [
                ActionButton(
                  '回到原文',
                  Icons.subject,
                  () => openArticleViaCoordinator(
                    context,
                    ref,
                    a,
                    index: a.target,
                  ),
                ),
                if (a.paired &&
                    (ref
                            .watch(newsProvider)
                            .asData
                            ?.value
                            .where(a.matchesPair)
                            .length ==
                        1))
                  TextButton(
                    onPressed: () => pushNews(context, ref, ComparePage(a)),
                    child: Text(a.playable ? a.pairLabel : '跨篇對讀'),
                  ),
              ],
            ),
          ],
          if (a.playable && !solved)
            Align(
              alignment: Alignment.centerLeft,
              child: TextButton.icon(
                onPressed: () => ref.read(practiceProvider.notifier).speed(),
                icon: const Icon(Icons.speed),
                label: Text('調整語速　${ref.watch(practiceProvider).speed}×'),
              ),
            ),
        ],
      ),
      width: 720,
    );
  }
}

class ComparePage extends ConsumerWidget {
  const ComparePage(this.anchor, {super.key});
  final Article anchor;
  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final items =
        ref
            .watch(newsProvider)
            .requireValue
            .where((a) => a.id == anchor.id || anchor.matchesPair(a))
            .toList()
          ..sort(
            (a, b) => (a.issue?.pair ?? '').compareTo(b.issue?.pair ?? ''),
          );
    if (items.length != 2) return const Desk('同題對讀', Text('這期對照已更新，請返回首頁。'));
    final narrow = MediaQuery.sizeOf(context).width < 800 || context.largeType;
    Widget segment(Article a) {
      final first = items.first == a;
      final info = a.issue;
      final hit = (
        article: a,
        index: info != null
            ? a.target
            : first
            ? 0
            : 1,
      );
      return Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          if (info != null) ...[
            Cover(a, ratio: 16 / 9),
            const SizedBox(height: 16),
            Overline(info.pair),
          ] else
            Overline(first ? 'A　描述失控' : 'B　呼籲管控'),
          const SizedBox(height: 16),
          Text(
            info != null
                ? a.story.title
                : first
                ? 'evade control'
                : 'rein in',
            style: context.serif(24),
          ),
          const SizedBox(height: 4),
          Example(
            hit,
            phrase: info != null
                ? hit.clip.line.phrase
                : first
                ? 'evading human control'
                : 'rein in',
            onOpen: () =>
                openArticleViaCoordinator(context, ref, a, index: hit.index),
          ),
          Text(
            info != null
                ? a.feature!.why
                : first
                ? 'evade 著重「逃脫」這個動作。留意主播用 quote 標出引述。'
                : 'rein 原指馬的韁繩。用 rein in 表達「把發展速度控制下來」。',
            style: context.meta.copyWith(fontSize: 15),
          ),
        ],
      );
    }

    return Desk(
      items.every((a) => a.playable) ? anchor.pairLabel : '跨篇對讀',
      Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text(
            items.first.issue?.compare ?? '同樣談 AI，兩種說法',
            style: TextStyle(
              fontSize: narrow ? 24 : 32,
              fontWeight: FontWeight.w600,
            ),
          ),
          const SizedBox(height: 12),
          Text(
            items.first.issue?.intro ?? '一則描述正在發生的事，另一則指出該採取的行動。',
            style: context.meta.copyWith(fontSize: 16),
          ),
          if (items.every((a) => a.playable))
            Align(
              alignment: Alignment.centerLeft,
              child: TextButton.icon(
                onPressed: () => ref.read(practiceProvider.notifier).review([
                  for (final a in items) a.story.clip(a.target),
                ], continuous: true),
                icon: const Icon(Icons.playlist_play_rounded),
                label: const Text('依序聽兩段'),
              ),
            ),
          const Divider(height: 32),
          if (narrow)
            for (final a in items) ...[segment(a), const Divider(height: 40)]
          else
            Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                for (final a in items)
                  Expanded(
                    child: Padding(
                      padding: const EdgeInsets.only(right: 26),
                      child: segment(a),
                    ),
                  ),
              ],
            ),
        ],
      ),
      width: 1020,
    );
  }
}
