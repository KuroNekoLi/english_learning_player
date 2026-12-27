import 'package:material_ui/material_ui.dart';

import '../../../../core/design_system/editorial_tokens.dart';
import '../../domain/edition.dart';
import '../../providers/edition_view_model.dart';
import '../widgets/edition_widgets.dart';

typedef OpenStory = void Function(Story story, {int? index});

class StoryGrid extends StatelessWidget {
  const StoryGrid({
    super.key,
    required this.items,
    required this.open,
    required this.journal,
  });
  final List<Story> items;
  final OpenStory open;
  final Journal journal;
  @override
  Widget build(BuildContext context) => LayoutBuilder(
    builder: (context, box) {
      final n = box.maxWidth < 620 || context.largeType
          ? 1
          : box.maxWidth < 815
          ? 2
          : 3;
      const gap = EditorialSpacing.xl;
      final w = (box.maxWidth - gap * (n - 1)) / n;
      return Wrap(
        spacing: gap,
        runSpacing: 28,
        children: [
          for (final s in items)
            SizedBox(
              width: w,
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  InkWell(
                    onTap: () => open(s),
                    excludeFromSemantics: true,
                    canRequestFocus: false,
                    child: Photograph(s, ratio: 2.04),
                  ),
                  const SizedBox(height: 12),
                  Row(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Expanded(
                        child: InkWell(
                          onTap: () => open(s),
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(
                                '${s.category}　/　${s.level}　·　${_status(s)}',
                                style: context.meta.copyWith(
                                  color: context.ink.primary,
                                  fontWeight: FontWeight.w500,
                                ),
                              ),
                              const SizedBox(height: 6),
                              Text(s.title, style: context.serif(26)),
                              const SizedBox(height: 4),
                              Text(
                                s.subtitle,
                                style: context.meta.copyWith(fontSize: 15),
                              ),
                            ],
                          ),
                        ),
                      ),
                      SaveButton(s.key),
                    ],
                  ),
                ],
              ),
            ),
        ],
      );
    },
  );
  String _status(Story s) {
    if (journal.progress.containsKey(s.key)) {
      return '接著聽第 ${journal.start(s) + 1} 句';
    }
    return journal.done.contains(s.key) ? '已完成' : '${s.lines.length} 句';
  }
}

class ShelfView extends StatelessWidget {
  const ShelfView({
    super.key,
    required this.journal,
    required this.open,
    required this.review,
    required this.home,
  });
  final Journal journal;
  final OpenStory open;
  final void Function(List<Clip>) review;
  final VoidCallback home;
  @override
  Widget build(BuildContext context) {
    final saved = stories.where((s) => journal.saved.contains(s.key)).toList();
    final lines = journal.sentences;
    final pending = journal.pending;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        const Overline('我的收藏'),
        const SizedBox(height: 16),
        Wrap(
          alignment: WrapAlignment.spaceBetween,
          crossAxisAlignment: WrapCrossAlignment.center,
          spacing: 16,
          runSpacing: 14,
          children: [
            Text(
              lines.isEmpty
                  ? '把想再聽的句子留下來。'
                  : pending.isEmpty
                  ? '收藏的句子都聽懂了。'
                  : '還有 ${pending.length} 句想再聽一次',
              style: TextStyle(
                fontSize: context.largeType ? 22 : 26,
                fontWeight: FontWeight.w600,
              ),
            ),
            if (lines.isNotEmpty)
              ActionButton(
                pending.isEmpty ? '全部再練一次' : '開始複習',
                Icons.headphones_rounded,
                () => review(pending.isEmpty ? lines : pending),
              )
            else
              ActionButton('去選一篇', Icons.arrow_forward_rounded, home),
          ],
        ),
        const SizedBox(height: 18),
        if (lines.isEmpty)
          Text(
            '精聽時，按句子旁的書籤就能加入複習。',
            style: context.meta.copyWith(fontSize: 16),
          ),
        for (final clip in lines) ...[
          const Divider(height: 32),
          _sentenceRow(context, clip),
        ],
        const Divider(height: 56),
        Text(
          '收藏文章　${saved.length}',
          style: Theme.of(context).textTheme.titleLarge,
        ),
        const SizedBox(height: 18),
        if (saved.isEmpty)
          Text('在今日選讀按下書籤，文章就會出現在這裡。', style: context.meta)
        else
          StoryGrid(items: saved, open: open, journal: journal),
      ],
    );
  }

  Widget _sentenceRow(BuildContext context, Clip clip) => Row(
    children: [
      Expanded(
        child: InkWell(
          onTap: () => open(clip.story, index: clip.index),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                '${journal.learned.contains(clip.key) ? "已聽懂　·　" : ""}${clip.story.title}　/　第 ${clip.index + 1} 句',
                style: context.meta,
              ),
              const SizedBox(height: 8),
              Text(clip.line.english, style: context.serif(24, height: 1.3)),
              const SizedBox(height: 6),
              Text(
                clip.line.chinese,
                style: context.meta.copyWith(fontSize: 15),
              ),
            ],
          ),
        ),
      ),
      SaveButton(clip.key, sentence: true),
    ],
  );
}
