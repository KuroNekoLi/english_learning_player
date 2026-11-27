import '../../subtitles/domain/subtitle_aligner.dart';
import '../../subtitles/domain/subtitle_models.dart';
import '../../subtitles/domain/subtitle_time.dart';
import 'original_word_context.dart';
import 'dictionary_word_normalizer.dart';

/// Finds all subtitle cue snapshots containing any saved word.
///
/// Matching is based on whole English tokens. Translation cues are associated
/// by the shared subtitle time aligner, never by SRT sequence numbers.
final class OriginalContextMatcher {
  const OriginalContextMatcher({this._aligner = const SubtitleAligner()});

  final SubtitleAligner _aligner;

  Map<String, List<OriginalWordContext>> match({
    required Iterable<String> words,
    required Iterable<SubtitleTrack> tracks,
    required Map<String, String> materialTitles,
  }) {
    final targetWords = words
        .map(normalizeOriginalContextWord)
        .where((word) => word.isNotEmpty)
        .toSet();
    if (targetWords.isEmpty) return const {};

    final tracksByMaterial = <String, List<SubtitleTrack>>{};
    for (final track in tracks) {
      tracksByMaterial.putIfAbsent(track.materialId, () => []).add(track);
    }

    final result = <String, Map<String, OriginalWordContext>>{
      for (final word in targetWords) word: {},
    };
    for (final materialTracks in tracksByMaterial.entries) {
      final englishTracks = materialTracks.value
          .where((track) => _isLanguage(track.languageTag, 'en'))
          .toList(growable: false);
      final translationTracks = materialTracks.value
          .where((track) => _isLanguage(track.languageTag, 'zh'))
          .toList(growable: false);
      for (final englishTrack in englishTracks) {
        final cueTranslations = <String, Set<String>>{};
        for (final translationTrack in translationTracks) {
          final alignments = _aligner.align(
            sourceCues: englishTrack.cues,
            targetCues: translationTrack.cues,
            sourceOffsetMs: englishTrack.offsetMs,
            targetOffsetMs: translationTrack.offsetMs,
          );
          final targetById = {
            for (final cue in translationTrack.cues) cue.id: cue,
          };
          for (final alignment in alignments) {
            for (final cueId in alignment.targetCueIds) {
              final translation = targetById[cueId]?.text.trim();
              if (translation != null && translation.isNotEmpty) {
                cueTranslations
                    .putIfAbsent(alignment.sourceCueId, () => <String>{})
                    .add(translation);
              }
            }
          }
        }
        for (final cue in englishTrack.cues) {
          final english = cue.text.trim();
          if (english.isEmpty) continue;
          final matchedWords = _wordsIn(english).intersection(targetWords);
          if (matchedWords.isEmpty) continue;
          final startMs = subtitleToAudioMs(cue.startMs, englishTrack.offsetMs);
          final endMs = subtitleToAudioMs(cue.endMs, englishTrack.offsetMs);
          if (startMs < 0 || endMs <= startMs) continue;
          final context = OriginalWordContext(
            materialId: materialTracks.key,
            materialTitle:
                materialTitles[materialTracks.key] ?? materialTracks.key,
            startMs: startMs,
            endMs: endMs,
            english: english,
            translations: (cueTranslations[cue.id] ?? const <String>{}).toList()
              ..sort(),
          );
          for (final word in matchedWords) {
            result[word]!.putIfAbsent(context.dedupeKey, () => context);
          }
        }
      }
    }

    return Map<String, List<OriginalWordContext>>.unmodifiable({
      for (final entry in result.entries)
        entry.key: List<OriginalWordContext>.unmodifiable(
          entry.value.values.toList()..sort((a, b) {
            final byMaterial = a.materialTitle.compareTo(b.materialTitle);
            if (byMaterial != 0) return byMaterial;
            final byStart = a.startMs.compareTo(b.startMs);
            return byStart != 0 ? byStart : a.english.compareTo(b.english);
          }),
        ),
    });
  }

  Set<String> _wordsIn(String sentence) => {
    for (final match in RegExp(
      r"[A-Za-z]+(?:['’][A-Za-z]+)*",
    ).allMatches(sentence.replaceAll('’', "'")))
      normalizeOriginalContextWord(match.group(0)!),
  };

  bool _isLanguage(String actual, String prefix) {
    final normalized = actual.toLowerCase();
    return normalized == prefix || normalized.startsWith('$prefix-');
  }
}
