import '../../../core/content/content_ref.dart';
import 'dictionary_word_normalizer.dart';

/// Derived posting: no duplicated subtitle text or user vocabulary state.
final class WordOccurrence {
  WordOccurrence({
    required String lemma,
    required this.content,
    required this.transcriptSha256,
    required this.segmentId,
    required this.startMs,
    required this.endMs,
  }) : lemma = normalizeOriginalContextWord(lemma) {
    if (this.lemma.isEmpty ||
        !RegExp(r'^[a-f0-9]{64}$').hasMatch(transcriptSha256) ||
        !RegExp(r'^[A-Za-z0-9_-]{1,128}$').hasMatch(segmentId) ||
        startMs < 0 ||
        endMs <= startMs) {
      throw const FormatException('Invalid occurrence');
    }
  }
  final String lemma;
  final ContentRef content;
  final String transcriptSha256;
  final String segmentId;
  final int startMs;
  final int endMs;

  ({
    String lemma,
    ContentRef content,
    String transcriptSha256,
    String segmentId,
  })
  get key => (
    lemma: lemma,
    content: content,
    transcriptSha256: transcriptSha256,
    segmentId: segmentId,
  );
}

/// In-memory reference implementation for the future persisted index.
/// Caller supplies trusted authorization; do not expose this as a server API.
/// Replacement is scoped by material identity, not by a user's saved words.
final class WordOccurrenceIndex {
  final _postings = <String, Map<Object, WordOccurrence>>{};

  void replaceRelease(
    ContentRef content,
    String transcriptSha256,
    Iterable<WordOccurrence> occurrences,
  ) {
    if (!RegExp(r'^[a-f0-9]{64}$').hasMatch(transcriptSha256)) {
      throw const FormatException('Invalid transcript digest');
    }
    final incoming = occurrences.toList(growable: false);
    if (incoming.any(
      (p) => p.content != content || p.transcriptSha256 != transcriptSha256,
    )) {
      throw const FormatException('Mixed release or transcript');
    }
    final unique = <Object, WordOccurrence>{};
    for (final p in incoming) {
      final old = unique[p.key];
      if (old != null && (old.startMs != p.startMs || old.endMs != p.endMs)) {
        throw const FormatException('Conflicting occurrence range');
      }
      unique[p.key] = p;
    }
    removeMaterial(content);
    for (final p in unique.values) {
      _postings.putIfAbsent(p.lemma, () => {})[p.key] = p;
    }
  }

  void removeMaterial(ContentRef content) {
    for (final bucket in _postings.values) {
      bucket.removeWhere(
        (_, p) => p.content.materialKey == content.materialKey,
      );
    }
    _postings.removeWhere((_, bucket) => bucket.isEmpty);
  }

  List<WordOccurrence> lookup(
    String word, {
    required String viewerUid,
    required bool Function(ContentRef) canReadPlatform,
  }) => List.unmodifiable(
    (_postings[normalizeOriginalContextWord(word)]?.values ??
            const <WordOccurrence>[])
        .where(
          (p) => p.content.scope == ContentScope.private
              ? p.content.ownerId == viewerUid
              : canReadPlatform(p.content),
        ),
  );
}
