import 'package:material_ui/material_ui.dart';

import '../../../core/design_system/editorial_tokens.dart';
import '../../../core/design_system/editorial_typography.dart';
import '../domain/learning_content_repository.dart';
import '../domain/learning_notes.dart';

String learningClipKey(String itemId, int index) => '$itemId:$index';

String learningAvailabilityLabel(LearningAvailability availability) =>
    switch (availability) {
      LearningAvailability.current => '教材已驗證。',
      LearningAvailability.realign => '字幕時間已變更。以下為舊版教材，原句定位已停用。',
      LearningAvailability.regenerate => '英文字幕已變更。以下為舊版教材，需重新生成。',
      LearningAvailability.translationChanged => '中文字幕已變更。以下為舊版教材，需重新驗證。',
      LearningAvailability.missingSubtitle => '缺少對應字幕。以下為舊版教材，原句定位已停用。',
      LearningAvailability.invalid => '教材資料無效，請重新匯入或同步。',
    };

String learningNoteTypeLabel(LearningNote note) => switch (note.category) {
  LearningNotesCategory.vocabulary => note.partOfSpeech ?? '單字',
  LearningNotesCategory.expression => switch (note.subtype) {
    'idiom' => '慣用語',
    'phrasalVerb' => '片語動詞',
    'collocation' => '搭配詞',
    'fixedExpression' => '固定用語',
    'discourseMarker' => '語篇標記',
    'pattern' => '句型用語',
    _ => '片語',
  },
  LearningNotesCategory.grammar => switch (note.subtype) {
    'tense' => '時態',
    'clause' => '子句',
    'structure' => '句型結構',
    'pattern' => '句型規則',
    _ => '文法',
  },
  LearningNotesCategory.sentenceAnalysis => '長難句解析',
};

final class LearningNotesNotice extends StatelessWidget {
  const LearningNotesNotice(this.text, {super.key});
  final String text;

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.symmetric(vertical: EditorialSpacing.sm),
    child: Text(text, style: Theme.of(context).textTheme.bodyMedium),
  );
}

final class LearningNotesEmptyMessage extends StatelessWidget {
  const LearningNotesEmptyMessage({
    super.key,
    required this.title,
    required this.body,
    this.action,
  });

  final String title;
  final String body;
  final Widget? action;

  @override
  Widget build(BuildContext context) => Center(
    child: SingleChildScrollView(
      padding: const EdgeInsets.all(EditorialSpacing.xl),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Text(
            title,
            style: Theme.of(context).textTheme.titleMedium,
            textAlign: TextAlign.center,
          ),
          const SizedBox(height: EditorialSpacing.sm),
          Text(body, textAlign: TextAlign.center),
          ?action,
        ],
      ),
    ),
  );
}

final class LearningNoteHeading extends StatelessWidget {
  const LearningNoteHeading(
    this.title, {
    super.key,
    this.contextual = false,
  });

  final String title;
  final bool contextual;

  @override
  Widget build(BuildContext context) => Padding(
    padding: EdgeInsets.only(
      top: contextual ? EditorialSpacing.md : EditorialSpacing.lg,
      bottom: EditorialSpacing.sm,
    ),
    child: Semantics(
      header: true,
      child: Text(
        title,
        style: Theme.of(context).textTheme.labelLarge?.copyWith(
          color: EditorialColors.of(context).primary,
          fontWeight: FontWeight.w600,
        ),
      ),
    ),
  );
}

final class LearningNoteSection extends StatelessWidget {
  const LearningNoteSection({
    super.key,
    required this.title,
    required this.content,
    this.contextual = false,
  });

  final String title;
  final Widget content;
  final bool contextual;

  @override
  Widget build(BuildContext context) => Column(
    crossAxisAlignment: CrossAxisAlignment.stretch,
    children: [
      LearningNoteHeading(title, contextual: contextual),
      content,
    ],
  );
}

final class LearningNoteFormulaBlock extends StatelessWidget {
  const LearningNoteFormulaBlock(this.text, {super.key});
  final String text;

  @override
  Widget build(BuildContext context) {
    final colors = EditorialColors.of(context);
    return DecoratedBox(
      decoration: BoxDecoration(
        color: colors.surface,
        border: Border(
          left: BorderSide(color: colors.primary, width: 3),
          top: BorderSide(color: colors.divider),
          bottom: BorderSide(color: colors.divider),
          right: BorderSide(color: colors.divider),
        ),
      ),
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
        child: Text(
          text,
          style: Theme.of(context).textTheme.titleMedium?.copyWith(
            color: colors.primary,
            fontWeight: FontWeight.w600,
            height: 1.45,
          ),
        ),
      ),
    );
  }
}

final class LearningNoteAnalysisBlock extends StatelessWidget {
  const LearningNoteAnalysisBlock(this.text, {super.key});
  final String text;

  @override
  Widget build(BuildContext context) => DecoratedBox(
    decoration: BoxDecoration(
      color: EditorialColors.of(context).activeSubtitle,
      borderRadius: BorderRadius.circular(EditorialRadius.medium),
    ),
    child: Padding(
      padding: const EdgeInsets.all(EditorialSpacing.md),
      child: Text(text, style: EditorialTypography.english(context)),
    ),
  );
}

final class LearningNoteTermsRow extends StatelessWidget {
  const LearningNoteTermsRow(this.terms, {super.key});
  final List<String> terms;

  @override
  Widget build(BuildContext context) {
    final colors = EditorialColors.of(context);
    return Wrap(
      spacing: 6,
      runSpacing: 6,
      children: [
        for (final term in terms)
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
            decoration: BoxDecoration(
              color: colors.surface,
              border: Border.all(color: colors.divider),
              borderRadius: BorderRadius.circular(6),
            ),
            child: Text(term, style: Theme.of(context).textTheme.bodyMedium),
          ),
      ],
    );
  }
}

Widget buildLearningOriginalText(
  BuildContext context,
  LearningNoteContext original, {
  double size = 17,
}) {
  final style = EditorialTypography.english(
    context,
    size: size,
    height: 1.35,
  );
  final start = original.matchStart, end = original.matchEnd;
  if (start == null ||
      end == null ||
      start < 0 ||
      start >= end ||
      end > original.english.length ||
      original.english.substring(start, end) != original.matchedText ||
      original.matchedText == original.english) {
    return Text(original.english, style: style);
  }
  return Text.rich(
    TextSpan(
      children: [
        TextSpan(text: original.english.substring(0, start)),
        TextSpan(
          text: original.english.substring(start, end),
          style: TextStyle(
            color: EditorialColors.of(context).primary,
            fontWeight: FontWeight.w600,
          ),
        ),
        TextSpan(text: original.english.substring(end)),
      ],
    ),
    style: style,
  );
}

Widget buildLearningExampleText(
  BuildContext context,
  LearningNote note,
  String text,
) {
  final style = EditorialTypography.english(context, size: 17, height: 1.35);
  final lexical =
      note.category == LearningNotesCategory.vocabulary ||
      note.category == LearningNotesCategory.expression;
  if (!lexical) return Text(text, style: style);
  final target = note.lemma ?? note.displayText;
  if (target.isEmpty) return Text(text, style: style);
  // V1 has no verified example offsets: highlight only a unique, exact
  // word/phrase match, not inferred inflections or fabricated coordinates.
  final matches = RegExp(
    r'\b' + RegExp.escape(target) + r'\b',
    caseSensitive: false,
  ).allMatches(text).toList();
  if (matches.length != 1) return Text(text, style: style);
  final match = matches.single;
  return Text.rich(
    TextSpan(
      children: [
        TextSpan(text: text.substring(0, match.start)),
        TextSpan(
          text: match.group(0),
          style: TextStyle(
            color: EditorialColors.of(context).primary,
            fontWeight: FontWeight.w600,
          ),
        ),
        TextSpan(text: text.substring(match.end)),
      ],
    ),
    style: style,
  );
}
