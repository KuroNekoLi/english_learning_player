import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart' show LogicalKeyboardKey;

import '../widgets/edition_widgets.dart';
import '../../providers/practice_view_model.dart';
import 'exercise_view.dart';
import 'transport_view.dart';

class PracticePage extends ConsumerWidget {
  const PracticePage({super.key, required this.fromShelf});
  final bool fromShelf;
  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final p = ref.watch(practiceProvider);
    final vm = ref.read(practiceProvider.notifier);
    final finished = p.exercise == Exercise.finished;
    final keys = <ShortcutActivator, VoidCallback>{
      if (!finished) const SingleActivator(LogicalKeyboardKey.space): vm.toggle,
      if (p.exercise == Exercise.listen) ...{
        if (!p.continuous)
          const SingleActivator(LogicalKeyboardKey.keyH): vm.reveal,
        if (!p.review) ...{
          const SingleActivator(LogicalKeyboardKey.arrowLeft): () =>
              vm.go(p.at - 1),
          const SingleActivator(LogicalKeyboardKey.arrowRight): vm.next,
        },
      },
    };
    return CallbackShortcuts(
      bindings: keys,
      child: Focus(
        autofocus: true,
        child: Scaffold(
          body: SafeArea(
            child: LayoutBuilder(
              builder: (context, box) {
                final narrow = box.maxWidth < 850 || context.largeType;
                final pad = box.maxWidth < 600 ? 16.0 : 36.0;
                return SingleChildScrollView(
                  key: ValueKey((p.exercise, p.at)),
                  padding: EdgeInsets.fromLTRB(pad, 10, pad, 40),
                  child: Center(
                    child: ConstrainedBox(
                      constraints: BoxConstraints(
                        maxWidth: narrow ? 620 : 1080,
                      ),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          _navigation(context, p, vm, finished),
                          const SizedBox(height: 8),
                          const Divider(height: 1),
                          SizedBox(height: narrow ? 18 : 42),
                          _workspace(p, finished, narrow),
                          if (!narrow && !finished) ...[
                            const SizedBox(height: 36),
                            const Divider(height: 1),
                            const SizedBox(height: 16),
                            _shortcuts(context, p),
                          ],
                        ],
                      ),
                    ),
                  ),
                );
              },
            ),
          ),
        ),
      ),
    );
  }

  Widget _navigation(
    BuildContext context,
    Practice p,
    PracticeViewModel vm,
    bool finished,
  ) => Wrap(
    alignment: WrapAlignment.spaceBetween,
    crossAxisAlignment: WrapCrossAlignment.center,
    children: [
      TextButton.icon(
        onPressed: () => Navigator.pop(context),
        icon: const Icon(Icons.arrow_back_rounded),
        label: Text(p.review || fromShelf ? '回收藏' : '回選讀'),
      ),
      if (p.exercise == Exercise.listen && !p.review)
        Wrap(
          spacing: 8,
          children: [
            ModeButton('逐句精聽', !p.continuous, () {
              if (p.continuous) vm.continuous();
            }),
            ModeButton('連續播放', p.continuous, () {
              if (!p.continuous) vm.continuous();
            }),
          ],
        )
      else
        Text(
          p.review
              ? '收藏複習'
              : finished
              ? '本篇完成'
              : '聽力小測驗',
          style: context.meta,
        ),
    ],
  );

  Widget _shortcuts(BuildContext context, Practice p) => Text(
    p.exercise == Exercise.quiz
        ? '空白鍵　播放／暫停'
        : p.review
        ? '空白鍵　播放／暫停　　 H　切換字幕'
        : '空白鍵　播放／暫停　　 ←  →　切換句子${p.continuous ? "" : "　　 H　切換字幕"}',
    textAlign: TextAlign.center,
    style: context.meta,
  );

  Widget _workspace(Practice p, bool finished, bool narrow) => finished
      ? const FinishView()
      : narrow
      ? Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            const _StoryInfo(compact: true),
            const SizedBox(height: 18),
            const TransportView(),
            const SizedBox(height: 16),
            ExerciseView(
              key: ValueKey((p.exercise, p.audio.key)),
              compact: true,
            ),
          ],
        )
      : Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Expanded(
              flex: 38,
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  const _StoryInfo(compact: false),
                  const SizedBox(height: 20),
                  const TransportView(),
                ],
              ),
            ),
            const SizedBox(width: 56),
            Expanded(
              flex: 62,
              child: ExerciseView(
                key: ValueKey((p.exercise, p.audio.key)),
                compact: false,
              ),
            ),
          ],
        );
}

class _StoryInfo extends ConsumerWidget {
  const _StoryInfo({required this.compact});
  final bool compact;
  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final story = ref.watch(practiceProvider).story;
    final copy = Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(story.title, style: context.serif(compact ? 23 : 32)),
        const SizedBox(height: 6),
        Text(
          story.subtitle,
          style: context.meta.copyWith(fontSize: compact ? 14 : 16),
        ),
      ],
    );
    if (compact) {
      return Row(
        children: [
          SizedBox(width: 76, child: Photograph(story, ratio: 1.15)),
          const SizedBox(width: 14),
          Expanded(child: copy),
        ],
      );
    }
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Photograph(story, ratio: 1.68),
        const SizedBox(height: 20),
        copy,
      ],
    );
  }
}
