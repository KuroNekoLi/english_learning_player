import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../../../../core/design_system/editorial_tokens.dart';
import '../../domain/edition.dart';
import '../../providers/edition_view_model.dart';
import '../widgets/edition_widgets.dart';
import '../../providers/practice_view_model.dart';

class ExerciseView extends ConsumerWidget {
  const ExerciseView({super.key, required this.compact});
  final bool compact;
  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final p = ref.watch(practiceProvider);
    final vm = ref.read(practiceProvider.notifier);
    if (p.exercise == Exercise.quiz) return _Question(p, vm);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Row(
          children: [
            Expanded(
              child: Overline(
                '${p.review ? "複習" : "第"} ${p.at + 1} ${p.review ? "" : "句"}   /   ${p.queue.length}',
              ),
            ),
            if (!p.review) SaveButton(p.current.key, sentence: true),
          ],
        ),
        if (!p.review) _steps(context, p, vm),
        _ListeningCard(p, vm, compact),
        const SizedBox(height: 20),
        if (p.review)
          Wrap(
            spacing: 12,
            alignment: WrapAlignment.spaceBetween,
            runSpacing: 8,
            children: [
              OutlinedButton.icon(
                onPressed: () => vm.rate(false),
                icon: const Icon(Icons.history),
                label: const Text('下次再練'),
              ),
              ActionButton('聽懂了', Icons.check_rounded, () => vm.rate(true)),
            ],
          )
        else
          Wrap(
            alignment: WrapAlignment.spaceBetween,
            crossAxisAlignment: WrapCrossAlignment.center,
            runSpacing: 10,
            children: [
              TextButton.icon(
                onPressed: vm.replay,
                icon: const Icon(Icons.replay_rounded),
                label: const Text('重聽這句'),
              ),
              ActionButton(
                p.last ? '聽力小測驗' : '下一句',
                Icons.arrow_forward_rounded,
                vm.next,
              ),
            ],
          ),
      ],
    );
  }

  Widget _steps(BuildContext context, Practice p, PracticeViewModel vm) => Row(
    children: [
      for (int i = 0; i < p.queue.length; i++)
        Expanded(
          child: Semantics(
            label: '跳到第 ${i + 1} 句',
            button: true,
            selected: i == p.at,
            excludeSemantics: true,
            onTap: () => vm.go(i),
            child: InkWell(
              onTap: () => vm.go(i),
              child: Container(
                height: 48,
                alignment: Alignment.center,
                padding: const EdgeInsets.symmetric(horizontal: 3),
                child: LinearProgressIndicator(
                  value: i <= p.at ? 1 : 0,
                  borderRadius: BorderRadius.circular(4),
                  minHeight: 5,
                  color: context.ink.primary,
                  backgroundColor: context.ink.divider,
                ),
              ),
            ),
          ),
        ),
    ],
  );
}

class _ListeningCard extends StatelessWidget {
  const _ListeningCard(this.p, this.vm, this.compact);
  final Practice p;
  final PracticeViewModel vm;
  final bool compact;
  @override
  Widget build(BuildContext context) {
    final line = p.current.line;
    final blind = p.reveal == Reveal.blind;
    final translated = p.reveal == Reveal.bilingual;
    return Container(
      constraints: BoxConstraints(minHeight: compact ? 190 : 270),
      padding: EdgeInsets.all(compact ? 20 : 32),
      decoration: BoxDecoration(
        color: context.ink.activeSubtitle,
        borderRadius: BorderRadius.circular(EditorialRadius.large),
      ),
      child: Column(
        mainAxisAlignment: MainAxisAlignment.center,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          if (blind) ...[
            Icon(
              Icons.headphones_rounded,
              color: context.ink.primary,
              size: 32,
            ),
            const SizedBox(height: 12),
            Text(
              '先聽聽看',
              textAlign: TextAlign.center,
              style: Theme.of(context).textTheme.headlineSmall,
            ),
            const SizedBox(height: 6),
            Text(
              '點一下波形，就能從漏聽的地方再聽。',
              textAlign: TextAlign.center,
              style: context.meta,
            ),
          ] else
            _sentence(context, line, translated),
          if (translated) ...[
            const SizedBox(height: 12),
            Text(
              line.chinese,
              style: TextStyle(fontSize: compact ? 16 : 18, height: 1.6),
            ),
            const SizedBox(height: 20),
            Divider(height: 1, color: context.ink.controlOutline),
            const SizedBox(height: 16),
            Text(
              line.phrase,
              style: TextStyle(
                fontSize: 16,
                fontWeight: FontWeight.w600,
                color: context.ink.primary,
              ),
            ),
            const SizedBox(height: 4),
            Text(
              line.note,
              style: context.meta.copyWith(fontSize: 15, height: 1.6),
            ),
          ],
          if (!p.continuous) ...[
            const SizedBox(height: 12),
            _reveal(blind, translated),
          ],
        ],
      ),
    );
  }

  Widget _sentence(BuildContext context, Line line, bool translated) {
    final start = line.english.indexOf(line.phrase);
    final end = start + line.phrase.length;
    return Text.rich(
      TextSpan(
        children: translated && start >= 0
            ? [
                TextSpan(text: line.english.substring(0, start)),
                TextSpan(
                  text: line.phrase,
                  style: TextStyle(
                    backgroundColor: context.ink.wordHighlight,
                    color: context.ink.onWordHighlight,
                  ),
                ),
                TextSpan(text: line.english.substring(end)),
              ]
            : [TextSpan(text: line.english)],
      ),
      style: context.serif(compact ? 26 : 34, height: 1.27),
    );
  }

  Widget _reveal(bool blind, bool translated) => Align(
    alignment: blind ? Alignment.center : Alignment.centerLeft,
    child: TextButton.icon(
      onPressed: vm.reveal,
      icon: Icon(
        translated ? Icons.visibility_off_outlined : Icons.subtitles_outlined,
      ),
      label: Text(
        blind
            ? '顯示英文'
            : translated
            ? '隱藏字幕'
            : '看翻譯與用法',
      ),
    ),
  );
}

class _Question extends StatelessWidget {
  const _Question(this.p, this.vm);
  final Practice p;
  final PracticeViewModel vm;
  @override
  Widget build(BuildContext context) {
    final quiz = p.story.quiz;
    final line = p.audio.line;
    final word = quiz.options[quiz.answer];
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        const Overline('聽一遍，補上漏掉的字'),
        const SizedBox(height: 22),
        Text(
          p.solved ? line.english : line.english.replaceFirst(word, '_____'),
          style: context.serif(
            MediaQuery.sizeOf(context).width < 600 ? 27 : 36,
            height: 1.28,
          ),
        ),
        const SizedBox(height: 22),
        if (!p.solved)
          Wrap(
            spacing: 12,
            runSpacing: 10,
            children: [
              for (int i = 0; i < quiz.options.length; i++)
                OutlinedButton(
                  onPressed: p.wrong.contains(i) ? null : () => vm.answer(i),
                  child: Text(
                    quiz.options[i],
                    style: TextStyle(
                      fontSize: 17,
                      decoration: p.wrong.contains(i)
                          ? TextDecoration.lineThrough
                          : null,
                    ),
                  ),
                ),
            ],
          )
        else
          Text(line.chinese, style: const TextStyle(fontSize: 17)),
        const SizedBox(height: 20),
        Semantics(
          liveRegion: true,
          child: Text(
            p.solved
                ? '答對了！${quiz.reason}'
                : p.wrong.isEmpty
                ? ''
                : '再聽一次，留意空格前後的聲音。',
            style: TextStyle(
              color: context.ink.primary,
              fontSize: 16,
              height: 1.65,
            ),
          ),
        ),
        const SizedBox(height: 24),
        Wrap(
          alignment: WrapAlignment.spaceBetween,
          crossAxisAlignment: WrapCrossAlignment.center,
          runSpacing: 8,
          children: [
            TextButton.icon(
              onPressed: vm.replay,
              icon: const Icon(Icons.replay_rounded),
              label: const Text('再聽一次'),
            ),
            if (p.solved)
              ActionButton('完成練習', Icons.check_rounded, vm.finish)
            else
              TextButton(onPressed: vm.finish, child: const Text('跳過測驗')),
          ],
        ),
      ],
    );
  }
}

class FinishView extends ConsumerWidget {
  const FinishView({super.key});
  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final p = ref.watch(practiceProvider);
    final vm = ref.read(practiceProvider.notifier);
    final journal = ref.watch(editionProvider);
    final next = stories.firstWhere(
      (s) => !journal.done.contains(s.key),
      orElse: () => stories[(stories.indexOf(p.story) + 1) % stories.length],
    );
    final retry = p.review
        ? journal.pending
        : journal.sentences.where((c) => c.story == p.story).toList();
    return Center(
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 560),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.center,
          children: [
            Icon(
              Icons.check_circle_outline_rounded,
              size: 46,
              color: context.ink.primary,
            ),
            const SizedBox(height: 18),
            Text(
              p.review
                  ? '這次聽懂了 ${p.understood} / ${p.queue.length} 句'
                  : p.story.title,
              style: context.serif(36),
              textAlign: TextAlign.center,
            ),
            const SizedBox(height: 12),
            Text(
              p.review
                  ? (retry.isEmpty ? '收藏的句子都練完了。' : '還有 ${retry.length} 句可以再練。')
                  : '已完成 ${p.queue.length} 句精聽　·　收藏 ${retry.length} 句',
              style: context.meta.copyWith(fontSize: 16),
            ),
            const SizedBox(height: 28),
            if (retry.isNotEmpty)
              ActionButton(
                '複習收藏句子',
                Icons.headphones_rounded,
                () => vm.review(retry),
              ),
            if (!p.review) ...[
              const Divider(height: 48),
              const Overline('接著聽'),
              const SizedBox(height: 16),
              InkWell(
                onTap: () => vm.open(next),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Photograph(next, ratio: 2.65),
                    const SizedBox(height: 12),
                    Text(next.title, style: context.serif(27)),
                    const SizedBox(height: 6),
                    Text(next.subtitle, style: context.meta),
                  ],
                ),
              ),
            ] else
              TextButton(
                onPressed: () => Navigator.pop(context),
                child: const Text('回到收藏'),
              ),
          ],
        ),
      ),
    );
  }
}
