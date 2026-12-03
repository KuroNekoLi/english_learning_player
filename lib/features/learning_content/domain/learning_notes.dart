import '../../dictionary/domain/original_word_context.dart';
import '../domain/learning_document.dart';
import '../learning_content_repository.dart';

enum LearningNotesCategory { vocabulary, expression, grammar, sentenceAnalysis }

/// An explicit session filter, not a learner profile or difficulty prediction.
enum LearningNotesLevel { all, a1, a2, b1, b2, c1, c2, unknown }

final class LearningGrammarDetails {
  const LearningGrammarDetails({
    required this.rule,
    required this.structure,
    required this.rewrite,
    required this.commonMistakes,
  });
  final String rule, structure, rewrite;
  final List<LearningNoteExample> commonMistakes;
}

final class LearningSentenceStep {
  const LearningSentenceStep(this.text, this.explanation);
  final String text, explanation;
}

final class LearningSentenceDetails {
  const LearningSentenceDetails({
    required this.mainClause,
    required this.steps,
  });
  final String mainClause;
  final List<LearningSentenceStep> steps;
}

final class LearningNoteExample {
  const LearningNoteExample(this.english, this.zhTw);
  final String english, zhTw;
}

final class LearningNoteContext {
  const LearningNoteContext({
    required this.english,
    required this.matchedText,
    required this.translations,
    this.matchStart,
    this.matchEnd,
    this.originalContext,
    this.cueIds = const {},
  });
  final String english, matchedText;
  final int? matchStart, matchEnd;
  final List<String> translations;
  final OriginalWordContext? originalContext;
  final Set<String> cueIds;
}

final class LearningNote {
  const LearningNote({
    required this.id,
    required this.category,
    required this.displayText,
    required this.meaning,
    required this.explanation,
    required this.subtype,
    required this.contexts,
    required this.examples,
    this.cefr,
    this.lemma,
    this.partOfSpeech,
    this.ipa,
    this.sense,
    this.usage,
    this.grammar,
    this.sentenceAnalysis,
    this.collocations = const [],
    this.wordFamily = const [],
    this.alternatives = const [],
  });
  final String id, displayText, meaning, explanation, subtype;
  final LearningNotesCategory category;
  final String? cefr, lemma, partOfSpeech, ipa, sense, usage;
  final List<String> collocations, wordFamily, alternatives;
  final LearningGrammarDetails? grammar;
  final LearningSentenceDetails? sentenceAnalysis;
  final List<LearningNoteContext> contexts;
  final List<LearningNoteExample> examples;
}

final class LearningNotesState {
  const LearningNotesState({
    this.availability,
    this.documentId,
    this.notes = const [],
    this.history = const [],
    this.pendingCount = 0,
  });
  final LearningAvailability? availability;
  final String? documentId;
  final List<LearningNote> notes;
  final List<LearningRevision> history;
  final int pendingCount;
  bool get isCurrent => availability == LearningAvailability.current;
  List<LearningNote> filter(
    LearningNotesCategory category, {
    String? cueId,
    LearningNotesLevel level = LearningNotesLevel.all,
  }) => List.unmodifiable(
    notes.where(
      (n) =>
          n.category == category &&
          (level == LearningNotesLevel.all ||
              (level == LearningNotesLevel.unknown
                  ? n.cefr == null
                  : n.cefr == level.name.toUpperCase())) &&
          (cueId == null || n.contexts.any((c) => c.cueIds.contains(cueId))),
    ),
  );
}

/// Pure presentation projection. Never maps AI examples to audio or dictionary
/// definitions. Only a validated current source may create a saved context.
LearningNotesState projectLearningNotes({
  required LearningContentSnapshot? snapshot,
  required String materialTitle,
  required List<LearningRevision> history,
  required int pendingCount,
}) {
  final payload = snapshot?.availability == LearningAvailability.invalid
      ? null
      : snapshot?.payload;
  if (payload == null) {
    return LearningNotesState(
      availability: snapshot?.availability,
      documentId: snapshot?.revision.documentId,
      history: List.unmodifiable(history),
      pendingCount: pendingCount,
    );
  }
  final validated = snapshot?.canLocate == true ? snapshot!.validated : null;
  final sentences = {
    for (final raw in payload['sentences'] as List<Object?>)
      (raw as LearningJson)['sentenceId'] as String: raw,
  };
  final sourceSentences = {
    for (final s in validated?.source.sentences ?? []) s.id: s,
  };
  final notes = <LearningNote>[];
  for (final raw in payload['items'] as List<Object?>) {
    final item = raw as LearningJson;
    final kind = item['kind'];
    final category = switch (kind) {
      'vocabulary' => LearningNotesCategory.vocabulary,
      'expression' => LearningNotesCategory.expression,
      'grammar' => LearningNotesCategory.grammar,
      'sentenceAnalysis' => LearningNotesCategory.sentenceAnalysis,
      _ => null,
    };
    if (category == null) continue;
    final detail = item['details'] as LearningJson;
    final contexts = <LearningNoteContext>[];
    for (final rawOccurrence in item['occurrences'] as List<Object?>) {
      final occurrence = rawOccurrence as LearningJson;
      final id = occurrence['sentenceId'] as String;
      final sentence = sentences[id];
      if (sentence == null) continue;
      final text = sentence['text'] as String;
      final matching = occurrence['matchedText'] as String;
      final sourceSentence = sourceSentences[id];
      final translations = <String>{};
      final cueIds = <String>{};
      OriginalWordContext? originalContext;
      if (validated != null && sourceSentence != null) {
        for (final span in sourceSentence.resolve(
          validated.source.cues,
          occurrence['start'] as int,
          occurrence['end'] as int,
        )) {
          cueIds.add(validated.source.cues[span.cueOrdinal].id);
        }
        for (final span in sourceSentence.spans) {
          final cue = validated.source.cues[span.cueOrdinal];
          for (final translation
              in snapshot!.timeline?.translationsFor(cue.id) ?? []) {
            if (translation.text.trim().isNotEmpty) {
              translations.add(translation.text.trim());
            }
          }
        }
        final offset = snapshot!.englishOffsetMs;
        final range = offset == null
            ? null
            : validated.source.playbackRange(
                sourceSentence.spans,
                offsetMs: offset,
              );
        if (range != null) {
          originalContext = OriginalWordContext(
            materialId: snapshot.revision.materialId,
            materialTitle: materialTitle,
            startMs: range.startMs,
            endMs: range.endMs,
            english: text,
            translations: List.unmodifiable(translations),
          );
        }
      }
      contexts.add(
        LearningNoteContext(
          english: text,
          matchedText: matching,
          matchStart: occurrence['start'] as int,
          matchEnd: occurrence['end'] as int,
          translations: List.unmodifiable(translations),
          cueIds: Set.unmodifiable(cueIds),
          originalContext: originalContext,
        ),
      );
    }
    List<String> strings(String key) =>
        List.unmodifiable((detail[key] as List<Object?>? ?? []).cast<String>());
    notes.add(
      LearningNote(
        id: item['itemId'] as String,
        category: category,
        displayText: item['displayText'] as String,
        meaning: item['meaningZhTw'] as String,
        explanation: item['explanationZhTw'] as String,
        subtype: item['subtype'] as String,
        cefr: item['cefrEstimate'] as String?,
        lemma: detail['lemma'] as String?,
        partOfSpeech: detail['partOfSpeech'] as String?,
        ipa: detail['ipa'] as String?,
        sense: detail['sense'] as String?,
        usage: detail['usage'] as String?,
        grammar: category == LearningNotesCategory.grammar
            ? LearningGrammarDetails(
                rule: detail['rule'] as String,
                structure: detail['structure'] as String,
                rewrite: detail['rewrite'] as String,
                commonMistakes: List.unmodifiable(
                  (detail['commonMistakes'] as List<Object?>).map((raw) {
                    final mistake = raw as LearningJson;
                    return LearningNoteExample(
                      mistake['english'] as String,
                      mistake['zhTw'] as String,
                    );
                  }),
                ),
              )
            : null,
        sentenceAnalysis: category == LearningNotesCategory.sentenceAnalysis
            ? LearningSentenceDetails(
                mainClause: detail['mainClause'] as String,
                steps: List.unmodifiable(
                  (detail['steps'] as List<Object?>).map((raw) {
                    final step = raw as LearningJson;
                    return LearningSentenceStep(
                      step['text'] as String,
                      step['explanationZhTw'] as String,
                    );
                  }),
                ),
              )
            : null,
        collocations: strings('collocations'),
        wordFamily: strings('wordFamily'),
        alternatives: strings('alternatives'),
        contexts: List.unmodifiable(contexts),
        examples: List.unmodifiable(
          (item['generatedExamples'] as List<Object?>).map((raw) {
            final example = raw as LearningJson;
            return LearningNoteExample(
              example['english'] as String,
              example['zhTw'] as String,
            );
          }),
        ),
      ),
    );
  }
  return LearningNotesState(
    availability: snapshot?.availability,
    documentId: snapshot?.revision.documentId,
    notes: List.unmodifiable(notes),
    history: List.unmodifiable(history),
    pendingCount: pendingCount,
  );
}
