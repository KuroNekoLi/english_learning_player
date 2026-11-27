import 'package:english_learning_player/features/dictionary/domain/original_context_matcher.dart';
import 'package:english_learning_player/features/subtitles/domain/subtitle_models.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  const matcher = OriginalContextMatcher();

  test(
    'finds multiple whole-word contexts and aligns translated cues by time',
    () {
      final english = _track(
        id: 'english',
        language: 'en',
        offset: 1000,
        cues: const [
          SubtitleCue(
            id: 'en-1',
            sequence: 90,
            startMs: 1000,
            endMs: 2000,
            text: 'The light is bright.',
          ),
          SubtitleCue(
            id: 'en-2',
            sequence: 4,
            startMs: 3000,
            endMs: 4000,
            text: 'We saw a light.',
          ),
          SubtitleCue(
            id: 'en-3',
            sequence: 5,
            startMs: 5000,
            endMs: 6000,
            text: 'Delight is not the same word.',
          ),
        ],
      );
      final chinese = _track(
        id: 'chinese',
        language: 'zh-TW',
        cues: const [
          SubtitleCue(
            id: 'zh-1',
            sequence: 1,
            startMs: 2000,
            endMs: 3000,
            text: '光線很明亮。',
          ),
          SubtitleCue(
            id: 'zh-2',
            sequence: 2,
            startMs: 4000,
            endMs: 5000,
            text: '我們看見一道光。',
          ),
        ],
      );

      final result = matcher.match(
        words: const ['Light', 'light'],
        tracks: [english, chinese],
        materialTitles: const {'lesson': 'Lesson'},
      );

      expect(result['light'], hasLength(2));
      expect(result['light']!.first.startMs, 2000);
      expect(result['light']!.first.translations, ['光線很明亮。']);
      expect(result['light']!.last.translations, ['我們看見一道光。']);
      expect(result.containsKey('delight'), isFalse);
    },
  );

  test(
    'keeps subtitle tracks and contexts within their material and language',
    () {
      final result = matcher.match(
        words: const ['light'],
        tracks: [
          _track(
            id: 'lesson-en',
            materialId: 'lesson',
            language: 'en',
            cues: const [
              SubtitleCue(
                id: 'en',
                sequence: 1,
                startMs: 0,
                endMs: 1000,
                text: 'A light.',
              ),
            ],
          ),
          _track(
            id: 'other-zh',
            materialId: 'other',
            language: 'zh',
            cues: const [
              SubtitleCue(
                id: 'zh',
                sequence: 1,
                startMs: 0,
                endMs: 1000,
                text: '不應配對。',
              ),
            ],
          ),
        ],
        materialTitles: const {'lesson': 'Lesson', 'other': 'Other'},
      );

      expect(result['light'], hasLength(1));
      expect(result['light']!.single.translations, isEmpty);
    },
  );
}

SubtitleTrack _track({
  required String id,
  String materialId = 'lesson',
  required String language,
  int offset = 0,
  required List<SubtitleCue> cues,
}) => SubtitleTrack(
  id: id,
  ownerId: 'owner',
  materialId: materialId,
  languageTag: language,
  sourceName: '$id.srt',
  originalBytes: const [],
  revision: 1,
  offsetMs: offset,
  selectionMode: SubtitleSelectionMode.automatic,
  isSelected: true,
  cues: cues,
);
