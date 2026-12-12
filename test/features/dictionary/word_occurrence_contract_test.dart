import 'package:english_learning_player/core/content/content_ref.dart';
import 'package:english_learning_player/features/dictionary/domain/word_occurrence.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  final digest = 'a' * 64;
  ContentRef shared(String material, String release) =>
      ContentRef.platform(materialId: material, releaseId: release);
  ContentRef personal(String uid) =>
      ContentRef.private(ownerId: uid, materialId: 'lesson', releaseId: 'r1');
  WordOccurrence posting(
    ContentRef ref, {
    String word = 'inflation',
    String cue = 's1',
  }) => WordOccurrence(
    lemma: word,
    content: ref,
    transcriptSha256: digest,
    segmentId: cue,
    startMs: 1000,
    endMs: 2000,
  );

  test('same word and material ID never leak across owners', () {
    final index = WordOccurrenceIndex();
    final platform = shared('lesson', 'r1');
    for (final ref in [platform, personal('alice'), personal('bob')]) {
      index.replaceRelease(ref, digest, [posting(ref), posting(ref)]);
    }
    expect(
      index
          .lookup('INFLATION', viewerUid: 'alice', canReadPlatform: (_) => true)
          .map((p) => p.content),
      unorderedEquals([platform, personal('alice')]),
    );
    expect(
      index
          .lookup('inflation', viewerUid: 'bob', canReadPlatform: (_) => false)
          .map((p) => p.content),
      [personal('bob')],
    );
    expect(
      index.lookup(
        'inflation',
        viewerUid: 'carol',
        canReadPlatform: (_) => false,
      ),
      isEmpty,
    );
  });

  test('new release replaces only its own derived postings; new material adds examples', () {
    final index = WordOccurrenceIndex();
    final a = shared('lesson', 'r1'),
        b = shared('lesson', 'r2'),
        c = shared('new', 'r1');
    index.replaceRelease(a, digest, [posting(a)]);
    index.replaceRelease(personal('alice'), digest, [
      posting(personal('alice')),
    ]);
    index.replaceRelease(b, digest, [posting(b, word: 'economy')]);
    index.replaceRelease(c, digest, [posting(c)]);
    expect(
      index
          .lookup('inflation', viewerUid: 'alice', canReadPlatform: (_) => true)
          .map((p) => p.content),
      unorderedEquals([personal('alice'), c]),
    );
    expect(
      index
          .lookup('economy', viewerUid: 'alice', canReadPlatform: (_) => true)
          .single
          .content,
      b,
    );
    index.removeMaterial(personal('alice'));
    expect(
      index
          .lookup('inflation', viewerUid: 'alice', canReadPlatform: (_) => true)
          .single
          .content,
      c,
    );
  });

  test('reject mixed references before changing existing index', () {
    final index = WordOccurrenceIndex(), a = shared('lesson', 'r1');
    index.replaceRelease(a, digest, [posting(a)]);
    expect(
      () => index.replaceRelease(a, digest, [posting(personal('bob'))]),
      throwsFormatException,
    );
    expect(
      index
          .lookup('inflation', viewerUid: 'alice', canReadPlatform: (_) => true)
          .single
          .content,
      a,
    );
    expect(
      () => ContentRef.private(
        ownerId: '',
        materialId: 'lesson',
        releaseId: 'r1',
      ),
      throwsFormatException,
    );
  });
}
