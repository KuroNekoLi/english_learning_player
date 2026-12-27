import 'package:material_ui/material_ui.dart';

import '../../../core/design_system/editorial_components.dart';
import '../../../core/design_system/editorial_tokens.dart';
import '../domain/learning_content_repository.dart';
import '../domain/learning_notes.dart';
import '../domain/personal_learning.dart';
import 'learning_notes_filter_bar.dart';
import 'learning_notes_helpers.dart';

final class LearningNotesListHeader extends StatelessWidget {
  const LearningNotesListHeader({
    super.key,
    required this.data,
    required this.materialTitle,
    required this.embedded,
    required this.showFilters,
    required this.showEmbeddedFilters,
    required this.focusedOnly,
    required this.historicalId,
    required this.initialCueId,
    required this.guardPlayer,
    required this.onlyInitialCue,
    required this.followCurrentCue,
    required this.cueFilter,
    required this.noCue,
    required this.level,
    required this.studyFilter,
    required this.categories,
    required this.visibleCategory,
    required this.lessonVocabularyCategory,
    required this.notesEmpty,
    required this.activePersonal,
    required this.personalReady,
    required this.actions,
    required this.countFor,
    required this.onClearFocus,
    required this.onChooseVersion,
    required this.onExitHistory,
    required this.onSelectCategory,
    required this.onToggleEmbeddedFilters,
    required this.onLevelChanged,
    required this.onStudyFilterChanged,
    required this.onOpenPersonalSettings,
    required this.onToggleOnlyInitialCue,
    required this.onToggleFollowCurrentCue,
    required this.onOpenLessonVocabulary,
  });

  final LearningNotesState data;
  final String materialTitle;
  final bool embedded;
  final bool showFilters;
  final bool showEmbeddedFilters;
  final bool focusedOnly;
  final String? historicalId;
  final String? initialCueId;
  final bool guardPlayer;
  final bool onlyInitialCue;
  final bool followCurrentCue;
  final String? cueFilter;
  final bool noCue;
  final LearningNotesLevel level;
  final StudyFilter studyFilter;
  final List<LearningNotesCategory> categories;
  final LearningNotesCategory visibleCategory;
  final LearningNotesCategory? lessonVocabularyCategory;
  final bool notesEmpty;
  final PersonalLearningSnapshot? activePersonal;
  final bool personalReady;
  final List<Widget> actions;
  final int Function(LearningNotesCategory) countFor;
  final VoidCallback onClearFocus;
  final ValueChanged<List<LearningRevision>> onChooseVersion;
  final VoidCallback onExitHistory;
  final ValueChanged<LearningNotesCategory> onSelectCategory;
  final VoidCallback onToggleEmbeddedFilters;
  final ValueChanged<LearningNotesLevel> onLevelChanged;
  final ValueChanged<StudyFilter> onStudyFilterChanged;
  final ValueChanged<PersonalLearningSnapshot> onOpenPersonalSettings;
  final ValueChanged<bool> onToggleOnlyInitialCue;
  final ValueChanged<bool> onToggleFollowCurrentCue;
  final ValueChanged<LearningNotesCategory> onOpenLessonVocabulary;

  @override
  Widget build(BuildContext context) {
    if (focusedOnly) {
      return Padding(
        padding: const EdgeInsets.symmetric(horizontal: EditorialSpacing.lg),
        child: Wrap(
          alignment: WrapAlignment.spaceBetween,
          crossAxisAlignment: WrapCrossAlignment.center,
          children: [
            Text('本句學習重點', style: Theme.of(context).textTheme.titleMedium),
            TextButton(onPressed: onClearFocus, child: const Text('查看完整分類')),
          ],
        ),
      );
    }
    final hasCategories =
        data.availability != null &&
        data.availability != LearningAvailability.invalid;
    final personal = activePersonal;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (!embedded)
          EditorialPageHeading(
            eyebrow: 'LEARNING NOTES',
            title: materialTitle,
            subtitle: 'AI 輔助解說 · CEFR 為估計等級',
          ),
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: EditorialSpacing.lg),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              if ((showFilters || historicalId != null) &&
                  data.history.isNotEmpty)
                Wrap(
                  crossAxisAlignment: WrapCrossAlignment.center,
                  spacing: EditorialSpacing.sm,
                  children: [
                    Text(historicalId == null ? '目前版本' : '歷史版本預覽'),
                    TextButton.icon(
                      onPressed: () => onChooseVersion(data.history),
                      icon: const Icon(Icons.history),
                      label: Text('歷史版本 (${data.history.length})'),
                    ),
                    if (historicalId != null)
                      TextButton(
                        onPressed: onExitHistory,
                        child: const Text('回到目前版本'),
                      ),
                  ],
                ),
              if (data.pendingCount > 0)
                LearningNotesNotice('有 ${data.pendingCount} 份教材等待字幕匹配，尚未可用。'),
              if (data.availability != null && !data.isCurrent)
                LearningNotesNotice(
                  learningAvailabilityLabel(data.availability!),
                ),
              if (data.availability == null && data.pendingCount == 0)
                const LearningNotesNotice(
                  '尚未匯入學習教材。請匯入與音訊同名的 .learning.json，或同步已生成的教材。',
                ),
              if (embedded || hasCategories)
                LearningNotesCategoryBar(
                  categories: categories,
                  selectedCategory: visibleCategory,
                  hasCategories: hasCategories,
                  embedded: embedded,
                  showEmbeddedFilters: showEmbeddedFilters,
                  countFor: countFor,
                  actions: embedded ? actions : const [],
                  onSelectCategory: onSelectCategory,
                  onToggleEmbeddedFilters: onToggleEmbeddedFilters,
                ),
              if (showFilters && hasCategories) _buildLevelFilter(),
              if (showFilters && personal != null)
                _buildPersonalSection(context, personal),
              if ((showFilters || onlyInitialCue) &&
                  data.isCurrent &&
                  initialCueId != null &&
                  historicalId == null)
                FilterChip(
                  label: const Text('開啟筆記時的字幕'),
                  selected: onlyInitialCue,
                  onSelected: onToggleOnlyInitialCue,
                ),
              if ((showFilters || followCurrentCue) &&
                  guardPlayer &&
                  data.isCurrent &&
                  historicalId == null)
                FilterChip(
                  label: const Text('跟隨目前播放字幕'),
                  selected: followCurrentCue,
                  onSelected: onToggleFollowCurrentCue,
                ),
              if (!showFilters &&
                  (level != LearningNotesLevel.all ||
                      studyFilter != StudyFilter.all))
                const LearningNotesNotice('已套用篩選條件'),
              if (notesEmpty && hasCategories)
                LearningNotesNotice(
                  personal != null && studyFilter != StudyFilter.all
                      ? '沒有符合學習狀態篩選的重點。'
                      : level != LearningNotesLevel.all
                      ? '沒有符合難度篩選的學習重點。'
                      : cueFilter == null && !noCue
                      ? '此分類尚無學習重點。'
                      : '這段字幕沒有此類學習重點。',
                ),
              if (lessonVocabularyCategory != null)
                TextButton(
                  onPressed: () =>
                      onOpenLessonVocabulary(lessonVocabularyCategory!),
                  child: const Text('看本課單字片語'),
                ),
            ],
          ),
        ),
        const Divider(),
      ],
    );
  }

  Widget _buildLevelFilter() => Wrap(
    spacing: EditorialSpacing.sm,
    crossAxisAlignment: WrapCrossAlignment.center,
    children: [
      const Text('難度（估計）'),
      DropdownButton<LearningNotesLevel>(
        key: const ValueKey('learning-level-filter'),
        value: level,
        items: [
          for (final item in LearningNotesLevel.values)
            DropdownMenuItem(
              value: item,
              child: Text(switch (item) {
                LearningNotesLevel.all => '全部等級',
                LearningNotesLevel.unknown => '未分級',
                _ => item.name.toUpperCase(),
              }),
            ),
        ],
        onChanged: (next) {
          if (next != null) onLevelChanged(next);
        },
      ),
    ],
  );

  Widget _buildPersonalSection(
    BuildContext context,
    PersonalLearningSnapshot personal,
  ) => Column(
    crossAxisAlignment: CrossAxisAlignment.start,
    children: [
      Wrap(
        spacing: EditorialSpacing.sm,
        crossAxisAlignment: WrapCrossAlignment.center,
        children: [
          Text(
            personal.profile.level == null
                ? '我的程度：未設定'
                : '我的程度：${personal.profile.level!.name.toUpperCase()}',
          ),
          if (personal.profile.recommended) const Text('推薦排序'),
          DropdownButton<StudyFilter>(
            key: const ValueKey('learning-study-filter'),
            value: studyFilter,
            items: [
              for (final filter in StudyFilter.values)
                DropdownMenuItem(
                  value: filter,
                  child: Text(switch (filter) {
                    StudyFilter.all => '全部狀態',
                    StudyFilter.saved => '已收藏（非單字）',
                    StudyFilter.unseen => '未學習',
                    StudyFilter.learning => '學習中',
                    StudyFilter.review => '待複習',
                    StudyFilter.mastered => '已掌握',
                  }),
                ),
            ],
            onChanged: (next) {
              if (next != null) onStudyFilterChanged(next);
            },
          ),
        ],
      ),
      if (personal.unlocated(data.notes).isNotEmpty)
        TextButton(
          onPressed: personalReady
              ? () => onOpenPersonalSettings(personal)
              : null,
          child: Text('有 ${personal.unlocated(data.notes).length} 項學習紀錄待定位'),
        ),
      Padding(
        padding: const EdgeInsets.only(bottom: EditorialSpacing.xs),
        child: Text(
          '已掌握 ${data.notes.where((n) => personal.statusOf(n.id) == StudyStatus.mastered).length}/${data.notes.length} · 待複習 ${data.notes.where((n) => personal.statusOf(n.id) == StudyStatus.review).length}',
          style: Theme.of(context).textTheme.bodySmall,
        ),
      ),
      if (!personal.canEdit) const Text('個人學習紀錄：唯讀'),
    ],
  );
}
