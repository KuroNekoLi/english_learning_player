import 'package:material_ui/material_ui.dart';

import '../../../core/design_system/editorial_tokens.dart';
import '../domain/learning_notes.dart';

final class LearningNotesCategoryBar extends StatelessWidget {
  const LearningNotesCategoryBar({
    super.key,
    required this.categories,
    required this.selectedCategory,
    required this.hasCategories,
    required this.embedded,
    required this.showEmbeddedFilters,
    required this.countFor,
    required this.actions,
    required this.onSelectCategory,
    required this.onToggleEmbeddedFilters,
  });

  final List<LearningNotesCategory> categories;
  final LearningNotesCategory selectedCategory;
  final bool hasCategories;
  final bool embedded;
  final bool showEmbeddedFilters;
  final int Function(LearningNotesCategory) countFor;
  final List<Widget> actions;
  final ValueChanged<LearningNotesCategory> onSelectCategory;
  final VoidCallback onToggleEmbeddedFilters;

  @override
  Widget build(BuildContext context) {
    final colors = EditorialColors.of(context);
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 4),
      child: Wrap(
        spacing: 2,
        runSpacing: 2,
        alignment: WrapAlignment.start,
        crossAxisAlignment: WrapCrossAlignment.center,
        children: [
          if (hasCategories)
            for (final category in categories)
              Semantics(
                selected: selectedCategory == category,
                child: TextButton(
                  onPressed: () => onSelectCategory(category),
                  style: TextButton.styleFrom(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 10,
                      vertical: 4,
                    ),
                    backgroundColor: selectedCategory == category
                        ? colors.activeSubtitle
                        : Colors.transparent,
                    foregroundColor: selectedCategory == category
                        ? colors.primary
                        : colors.textSecondary,
                    shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(8),
                    ),
                  ),
                  child: Text(
                    '${switch (category) {
                      LearningNotesCategory.vocabulary => '單字',
                      LearningNotesCategory.expression => '片語',
                      LearningNotesCategory.grammar => '文法',
                      LearningNotesCategory.sentenceAnalysis => '長難句',
                    }} (${countFor(category)})',
                  ),
                ),
              ),
          if (embedded)
            IconButton(
              tooltip: showEmbeddedFilters ? '收合篩選' : '篩選',
              onPressed: onToggleEmbeddedFilters,
              icon: Icon(
                showEmbeddedFilters ? Icons.expand_less : Icons.filter_list,
              ),
            ),
          if (actions.isNotEmpty)
            PopupMenuButton<int>(
              tooltip: '教材工具',
              icon: const Icon(Icons.more_horiz),
              onSelected: (i) => (actions[i] as IconButton).onPressed?.call(),
              itemBuilder: (_) => [
                for (final (i, action) in actions.indexed)
                  PopupMenuItem(
                    value: i,
                    child: Text((action as IconButton).tooltip ?? '教材工具'),
                  ),
              ],
            ),
        ],
      ),
    );
  }
}
