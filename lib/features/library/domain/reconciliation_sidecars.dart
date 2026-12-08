import 'package:crypto/crypto.dart';

import '../../subtitles/domain/subtitle_models.dart';

/// Evidence is scoped to the selected source content, not track UUIDs.
String reconciliationLanguage(SubtitleTrack track) =>
    track.languageTag.toLowerCase().split('-').first;

bool sameReconciliationTrack(SubtitleTrack a, SubtitleTrack b) {
  if (a.languageTag.toLowerCase() != b.languageTag.toLowerCase() ||
      a.offsetMs != b.offsetMs ||
      sha256.convert(a.originalBytes) != sha256.convert(b.originalBytes) ||
      a.cues.length != b.cues.length) {
    return false;
  }
  final key = reconciliationLanguage(a);
  bool projected(SubtitleTrack t) =>
      t.cues.isNotEmpty && t.cues.every((c) => c.id.endsWith('-$key'));
  if (projected(a) != projected(b)) return false;
  for (var i = 0; i < a.cues.length; i++) {
    final x = a.cues[i], y = b.cues[i];
    if (x.sequence != y.sequence ||
        x.startMs != y.startMs ||
        x.endMs != y.endMs ||
        x.text != y.text) {
      return false;
    }
  }
  return true;
}

typedef ReconciliationLearning = ({String documentId, List<int> bytes});

final class ReconciliationSidecars {
  ReconciliationSidecars(List<SubtitleTrack> tracks, this.learning)
    : tracks = List.unmodifiable(tracks);
  final List<SubtitleTrack> tracks;
  final ReconciliationLearning? learning;

  bool sameAs(ReconciliationSidecars other) {
    if (tracks.length != other.tracks.length ||
        learning?.documentId != other.learning?.documentId) {
      return false;
    }
    if (learning != null &&
        sha256.convert(learning!.bytes) !=
            sha256.convert(other.learning!.bytes)) {
      return false;
    }
    for (final a in tracks) {
      final b = other.tracks.where((b) => b.id == a.id).singleOrNull;
      if (b == null ||
          a.revision != b.revision ||
          a.selectionMode != b.selectionMode ||
          a.isSelected != b.isSelected ||
          a.sourceName != b.sourceName ||
          !sameReconciliationTrack(a, b)) {
        return false;
      }
    }
    return true;
  }
}
