import 'dart:convert';

import 'package:english_learning_player/features/learning_content/domain/learning_document.dart';
import 'package:english_learning_player/features/learning_content/domain/learning_source.dart';
import 'package:flutter_test/flutter_test.dart';

import '../../tool/chatgpt_learning_kit/engine.dart';
import '../../tool/learning_batch/batch_contract.dart';
import 'learning_batch_test.dart' show fixtureItems;

String time(int s) =>
    '00:' +
    (s ~/ 60).toString().padLeft(2, '0') +
    ':' +
    (s % 60).toString().padLeft(2, '0') +
    ',000';
List<int> srt(List<String> cues) => utf8.encode(
  [
    for (var i = 0; i < cues.length; i++)
      (i + 1).toString() +
          '\n' +
          time(i * 2) +
          ' --> ' +
          time(i * 2 + 2) +
          '\n' +
          cues[i] +
          '\n',
  ].join('\n'),
);

Map<String, Object?> request(List<int> bytes, String action) => {
  'action': action,
  'srtBase64': base64Encode(bytes),
};

Map<String, Object?> candidate(String kind, String id, String text) {
  final item = Map<String, Object?>.from(
    fixtureItems().firstWhere((i) => i['kind'] == kind),
  );
  item['occurrences'] = [
    {'sentenceId': id, 'matchedText': text},
  ];
  return item;
}

void main() {
  test('P0 numeric first line stays exact in bilingual source', () {
    final bytes = srt([
      'We counted them.\n我們數過了。',
      '93.\n九十三。',
      'The answer was correct.\n答案正確。',
    ]);
    final source = LearningSource.fromSrt(bytes);
    expect(source.cues.map((c) => c.text), [
      'We counted them.',
      '93.',
      'The answer was correct.',
    ]);
    expect(source.sentences[1].text, '93.');
    expect(
      source.sentences[1].quality.issues,
      contains(SentenceQualityIssue.languageNeutral),
    );
    expect(source.sentences[1].quality.lexicalEligible, isFalse);
    final plan = runKit(request(bytes, 'prepare'));
    expect(plan['sentenceCount'], 3);
    final q = asObject(plan['quality']);
    expect(q['excludedSentences'], 1);
    expect(q['status'], 'reviewRequired');
  });

  test(
    'P0 embedded 2-a.m. does not split compound; old canonical remains valid',
    () {
      final bytes = srt([
        "That's the scrolling-on-the-couch-until-2-a.m. group, right?",
      ]);
      final source = LearningSource.fromSrt(bytes);
      expect(
        source.sentences.single.text,
        "That's the scrolling-on-the-couch-until-2-a.m. group, right?",
      );
      expect(source.legacy.sentences, hasLength(2));
      final old = source.legacy;
      final chunks = makeChunks(old, 'legacy-test');
      final doc = assembleBatch(
        source: old,
        chunks: chunks,
        responses: {
          chunks.single.id: {
            'chunkId': chunks.single.id,
            'topics': [],
            'items': [candidate('vocabulary', 's1', 'group')],
          },
        },
        profile: BatchProfile(),
        generatedAt: '2026-12-02T00:00:00Z',
      );
      final encoded = utf8.encode(jsonEncode(doc.json));
      final validated = const LearningContentValidator().validate(
        encoded,
        source,
      );
      expect(validated.source.legacyMode, isTrue);
      expect(validated.source.sentences, hasLength(2));
      final o = asObject(asArray(validated.items.single['occurrences']).single);
      expect(validated.resolveOccurrence(o).single.start, greaterThan(40));
      final forged = asObject(jsonDecode(jsonEncode(doc.json)));
      asObject(forged['generation'])['engineVersion'] =
          qualityAwareEngineVersion;
      expect(
        () => const LearningContentValidator().validate(
          utf8.encode(jsonEncode(forged)),
          source,
        ),
        throwsA(
          isA<LearningValidationException>().having(
            (e) => e.code,
            'code',
            'sentenceOrAnchorMismatch',
          ),
        ),
      );
    },
  );

  test('P0 time boundary heuristic does not claim verified grammar', () {
    final bytes = srt(['We left at 2 a.m. Then we went home.']);
    final source = LearningSource.fromSrt(bytes);
    expect(source.sentences.map((s) => s.text), [
      'We left at 2 a.m.',
      'Then we went home.',
    ]);
    expect(source.sentences.first.quality.grammarEligible, isFalse);
    expect(source.sentences.first.quality.lexicalEligible, isTrue);
  });

  test('P0 marked translation excludes all sentences sharing that cue', () {
    final bytes = srt([
      '[Spoken Chinese, translated:] We agree. The answer is clear.\n中文原音。',
      'We can continue.\n我們可以繼續。',
      '[researcher name uncertain] The result is interesting.\n研究人員姓名不確定。',
    ]);
    final source = LearningSource.fromSrt(bytes);
    final marked = source.sentences.where(
      (s) => s.spans.any((sp) => sp.cueOrdinal == 0),
    );
    expect(marked, hasLength(2));
    expect(
      marked.every(
        (s) =>
            s.quality.origin == SentenceOrigin.translatedFromChinese &&
            !s.quality.lexicalEligible,
      ),
      isTrue,
    );
    expect(source.sentences.last.quality.lexicalEligible, isFalse);
    final plan = runKit(request(bytes, 'prepare'));
    final chunk = asObject(asArray(plan['chunks']).single);
    expect(
      () => runKit({
        ...request(bytes, 'assemble'),
        'jobId': plan['jobId'],
        'generatedAt': '2026-12-02T00:00:00Z',
        'responses': {
          chunk['chunkId'] as String: {
            'chunkId': chunk['chunkId'],
            'topics': [],
            'items': [candidate('vocabulary', marked.first.id, 'agree')],
          },
        },
      }),
      throwsA(
        isA<BatchException>().having(
          (e) => e.code,
          'code',
          'ineligibleSourceOccurrence',
        ),
      ),
    );
    expect(
      source.sentences
          .firstWhere((s) => s.text == 'We can continue.')
          .quality
          .origin,
      SentenceOrigin.unknown,
    );
  });

  test('P0 missing punctuation cannot form unbounded canonical sentence', () {
    final bytes = srt(
      List.generate(
        40,
        (i) => 'we continue discussing the evidence and why the current explanation is incomplete without additional context',
      ),
    );
    final source = LearningSource.fromSrt(bytes);
    expect(source.sentences.length, greaterThan(1));
    expect(
      source.sentences.map((s) => s.text).join(' '),
      source.legacy.sentences.single.text,
    );
    expect(
      source.sentences.every(
        (s) => s.text.length < 1000 && !s.quality.grammarEligible,
      ),
      isTrue,
    );
    for (final sentence in source.sentences) {
      final spans = sentence.resolve(source.cues, 0, sentence.text.length);
      expect(spans, isNotEmpty);
      expect(
        sentence.quality.issues,
        contains(SentenceQualityIssue.fallbackBoundary),
      );
    }
    final report = runKit(request(bytes, 'preflight'));
    expect(report['status'], 'blocked');
    expect(report['reasons'], contains('severeBoundaryUncertainty'));
    expect(
      () => runKit(request(bytes, 'prepare')),
      throwsA(
        isA<BatchException>().having(
          (e) => e.code,
          'code',
          'severeBoundaryUncertainty',
        ),
      ),
    );
  });

  test('P0 malformed input gives actionable preflight diagnostic', () {
    final report = runKit(
      request(
        utf8.encode('1\n00:00:99,000 --> 00:00:02,000\nBad.'),
        'preflight',
      ),
    );
    expect(report['status'], 'blocked');
    expect(asObject(report['parserWarnings'])['timestampOutOfRange'], 1);
  });
}
