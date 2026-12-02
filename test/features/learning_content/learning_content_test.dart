import 'dart:convert';
import 'dart:io';

import 'package:test/test.dart';

import 'package:english_learning_player/features/learning_content/domain/learning_document.dart';
import 'package:english_learning_player/features/learning_content/domain/learning_schema.dart';
import 'package:english_learning_player/features/learning_content/domain/learning_source.dart';
import 'package:english_learning_player/features/subtitles/domain/subtitle_models.dart';

const fixtureDir = 'test/fixtures/learning_content';
final validator = LearningContentValidator();

List<int> srt(
  String a,
  String b, {
  String secondTime = '00:00:03,000 --> 00:00:06,000',
}) =>
    utf8.encode('7\n00:00:01,000 --> 00:00:03,000\n$a\n\n7\n$secondTime\n$b\n');

LearningJson readFixture() =>
    jsonDecode(File('$fixtureDir/synthetic.learning.json').readAsStringSync())
        as LearningJson;
List<int> encode(LearningJson json) => utf8.encode(jsonEncode(json));
LearningJson map(Object? value) => value as LearningJson;
List<Object?> list(Object? value) => value as List<Object?>;
LearningJson firstItem(LearningJson json) => map(list(json['items']).first);
LearningJson firstOccurrence(LearningJson json) =>
    map(list(firstItem(json)['occurrences']).first);

void main() {
  late LearningSource source;
  late LearningJson fixture;
  setUp(() {
    source = LearningSource.fromSrt(
      File('$fixtureDir/synthetic.srt').readAsBytesSync(),
    );
    fixture = readFixture();
  });
  group('T-LC-01 reconstruction', () {
    test('independently authored golden sidecar and schema parity', () {
      expect(
        jsonDecode(learningSchemaJson),
        jsonDecode(
          File('docs/learning-content/learning-v1.schema.json')
              .readAsStringSync(),
        ),
      );
      final doc = validator.validate(encode(fixture), source);
      expect(doc.items, hasLength(4));
      expect(
        source.sentences.first.text,
        'Dr. Lee will come under fire today.',
      );
      final span = doc.resolveOccurrence(firstOccurrence(fixture));
      expect(span.map((s) => s.cueOrdinal), [0, 1]);
      expect(
        source.cues[0].text.substring(span.first.start, span.first.end),
        'come',
      );
      expect(
        source.cues[1].text.substring(span.last.start, span.last.end),
        'under fire',
      );
      expect(source.playbackRange(span, offsetMs: 200, durationMs: 5500), (
        startMs: 1200,
        endMs: 5500,
      ));
      expect(source.playbackRange(span, offsetMs: -8000), isNull);
    });
    test('multiline whitespace and two sentences in a cue', () {
      final src = LearningSource.fromSrt(
        srt('Value is 3.14. Dr. Lee', 'will\n speak. Next question?'),
      );
      expect(src.sentences.map((s) => s.text), [
        'Value is 3.14.',
        'Dr. Lee will speak.',
        'Next question?',
      ]);
      final sentence = src.sentences[1];
      final spans = sentence.resolve(src.cues, 8, 18);
      expect(spans.map((s) => s.cueOrdinal), [1]);
      expect(
        src.cues[1].text.substring(spans.first.start, spans.first.end),
        'will\n speak',
      );
    });
    test('overlap uncertain and long gap breaks incomplete sentence', () {
      final overlap = LearningSource.fromSrt(
        srt('We plan', 'to go.', secondTime: '00:00:02,000 --> 00:00:04,000'),
      );
      expect(overlap.sentences.single.uncertain, isTrue);
      final gap = LearningSource.fromSrt(
        srt('We plan', 'to go.', secondTime: '00:00:10,000 --> 00:00:12,000'),
      );
      expect(gap.sentences.map((s) => s.text), ['We plan', 'to go.']);
      expect(gap.sentences.first.uncertain, isTrue);
    });
    test('marker excluded; repeated terms map to exact occurrence', () {
      final src = LearningSource.fromSrt(srt('[Music]\nGo go.', 'Again.'));
      final sentence = src.sentences.first;
      expect(sentence.text, 'Go go.');
      expect(sentence.resolve(src.cues, 3, 5).single.start, 11);
    });
    test('UTF-16 surrogate pair boundaries', () {
      final src = LearningSource.fromSrt(srt('Go 😀 now.', 'Yes.'));
      final sentence = src.sentences.first;
      expect(sentence.resolve(src.cues, 3, 5).single.end, 5);
      expect(() => sentence.resolve(src.cues, 4, 5), throwsFormatException);
    });
    test(
      'bilingual splitter preserves only English, bad mixed source rejected',
      () {
        expect(source.cues.every((c) => !c.text.contains('李')), isTrue);
        expect(source.chineseAnchorHash, isNotNull);
        expect(
          () => LearningSource.fromSrt(srt('Hi 中文', 'Bye.')),
          throwsFormatException,
        );
        expect(() => LearningSource.fromSrt([0xff]), throwsA(isA<Exception>()));
      },
    );
    test('separate Chinese SRT and ambiguous source', () {
      final src = LearningSource.fromSrt(
        srt('Hello.', 'Yes.'),
        chineseBytes: srt('你好。', '是的。'),
      );
      expect(src.chineseAnchorHash, isNotNull);
      expect(src.sentences.map((s) => s.text), ['Hello.', 'Yes.']);
      expect(
        () => LearningSource.fromSrt(
          File('$fixtureDir/synthetic.srt').readAsBytesSync(),
          chineseBytes: srt('你好。', '是的。'),
        ),
        throwsFormatException,
      );
    });
    test('does not discard parenthesized speech', () {
      final src = LearningSource.fromSrt(srt('(I agree.)', 'Yes.'));
      expect(src.sentences.first.text, '(I agree.)');
    });
    test('track identity/offset not embedded in portable anchors', () {
      SubtitleTrack track(
        String owner,
        String id,
        String language,
        List<SubtitleCue> cues,
      ) => SubtitleTrack(
        id: id,
        ownerId: owner,
        materialId: 'm',
        languageTag: language,
        sourceName: 'arbitrary',
        originalBytes: [1, 2],
        revision: 2,
        offsetMs: 500,
        selectionMode: SubtitleSelectionMode.manual,
        isSelected: true,
        cues: cues,
      );
      final a = LearningSource.fromTracks(track('a', 'one', 'en', source.cues));
      final b = LearningSource.fromTracks(
        track('b', 'two', 'en-US', source.cues),
      );
      expect(a.englishAnchorHash, b.englishAnchorHash);
      expect(
        () => LearningSource.fromTracks(
          track('a', 'one', 'en', source.cues),
          chinese: track('b', 'two', 'zh', source.cues),
        ),
        throwsFormatException,
      );
    });
  });
  group('T-LC-02 rejection and version classification', () {
    void rejects(void Function(LearningJson) change, String code) {
      change(fixture);
      expect(
        () => validator.validate(encode(fixture), source),
        throwsA(
          isA<LearningValidationException>().having(
            (e) => e.code,
            'code',
            code,
          ),
        ),
      );
    }

    test(
      'unknown schema',
      () => rejects((j) => j['schemaVersion'] = 2, 'invalidEnum'),
    );
    test(
      'unknown fields',
      () => rejects((j) => j['ownerId'] = 'private', 'unknownField'),
    );
    test(
      'AI invented raw time',
      () => rejects((j) {
        map(
          list(map(list(j['sentences']).first)['sourceSpans']).first,
        )['rawStartMs'] = 99;
      }, 'sentenceOrAnchorMismatch'),
    );
    test(
      'AI invented cue text hash',
      () => rejects((j) {
        map(
          list(map(list(j['sentences']).first)['sourceSpans']).first,
        )['cueTextHash'] = '0' * 64;
      }, 'sentenceOrAnchorMismatch'),
    );
    test(
      'unknown sentence',
      () => rejects(
        (j) => firstOccurrence(j)['sentenceId'] = 'missing',
        'unknownSentence',
      ),
    );
    test(
      'wrong matched text',
      () => rejects(
        (j) => firstOccurrence(j)['matchedText'] = 'invented',
        'occurrenceTextMismatch',
      ),
    );
    test(
      'range outside source',
      () => rejects(
        (j) => firstOccurrence(j)['end'] = 9999,
        'invalidOccurrenceRange',
      ),
    );
    test(
      'duplicate item',
      () =>
          rejects((j) => list(j['items']).add(firstItem(j)), 'duplicateItemId'),
    );
    test(
      'duplicate occurrence',
      () => rejects(
        (j) => list(firstItem(j)['occurrences']).add(firstOccurrence(j)),
        'duplicateOccurrence',
      ),
    );
    test(
      'invalid item identity',
      () => rejects((j) => firstItem(j)['itemId'] = '0' * 64, 'invalidItemId'),
    );
    test(
      'invalid category details',
      () => rejects((j) => firstItem(j)['details'] = {}, 'invalidVariant'),
    );
    test(
      'invalid date',
      () => rejects(
        (j) => map(j['generation'])['generatedAt'] = '2026-02-31T00:00:00Z',
        'invalidTimestamp',
      ),
    );
    test('oversize and malformed JSON', () {
      expect(
        () => validator.decode(List.filled(maxLearningBytes + 1, 0)),
        throwsA(isA<LearningValidationException>()),
      );
      expect(
        () => validator.decode([0xff]),
        throwsA(isA<LearningValidationException>()),
      );
      expect(
        () => validator.decode(utf8.encode('{')),
        throwsA(isA<LearningValidationException>()),
      );
    });
    test('timing change requires realignment, text change regeneration', () {
      final bytes = File('$fixtureDir/synthetic.srt').readAsStringSync();
      final timing = LearningSource.fromSrt(
        utf8.encode(bytes.replaceAll('00:00:06,000', '00:00:07,000')),
      );
      expect(validator.freshness(fixture, timing), LearningFreshness.realign);
      expect(
        () => validator.validate(encode(fixture), timing),
        throwsA(isA<LearningValidationException>()),
      );
      final changed = LearningSource.fromSrt(
        utf8.encode(bytes.replaceAll('under fire', 'under pressure')),
      );
      expect(
        validator.freshness(fixture, changed),
        LearningFreshness.regenerate,
      );
      final translation = LearningSource.fromSrt(
        utf8.encode(bytes.replaceAll('批評', '抨擊')),
      );
      expect(
        validator.freshness(fixture, translation),
        LearningFreshness.translationChanged,
      );
    });
    test('generation key deterministic, immutable verified document', () {
      final doc = validator.validate(encode(fixture), source);
      expect(
        doc.generationKey,
        validator.validate(encode(fixture), source).generationKey,
      );
      expect(() => doc.json['schemaVersion'] = 9, throwsUnsupportedError);
      expect(() => doc.items.first['key'] = 'mutated', throwsUnsupportedError);
    });
  });
}
