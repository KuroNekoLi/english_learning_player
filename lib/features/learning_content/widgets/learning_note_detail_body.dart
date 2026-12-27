import 'package:material_ui/material_ui.dart';

import '../../../core/design_system/editorial_tokens.dart';
import '../../../core/design_system/editorial_typography.dart';
import '../../dictionary/widgets/dictionary_speech_button.dart';
import '../domain/learning_notes.dart';
import '../domain/personal_learning.dart';
import 'learning_notes_helpers.dart';

final class LearningNoteDetailBody extends StatelessWidget {
  const LearningNoteDetailBody({
    super.key,
    required this.note,
    required this.contextual,
    required this.focusedOccurrence,
    required this.visibleContexts,
    required this.onShowMoreContexts,
    required this.transportAvailable,
    required this.clipEnabled,
    required this.activeClipKey,
    required this.dictionaryEnabled,
    required this.studyStatus,
    required this.studySaved,
    required this.studyEnabled,
    required this.onClip,
    required this.onLocate,
    required this.onDictionary,
    required this.onStudy,
    required this.onSaveStudy,
  });

  final LearningNote note;
  final bool contextual;
  final int? focusedOccurrence;
  final int visibleContexts;
  final VoidCallback onShowMoreContexts;
  final bool transportAvailable;
  final bool clipEnabled;
  final String? activeClipKey;
  final bool dictionaryEnabled;
  final StudyStatus? studyStatus;
  final bool studySaved;
  final bool studyEnabled;
  final ValueChanged<int>? onClip;
  final ValueChanged<int>? onLocate;
  final ValueChanged<int>? onDictionary;
  final ValueChanged<StudyStatus>? onStudy;
  final VoidCallback? onSaveStudy;

  bool get _lexical =>
      note.category == LearningNotesCategory.vocabulary ||
      note.category == LearningNotesCategory.expression;

  @override
  Widget build(BuildContext context) {
    final colors = EditorialColors.of(context);
    final isAnalysis = note.grammar != null || note.sentenceAnalysis != null;
    final focus = focusedOccurrence;
    final sourceContexts = _buildSourceContexts(context, focus, isAnalysis);
    final primaryActions = _buildPrimaryActions(focus);
    final studyActions = _buildStudyActions();

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (!contextual)
          Container(
            key: ValueKey('deep-actions-${note.id}'),
            padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
            decoration: BoxDecoration(
              color: colors.surface,
              border: Border.all(color: colors.divider),
              borderRadius: BorderRadius.circular(8),
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                if (primaryActions.isNotEmpty)
                  Wrap(
                    spacing: 4,
                    crossAxisAlignment: WrapCrossAlignment.center,
                    children: primaryActions,
                  ),
                if (studyStatus != null)
                  Wrap(
                    spacing: 8,
                    crossAxisAlignment: WrapCrossAlignment.center,
                    children: studyActions,
                  ),
              ],
            ),
          )
        else ...[
          Wrap(
            crossAxisAlignment: WrapCrossAlignment.center,
            children: primaryActions,
          ),
          if (studyStatus != null)
            Wrap(
              spacing: EditorialSpacing.sm,
              crossAxisAlignment: WrapCrossAlignment.center,
              children: studyActions,
            ),
        ],
        if (isAnalysis && !contextual) ...sourceContexts,
        LearningNoteSection(
          title: 'AI 語境解說',
          content: Text(note.explanation),
          contextual: contextual,
        ),
        if (note.grammar case final grammar?)
          ..._buildGrammarSections(context, grammar),
        if (note.sentenceAnalysis case final analysis?)
          ..._buildAnalysisSections(context, analysis),
        if (note.lemma != null && note.lemma != note.displayText)
          LearningNoteSection(
            title: '原形',
            content: Text(note.lemma!),
            contextual: contextual,
          ),
        if (note.sense != null)
          LearningNoteSection(
            title: '語境義（英文）',
            content: Text(note.sense!),
            contextual: contextual,
          ),
        if (note.usage != null)
          LearningNoteSection(
            title: '用法',
            content: Text(note.usage!),
            contextual: contextual,
          ),
        if (note.collocations.isNotEmpty)
          LearningNoteSection(
            title: '常見搭配',
            content: LearningNoteTermsRow(note.collocations),
            contextual: contextual,
          ),
        if (note.wordFamily.isNotEmpty)
          LearningNoteSection(
            title: '衍生詞',
            content: LearningNoteTermsRow(note.wordFamily),
            contextual: contextual,
          ),
        if (note.alternatives.isNotEmpty)
          LearningNoteSection(
            title: '相近用語',
            content: LearningNoteTermsRow(note.alternatives),
            contextual: contextual,
          ),
        if (!isAnalysis && !contextual) ...sourceContexts,
        if (note.examples.isNotEmpty) ...[
          LearningNoteHeading('AI 自造例句（非原始字幕）', contextual: contextual),
          for (final example in contextual ? note.examples.take(1) : note.examples)
            _buildDetailedExample(context, example),
        ],
        if (contextual) ...sourceContexts,
      ],
    );
  }

  List<Widget> _buildPrimaryActions(int? focus) => <Widget>[
    if (_lexical)
      DictionarySpeechButton(
        enabled: transportAvailable,
        text: note.lemma ?? note.displayText,
        locale: 'en-US',
        label: '朗讀 ${note.displayText}',
        caption: '朗讀',
      ),
    if (onDictionary != null)
      TextButton.icon(
        onPressed: dictionaryEnabled
            ? () => onDictionary!(
                focus != null && focus >= 0 && focus < note.contexts.length
                    ? focus
                    : 0,
              )
            : null,
        icon: const Icon(Icons.menu_book_outlined),
        label: const Text('查字典／收藏'),
      ),
  ];

  List<Widget> _buildStudyActions() => <Widget>[
    const Text('學習狀態'),
    DropdownButton<StudyStatus>(
      key: ValueKey('study-status-${note.id}'),
      value: studyStatus,
      items: [
        for (final status in StudyStatus.values)
          DropdownMenuItem(value: status, child: Text(status.label)),
      ],
      onChanged: studyEnabled && onStudy != null
          ? (status) {
              if (status != null) onStudy!(status);
            }
          : null,
    ),
    if (onSaveStudy != null)
      TextButton.icon(
        onPressed: studyEnabled ? onSaveStudy : null,
        icon: Icon(studySaved ? Icons.bookmark : Icons.bookmark_border),
        label: Text(studySaved ? '取消收藏學習重點' : '收藏學習重點'),
      ),
  ];

  List<Widget> _buildGrammarSections(
    BuildContext context,
    LearningGrammarDetails grammar,
  ) => [
    LearningNoteSection(
      title: '文法規則（AI）',
      content: Text(grammar.rule),
      contextual: contextual,
    ),
    LearningNoteSection(
      title: '句型結構（AI）',
      content: contextual
          ? LearningNoteAnalysisBlock(grammar.structure)
          : LearningNoteFormulaBlock(grammar.structure),
      contextual: contextual,
    ),
    if (!contextual)
      LearningNoteSection(
        title: 'AI 改寫（非原始字幕）',
        content: Text(
          grammar.rewrite,
          style: EditorialTypography.english(context),
        ),
        contextual: contextual,
      ),
    if (!contextual && grammar.commonMistakes.isNotEmpty) ...[
      LearningNoteHeading('常見錯誤與說明（AI）', contextual: contextual),
      for (final mistake in grammar.commonMistakes)
        Padding(
          padding: const EdgeInsets.only(bottom: EditorialSpacing.sm),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Text(
                mistake.english,
                style: EditorialTypography.english(context),
              ),
              Text(
                mistake.zhTw,
                style: EditorialTypography.translation(context),
              ),
            ],
          ),
        ),
    ],
  ];

  List<Widget> _buildAnalysisSections(
    BuildContext context,
    LearningSentenceDetails analysis,
  ) {
    final theme = Theme.of(context);
    return [
      LearningNoteSection(
        title: '句子主幹（AI 分析）',
        content: LearningNoteAnalysisBlock(analysis.mainClause),
        contextual: contextual,
      ),
      LearningNoteHeading('逐步拆解（AI 分析）', contextual: contextual),
      for (final (index, step)
          in (contextual ? analysis.steps.take(2) : analysis.steps).indexed)
        Padding(
          padding: const EdgeInsets.only(bottom: EditorialSpacing.md),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Text('步驟 ${index + 1}', style: theme.textTheme.labelMedium),
              LearningNoteAnalysisBlock(step.text),
              const SizedBox(height: EditorialSpacing.xs),
              Text(step.explanation),
            ],
          ),
        ),
    ];
  }

  List<Widget> _buildSourceContexts(
    BuildContext context,
    int? focus,
    bool isAnalysis,
  ) {
    final colors = EditorialColors.of(context);
    final theme = Theme.of(context);
    final orderedContexts = [
      if (focus != null && focus >= 0 && focus < note.contexts.length)
        (focus, note.contexts[focus]),
      if (!contextual)
        ...note.contexts.indexed.where((entry) => entry.$1 != focus),
    ];
    return <Widget>[
      if (note.contexts.isNotEmpty) ...[
        LearningNoteHeading(
          '字幕原句（${note.contexts.length}）',
          contextual: contextual,
        ),
        for (final (index, original) in orderedContexts.take(visibleContexts))
          Container(
            margin: const EdgeInsets.only(bottom: EditorialSpacing.md),
            padding: EdgeInsets.all(contextual ? 0 : 12),
            decoration: contextual
                ? null
                : BoxDecoration(
                    color: colors.activeSubtitle,
                    borderRadius: BorderRadius.circular(8),
                  ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                if (index == focus)
                  Text('點選的字幕原句', style: theme.textTheme.labelMedium),
                buildLearningOriginalText(context, original, size: 18),
                Wrap(
                  spacing: 4,
                  crossAxisAlignment: WrapCrossAlignment.center,
                  children: [
                    if (onLocate != null && original.originalContext != null)
                      TextButton.icon(
                        onPressed: clipEnabled && activeClipKey == null
                            ? () => onLocate!(index)
                            : null,
                        icon: const Icon(Icons.my_location),
                        label: const Text('定位原文字幕'),
                      ),
                    if (onClip != null && original.originalContext != null)
                      TextButton.icon(
                        onPressed:
                            clipEnabled &&
                                (activeClipKey == null ||
                                    activeClipKey ==
                                        learningClipKey(note.id, index))
                            ? () => onClip!(index)
                            : null,
                        icon: Icon(
                          activeClipKey == learningClipKey(note.id, index)
                              ? Icons.stop_circle_outlined
                              : Icons.play_circle_outline,
                        ),
                        label: Text(
                          activeClipKey == learningClipKey(note.id, index)
                              ? '停止原音'
                              : '播放字幕原音（整句）',
                        ),
                      ),
                    if (isAnalysis)
                      DictionarySpeechButton(
                        enabled: transportAvailable,
                        text: original.english,
                        locale: 'en-US',
                        label: '朗讀字幕原句',
                        caption: 'TTS 朗讀原句',
                      ),
                  ],
                ),
                if (original.matchedText != original.english || !isAnalysis)
                  Text(
                    '出現詞句：${original.matchedText}',
                    style: theme.textTheme.bodySmall,
                  ),
                if (original.translations.isNotEmpty) ...[
                  Text('對應中文字幕（可能含相鄰句）', style: theme.textTheme.bodySmall),
                  Text(
                    original.translations.join('\n'),
                    style: EditorialTypography.translation(
                      context,
                      color: readableTranslation(
                        colors.textSecondary,
                        colors.background,
                        1,
                      ),
                    ),
                  ),
                ] else
                  const Text('未提供已驗證的對應中文字幕'),
                if (index > 0 && onDictionary != null)
                  TextButton(
                    onPressed: dictionaryEnabled
                        ? () => onDictionary!(index)
                        : null,
                    child: const Text('查字典並補加此原句'),
                  ),
              ],
            ),
          ),
      ],
      if (!contextual && note.contexts.length > visibleContexts)
        TextButton(onPressed: onShowMoreContexts, child: const Text('顯示更多原句')),
    ];
  }

  Widget _buildDetailedExample(
    BuildContext context,
    LearningNoteExample example,
  ) => Padding(
    padding: const EdgeInsets.only(bottom: EditorialSpacing.sm),
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (!contextual)
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Expanded(
                child: Text(
                  example.english,
                  style: EditorialTypography.english(context),
                ),
              ),
              DictionarySpeechButton(
                enabled: transportAvailable,
                text: example.english,
                locale: 'en-US',
                label: '朗讀 AI 英文例句',
              ),
            ],
          )
        else
          Text(example.english, style: EditorialTypography.english(context)),
        Text(example.zhTw, style: EditorialTypography.translation(context)),
        if (contextual)
          Align(
            alignment: Alignment.centerLeft,
            child: DictionarySpeechButton(
              enabled: transportAvailable,
              text: example.english,
              locale: 'en-US',
              label: '朗讀 AI 英文例句',
              caption: '朗讀例句',
            ),
          ),
      ],
    ),
  );
}
