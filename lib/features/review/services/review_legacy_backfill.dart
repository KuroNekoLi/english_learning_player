import 'package:uuid/uuid.dart';

import '../../dictionary/domain/saved_dictionary_word.dart';
import '../../listening_edition/providers/edition_view_model.dart';
import '../../listening_edition/domain/news_catalog.dart';
import '../../listening_edition/domain/vocabulary.dart';
import '../domain/fsrs_scheduler.dart';
import '../domain/review_models.dart';
import '../data/review_repository.dart';

const _uuid = Uuid();

/// Idempotently seeds `review_cards` from legacy Newsroom bookmarks and
/// existing WordBank entries without mutating either source store.
Future<int> backfillLegacyReviewCards({
  required ReviewRepository repository,
  required Journal journal,
  required List<Article> articles,
  required List<SavedDictionaryWord> wordBank,
  required DateTime now,
}) async {
  final existing = await repository.listCards(includeArchived: true);
  final knownIds = existing.map((c) => c.cardId).toSet();
  final nowMs = now.millisecondsSinceEpoch;
  var added = 0;

  // 1. Newsroom vocabulary notes (WordUse)
  for (final use in vocabulary(articles)) {
    if (!journal.saved.contains(use.key)) continue;
    final id = reviewCardId(ReviewSourceKind.newsroomVocab, use.key);
    if (!knownIds.add(id)) continue;
    final dueMs = journal.learned.contains(use.key)
        ? (journal.reviewAfter[use.key] ?? nowMs + Duration.millisecondsPerDay)
        : nowMs;
    await repository.upsertCard(
      ReviewCard(
        cardId: id,
        ownerId: repository.ownerId,
        sourceKind: ReviewSourceKind.newsroomVocab,
        sourceKey: use.key,
        term: use.term,
        meaning: use.gloss,
        englishSentence: use.hit.clip.line.english,
        chineseSentence: use.hit.clip.line.chinese,
        materialId: use.article.issue?.materialId ?? '',
        cueStartMs: use.article.starts[use.note.index],
        cueEndMs: use.article.ends[use.note.index],
        hasOriginalAudio: use.article.playable,
        fsrs: FsrsCardState.initial(dueAtMs: dueMs),
        revision: 1,
        updatedAtMs: nowMs,
        opId: _uuid.v4(),
      ),
      enqueueSync: false,
    );
    added++;
  }

  // 2. Newsroom saved sentences
  for (final article in articles) {
    for (var i = 0; i < article.story.lines.length; i++) {
      final clip = article.story.clip(i);
      if (!journal.saved.contains(clip.key)) continue;
      final id = reviewCardId(ReviewSourceKind.newsroomSentence, clip.key);
      if (!knownIds.add(id)) continue;
      final dueMs = journal.learned.contains(clip.key)
          ? (journal.reviewAfter[clip.key] ??
                nowMs + Duration.millisecondsPerDay)
          : nowMs;
      final term = clip.line.phrase.isNotEmpty
          ? clip.line.phrase
          : clip.line.english;
      await repository.upsertCard(
        ReviewCard(
          cardId: id,
          ownerId: repository.ownerId,
          sourceKind: ReviewSourceKind.newsroomSentence,
          sourceKey: clip.key,
          term: term,
          meaning: clip.line.note.isNotEmpty
              ? clip.line.note
              : clip.line.chinese,
          englishSentence: clip.line.english,
          chineseSentence: clip.line.chinese,
          materialId: article.issue?.materialId ?? '',
          cueStartMs: article.starts[i],
          cueEndMs: article.ends[i],
          hasOriginalAudio: article.playable,
          fsrs: FsrsCardState.initial(dueAtMs: dueMs),
          revision: 1,
          updatedAtMs: nowMs,
          opId: _uuid.v4(),
        ),
        enqueueSync: false,
      );
      added++;
    }
  }

  // 3. Dictionary WordBank entries
  for (final entry in wordBank) {
    final id = reviewCardId(ReviewSourceKind.wordBank, entry.key);
    if (!knownIds.add(id)) continue;
    final ctx = entry.originalContext;
    final def = entry.word.entries
        .expand((e) => e.definitions)
        .firstOrNull;
    final meaning = def == null
        ? ''
        : (def.zhDefinition.isNotEmpty ? def.zhDefinition : def.enDefinition);
    await repository.upsertCard(
      ReviewCard(
        cardId: id,
        ownerId: repository.ownerId,
        sourceKind: ReviewSourceKind.wordBank,
        sourceKey: entry.key,
        term: entry.word.word,
        meaning: meaning,
        englishSentence: ctx?.english ?? '',
        chineseSentence: ctx?.translations.join(' ') ?? '',
        materialId: ctx?.materialId ?? '',
        cueStartMs: ctx?.startMs,
        cueEndMs: ctx?.endMs,
        hasOriginalAudio: ctx != null,
        fsrs: FsrsCardState.initial(dueAtMs: nowMs),
        revision: 1,
        updatedAtMs: nowMs,
        opId: _uuid.v4(),
      ),
      enqueueSync: false,
    );
    added++;
  }

  return added;
}
