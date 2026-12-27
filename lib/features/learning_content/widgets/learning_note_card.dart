import 'package:material_ui/material_ui.dart';

import '../../../core/design_system/editorial_components.dart';
import '../../../core/design_system/editorial_tokens.dart';
import '../../../core/design_system/editorial_typography.dart';
import '../../dictionary/widgets/dictionary_speech_button.dart';
import '../domain/learning_notes.dart';
import '../domain/personal_learning.dart';
import 'learning_note_detail_body.dart';
import 'learning_notes_helpers.dart';

final class LearningNoteTile extends StatefulWidget {
  const LearningNoteTile({
    super.key,
    required this.note,
    required this.dictionaryEnabled,
    this.initiallyExpanded = false,
    this.contextual = false,
    this.deep = false,
    this.expanded = false,
    this.onToggle,
    this.onDeep,
    this.focusedOccurrence,
    this.activeClipKey,
    this.clipEnabled = true,
    this.transportAvailable = true,
    this.onClip,
    this.onLocate,
    this.onDictionary,
    this.studyStatus,
    this.studySaved = false,
    this.studyEnabled = false,
    this.onStudy,
    this.onSaveStudy,
  });

  final LearningNote note;
  final StudyStatus? studyStatus;
  final bool studySaved, studyEnabled;
  final ValueChanged<StudyStatus>? onStudy;
  final VoidCallback? onSaveStudy;
  final bool dictionaryEnabled;
  final bool initiallyExpanded;
  final bool contextual, deep, expanded;
  final VoidCallback? onToggle, onDeep;
  final int? focusedOccurrence;
  final bool clipEnabled, transportAvailable;
  final String? activeClipKey;
  final ValueChanged<int>? onClip;
  final ValueChanged<int>? onLocate;
  final ValueChanged<int>? onDictionary;

  @override
  State<LearningNoteTile> createState() => _LearningNoteTileState();
}

final class _LearningNoteTileState extends State<LearningNoteTile> {
  int _visibleContexts = 10;
  LearningNote get note => widget.note;
  bool get _lexical =>
      note.category == LearningNotesCategory.vocabulary ||
      note.category == LearningNotesCategory.expression;

  @override
  Widget build(BuildContext context) {
    final colors = EditorialColors.of(context);
    final theme = Theme.of(context);
    if (!widget.contextual && !widget.deep) return _browse(context);
    final detailBody = LearningNoteDetailBody(
      note: note,
      contextual: widget.contextual,
      focusedOccurrence: widget.focusedOccurrence,
      visibleContexts: _visibleContexts,
      onShowMoreContexts: () => setState(() => _visibleContexts += 10),
      transportAvailable: widget.transportAvailable,
      clipEnabled: widget.clipEnabled,
      activeClipKey: widget.activeClipKey,
      dictionaryEnabled: widget.dictionaryEnabled,
      studyStatus: widget.studyStatus,
      studySaved: widget.studySaved,
      studyEnabled: widget.studyEnabled,
      onClip: widget.onClip,
      onLocate: widget.onLocate,
      onDictionary: widget.onDictionary,
      onStudy: widget.onStudy,
      onSaveStudy: widget.onSaveStudy,
    );
    if (!widget.contextual) {
      return Padding(
        padding: const EdgeInsets.fromLTRB(16, 12, 16, 24),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            _header(context, deep: true),
            const SizedBox(height: 12),
            Divider(color: colors.divider),
            detailBody,
          ],
        ),
      );
    }
    return EditorialListRow(
      child: ExpansionTile(
        key: PageStorageKey('note-${note.id}-${widget.initiallyExpanded}'),
        initiallyExpanded: widget.initiallyExpanded,
        tilePadding: const EdgeInsets.symmetric(
          horizontal: EditorialSpacing.lg,
          vertical: EditorialSpacing.sm,
        ),
        childrenPadding: const EdgeInsets.fromLTRB(
          EditorialSpacing.lg,
          0,
          EditorialSpacing.lg,
          EditorialSpacing.lg,
        ),
        title: Text(
          note.displayText,
          style: EditorialTypography.english(context, size: 24, height: 1.2),
        ),
        subtitle: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              [
                learningNoteTypeLabel(note),
                if (note.cefr != null) 'CEFR ${note.cefr}（估計）',
                ?note.ipa,
                if (widget.studyStatus != null) widget.studyStatus!.label,
                if (widget.studySaved) '已收藏',
              ].join(' · '),
              style: theme.textTheme.bodySmall?.copyWith(
                color: colors.textSecondary,
              ),
            ),
            Text(note.meaning, style: EditorialTypography.translation(context)),
          ],
        ),
        children: [detailBody],
      ),
    );
  }

  Widget _header(BuildContext context, {bool deep = false}) {
    final colors = EditorialColors.of(context);
    final theme = Theme.of(context);
    final title = Text(
      note.displayText,
      style: _lexical
          ? EditorialTypography.english(
              context,
              size: deep ? 32 : 22,
              height: 1.18,
            )
          : theme.textTheme.titleMedium?.copyWith(
              fontWeight: FontWeight.w600,
              height: 1.35,
            ),
    );
    final metadata = <String>[
      learningNoteTypeLabel(note),
      if (note.cefr != null) deep ? 'CEFR ${note.cefr}（估計）' : '${note.cefr}（估）',
      if (!deep &&
          widget.studyStatus != null &&
          widget.studyStatus != StudyStatus.unseen)
        widget.studyStatus!.label,
      if (!deep && widget.studySaved) '已收藏',
    ];
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          crossAxisAlignment: CrossAxisAlignment.center,
          children: [
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  title,
                  if (!deep &&
                      !widget.expanded &&
                      note.category == LearningNotesCategory.sentenceAnalysis &&
                      note.contexts.isNotEmpty)
                    Padding(
                      padding: const EdgeInsets.only(top: 4),
                      child: Text(
                        note.contexts.first.english,
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                        style: EditorialTypography.english(
                          context,
                          size: 15,
                          height: 1.3,
                        ),
                      ),
                    ),
                  const SizedBox(height: 2),
                  Text(
                    [
                      if (!deep && note.ipa != null) note.ipa!,
                      ...metadata,
                    ].join(' · '),
                    style: theme.textTheme.bodySmall?.copyWith(
                      color: colors.textSecondary,
                      height: 1.4,
                    ),
                  ),
                  if (deep && note.ipa != null)
                    Text(
                      note.ipa!,
                      style: theme.textTheme.bodySmall?.copyWith(
                        color: colors.textSecondary,
                      ),
                    ),
                  if (note.category == LearningNotesCategory.vocabulary &&
                      note.ipa == null &&
                      deep)
                    Text(
                      '教材尚未提供音標',
                      style: theme.textTheme.bodySmall?.copyWith(
                        color: colors.textSecondary,
                      ),
                    ),
                  const SizedBox(height: 3),
                  Text(
                    note.meaning,
                    style: EditorialTypography.translation(
                      context,
                      size: deep ? 17 : 14,
                    ),
                  ),
                ],
              ),
            ),
            if (!deep && _lexical)
              DictionarySpeechButton(
                enabled: widget.transportAvailable,
                text: note.lemma ?? note.displayText,
                locale: 'en-US',
                label: '朗讀 ${note.displayText}',
              ),
            if (!deep)
              Padding(
                padding: const EdgeInsets.symmetric(horizontal: 8),
                child: Icon(
                  widget.expanded ? Icons.expand_less : Icons.expand_more,
                  size: 18,
                  color: colors.textSecondary,
                ),
              ),
          ],
        ),
      ],
    );
  }

  Widget _browse(BuildContext context) {
    final colors = EditorialColors.of(context);
    return Padding(
      padding: const EdgeInsets.fromLTRB(12, 3, 12, 3),
      child: DecoratedBox(
        decoration: BoxDecoration(
          color: colors.surface,
          borderRadius: BorderRadius.circular(12),
          border: Border.all(
            color: widget.expanded
                ? colors.primary.withValues(alpha: .65)
                : colors.divider,
          ),
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Semantics(
              expanded: widget.expanded,
              child: Material(
                color: Colors.transparent,
                child: InkWell(
                  borderRadius: BorderRadius.circular(12),
                  onTap: widget.onToggle,
                  child: Padding(
                    padding: const EdgeInsets.fromLTRB(12, 8, 3, 8),
                    child: _header(context),
                  ),
                ),
              ),
            ),
            if (widget.expanded)
              Padding(
                padding: const EdgeInsets.fromLTRB(12, 0, 12, 12),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Divider(color: colors.divider, height: 1),
                    const SizedBox(height: 4),
                    if (note.grammar case final grammar?) ...[
                      LearningNoteSection(
                        title: '句型結構（AI）',
                        content: LearningNoteFormulaBlock(grammar.structure),
                      ),
                      const SizedBox(height: 8),
                    ],
                    if (note.sentenceAnalysis case final analysis?) ...[
                      LearningNoteSection(
                        title: '句子主幹（AI 分析）',
                        content: LearningNoteAnalysisBlock(analysis.mainClause),
                      ),
                      const SizedBox(height: 8),
                    ],
                    if (note.contexts.isNotEmpty)
                      _contextPreview(
                        context,
                        widget.focusedOccurrence != null &&
                                widget.focusedOccurrence! >= 0 &&
                                widget.focusedOccurrence! < note.contexts.length
                            ? widget.focusedOccurrence!
                            : 0,
                      )
                    else
                      const Text('尚未提供字幕原句'),
                    if (note.sentenceAnalysis case final analysis?) ...[
                      const LearningNoteHeading('逐步拆解（摘要）'),
                      for (final (i, step) in analysis.steps.take(2).indexed)
                        Padding(
                          padding: const EdgeInsets.only(bottom: 8),
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(
                                '${i + 1}. ${step.text}',
                                style: EditorialTypography.english(
                                  context,
                                  size: 16,
                                  height: 1.3,
                                ),
                              ),
                              Text(
                                step.explanation,
                                style: Theme.of(context).textTheme.bodySmall,
                              ),
                            ],
                          ),
                        ),
                    ] else ...[
                      const SizedBox(height: 4),
                      if (note.examples.isNotEmpty)
                        _examplePreview(context, note.examples.first)
                      else
                        Text(
                          '尚未提供延伸例句',
                          style: Theme.of(context).textTheme.bodySmall
                              ?.copyWith(color: colors.textSecondary),
                        ),
                    ],
                    const SizedBox(height: 4),
                    OutlinedButton.icon(
                      key: ValueKey('deep-study-button-${note.id}'),
                      onPressed:
                          widget.clipEnabled &&
                              widget.activeClipKey == null &&
                              widget.dictionaryEnabled
                          ? widget.onDeep
                          : null,
                      style: OutlinedButton.styleFrom(
                        minimumSize: const Size(44, 44),
                        padding: const EdgeInsets.symmetric(
                          horizontal: 12,
                          vertical: 6,
                        ),
                        foregroundColor: colors.primary,
                        backgroundColor: colors.primary.withValues(alpha: .06),
                        side: BorderSide(
                          color: colors.primary.withValues(alpha: .65),
                        ),
                        shape: RoundedRectangleBorder(
                          borderRadius: BorderRadius.circular(8),
                        ),
                      ),
                      icon: const Icon(Icons.arrow_forward, size: 18),
                      label: const Text('深入學習'),
                    ),
                  ],
                ),
              ),
          ],
        ),
      ),
    );
  }

  Widget _contextPreview(BuildContext context, int index) {
    final original = note.contexts[index];
    final colors = EditorialColors.of(context);
    final theme = Theme.of(context);
    final playing = widget.activeClipKey == learningClipKey(note.id, index);
    return Container(
      key: ValueKey('preview-original-${note.id}'),
      padding: const EdgeInsets.fromLTRB(12, 0, 8, 6),
      decoration: BoxDecoration(
        color: colors.activeSubtitle,
        borderRadius: BorderRadius.circular(8),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              Expanded(
                child: Text(
                  '01  字幕原句',
                  style: theme.textTheme.labelMedium?.copyWith(
                    color: colors.primary,
                    fontWeight: FontWeight.w600,
                  ),
                ),
              ),
              if (widget.onClip != null && original.originalContext != null)
                _sourceAction(
                  context,
                  tooltip: playing ? '停止原音' : '播放字幕原音（整句）',
                  label: playing ? '停止' : '原音',
                  onPressed:
                      widget.clipEnabled &&
                          (widget.activeClipKey == null || playing)
                      ? () => widget.onClip!(index)
                      : null,
                  icon: playing
                      ? Icons.stop_circle_outlined
                      : Icons.play_circle_outline,
                )
              else
                DictionarySpeechButton(
                  enabled: widget.transportAvailable,
                  text: original.english,
                  locale: 'en-US',
                  label: '朗讀字幕原句',
                ),
              if (widget.onLocate != null && original.originalContext != null)
                _sourceAction(
                  context,
                  tooltip: '定位原文字幕',
                  label: '定位',
                  onPressed: widget.clipEnabled && widget.activeClipKey == null
                      ? () => widget.onLocate!(index)
                      : null,
                  icon: Icons.my_location,
                ),
            ],
          ),
          const SizedBox(height: 2),
          buildLearningOriginalText(context, original),
          if (original.translations.isNotEmpty) ...[
            const SizedBox(height: 5),
            Text(
              original.translations.join('\n'),
              style: EditorialTypography.translation(
                context,
                size: 14,
                color: colors.textSecondary,
              ),
            ),
            Text(
              '對應中文字幕（可能含相鄰句）',
              style: theme.textTheme.bodySmall?.copyWith(
                color: colors.textSecondary,
              ),
            ),
          ] else
            Text('未提供已驗證的對應中文字幕', style: theme.textTheme.bodySmall),
        ],
      ),
    );
  }

  Widget _sourceAction(
    BuildContext context, {
    required String tooltip,
    required String label,
    required IconData icon,
    required VoidCallback? onPressed,
  }) {
    final showLabel =
        MediaQuery.sizeOf(context).width >= 360 &&
        MediaQuery.textScalerOf(context).scale(12) <= 15;
    final colors = EditorialColors.of(context);
    if (!showLabel) {
      return IconButton(
        tooltip: tooltip,
        onPressed: onPressed,
        icon: Icon(icon, size: 20),
        style: IconButton.styleFrom(
          minimumSize: const Size(44, 44),
          padding: EdgeInsets.zero,
          foregroundColor: colors.primary,
        ),
      );
    }
    return Tooltip(
      message: tooltip,
      child: TextButton.icon(
        onPressed: onPressed,
        icon: Icon(icon, size: 18),
        label: Text(label),
        style: TextButton.styleFrom(
          foregroundColor: colors.primary,
          minimumSize: const Size(44, 44),
          padding: const EdgeInsets.symmetric(horizontal: 6),
          textStyle: Theme.of(context).textTheme.labelSmall,
        ),
      ),
    );
  }

  Widget _examplePreview(BuildContext context, LearningNoteExample example) {
    final theme = Theme.of(context);
    final colors = EditorialColors.of(context);
    return Column(
      key: ValueKey('preview-example-${note.id}'),
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Row(
          children: [
            Expanded(
              child: Text(
                '02  延伸例句（AI）',
                style: theme.textTheme.labelMedium?.copyWith(
                  color: colors.primary,
                  fontWeight: FontWeight.w600,
                ),
              ),
            ),
            DictionarySpeechButton(
              enabled: widget.transportAvailable,
              text: example.english,
              locale: 'en-US',
              label: '朗讀 AI 英文例句',
            ),
          ],
        ),
        buildLearningExampleText(context, note, example.english),
        const SizedBox(height: 4),
        Text(
          example.zhTw,
          style: EditorialTypography.translation(
            context,
            size: 14,
            color: colors.textSecondary,
          ),
        ),
      ],
    );
  }
}
