import 'package:material_ui/material_ui.dart';

import '../../../core/design_system/editorial_tokens.dart';
import '../../../core/design_system/editorial_typography.dart';
import '../domain/learning_notes.dart';
import '../domain/learning_playback_index.dart';
import '../learning_playback_dependencies.dart';
import 'learning_notes_helpers.dart';

final class LearningNotesContextualList extends StatelessWidget {
  const LearningNotesContextualList({
    super.key,
    required this.available,
    required this.selected,
    required this.focusedItem,
    required this.focusedOccurrence,
    required this.initialCueId,
    required this.contextualRequest,
    required this.scrollController,
    required this.activeClip,
    required this.loadingClip,
    required this.openingDictionary,
    required this.hasOpenFull,
    required this.onShowAll,
    required this.onSelectItem,
    required this.onOpenFull,
    required this.buildSelectedTile,
  });

  final List<(LearningHighlight, LearningNote)> available;
  final (LearningHighlight, LearningNote)? selected;
  final String? focusedItem;
  final int? focusedOccurrence;
  final String? initialCueId;
  final LearningPlaybackRequest contextualRequest;
  final ScrollController? scrollController;
  final String? activeClip;
  final bool loadingClip;
  final bool openingDictionary;
  final bool hasOpenFull;
  final VoidCallback onShowAll;
  final void Function(String itemId, int occurrenceIndex) onSelectItem;
  final VoidCallback onOpenFull;
  final Widget Function(LearningNote note) buildSelectedTile;

  @override
  Widget build(BuildContext context) {
    if (available.isEmpty || (focusedItem != null && selected == null)) {
      return const LearningNotesEmptyMessage(
        title: '無法定位本句教材',
        body: '請關閉學習卡片，再由字幕重新開啟。',
      );
    }
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: EditorialSpacing.lg),
          child: Wrap(
            alignment: WrapAlignment.spaceBetween,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              Text(
                '本句學習重點 · ${available.map((e) => e.$2.id).toSet().length} 項',
                style: Theme.of(context).textTheme.titleSmall,
              ),
              if (selected != null)
                TextButton(
                  onPressed: activeClip != null || loadingClip ? null : onShowAll,
                  child: const Text('本句全部教材'),
                ),
            ],
          ),
        ),
        Expanded(
          child: ListView(
            key: ValueKey('contextual-notes-$focusedItem-$focusedOccurrence'),
            controller: scrollController,
            physics: const AlwaysScrollableScrollPhysics(),
            padding: const EdgeInsets.only(bottom: EditorialSpacing.lg),
            children: [
              if (selected == null) ...[
                Padding(
                  padding: const EdgeInsets.symmetric(
                    horizontal: EditorialSpacing.lg,
                    vertical: EditorialSpacing.sm,
                  ),
                  child: Text(
                    contextualRequest.english.cues
                        .firstWhere((cue) => cue.id == initialCueId)
                        .text,
                    style: EditorialTypography.english(context, size: 16),
                    maxLines: 3,
                    overflow: TextOverflow.ellipsis,
                  ),
                ),
                const Divider(),
                for (final (h, note) in available)
                  ListTile(
                    key: ValueKey(
                      'contextual-item-${h.itemId}-${h.occurrenceIndex}',
                    ),
                    title: Text(switch (note.category) {
                      LearningNotesCategory.grammar => '文法：${note.displayText}',
                      LearningNotesCategory.sentenceAnalysis =>
                        '長難句：${note.displayText}',
                      _ => note.displayText,
                    }),
                    subtitle: Text(
                      note.meaning,
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                    ),
                    trailing: const Icon(Icons.chevron_right),
                    onTap: () => onSelectItem(h.itemId, h.occurrenceIndex),
                  ),
              ] else
                buildSelectedTile(selected!.$2),
            ],
          ),
        ),
        if (selected != null && hasOpenFull)
          Padding(
            padding: const EdgeInsets.symmetric(
              horizontal: EditorialSpacing.lg,
            ),
            child: OutlinedButton(
              onPressed: activeClip != null || loadingClip || openingDictionary
                  ? null
                  : onOpenFull,
              child: const Text('查看完整解析'),
            ),
          ),
      ],
    );
  }
}
