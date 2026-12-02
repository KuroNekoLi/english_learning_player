import '../subtitles/domain/subtitle_timeline.dart';
import 'domain/learning_document.dart';
import 'domain/learning_source.dart';

enum LearningAvailability {
  current,
  realign,
  regenerate,
  translationChanged,
  missingSubtitle,
  invalid,
}

enum LearningItemKind { vocabulary, expression, grammar, sentenceAnalysis }

final class LearningRevision {
  const LearningRevision({
    required this.materialId,
    required this.documentId,
    required this.generationKey,
    required this.importedAtMs,
    required this.isSelected,
  });
  final String materialId, documentId, generationKey;
  final int importedAtMs;
  final bool isSelected;
}

/// Snapshot valid at the time of the repository transaction, not a live binding.
/// Consumers must reload before playing when the selected subtitle changes.
final class LearningContentSnapshot {
  const LearningContentSnapshot({
    required this.revision,
    required this.availability,
    this.payload,
    this.validated,
    this.englishOffsetMs,
    this.englishTrackId,
    this.englishTrackRevision,
    this.timeline,
  });
  final LearningRevision revision;
  final LearningAvailability availability;
  final LearningJson? payload;
  final ValidatedLearningDocument? validated;
  final int? englishOffsetMs;
  final String? englishTrackId;
  final int? englishTrackRevision;
  final SubtitleTimeline? timeline;
  bool get canLocate =>
      availability == LearningAvailability.current && validated != null;

  ({int startMs, int endMs})? playbackRange(
    LearningJson occurrence, {
    int? durationMs,
  }) {
    final doc = validated;
    if (!canLocate || doc == null || englishOffsetMs == null) return null;
    // A separately queried item may have a different Dart map instance.
    // Match all four canonical occurrence fields before resolving.
    LearningJson? member;
    for (final item in doc.items) {
      for (final raw in item['occurrences'] as List<Object?>) {
        final candidate = raw as LearningJson;
        if (candidate.length == occurrence.length &&
            candidate.entries.every((e) => occurrence[e.key] == e.value)) {
          member = candidate;
          break;
        }
      }
      if (member != null) break;
    }
    if (member == null) return null;
    final List<LearningSpan> spans = doc.resolveOccurrence(member);
    return doc.source.playbackRange(
      spans,
      offsetMs: englishOffsetMs!,
      durationMs: durationMs,
    );
  }
}

abstract interface class LearningContentRepository {
  String get ownerId;
  Future<LearningRevision> publish(String materialId, List<int> bytes);
  Future<LearningRevision> activate(String materialId, String documentId);
  Future<LearningContentSnapshot?> current(String materialId);
  Future<LearningContentSnapshot?> revision(
    String materialId,
    String documentId,
  );
  Future<List<LearningRevision>> history(String materialId);
  Future<int> pendingCount(String materialId);
  Future<List<LearningRevision>> findByGenerationKey(String generationKey);

  /// Current validated document only. A stale payload can be read via current().
  Future<List<LearningJson>> items(
    String materialId, {
    LearningItemKind? kind,
    String? cefrEstimate,
    String? cueId,
  });
}

/// Database change feed scoped by the account database. A change invalidates
/// immutable presentation caches, not a playback-frame query.
abstract interface class LearningChangeFeed {
  Stream<void> get changes;
}
