import 'learning_notes.dart';

/// Self-selected target, never a proficiency test or inference.
enum LearnerCefr { a1, a2, b1, b2, c1, c2 }

enum StudyStatus { unseen, learning, review, mastered }

enum StudyFilter { all, saved, unseen, learning, review, mastered }

extension StudyStatusLabel on StudyStatus {
  String get label => switch (this) {
    StudyStatus.unseen => '未學習',
    StudyStatus.learning => '學習中',
    StudyStatus.review => '待複習',
    StudyStatus.mastered => '已掌握',
  };
}

final class LearnerProfile {
  const LearnerProfile({this.level, this.recommended = false});
  final LearnerCefr? level;
  final bool recommended;
}

final class PersonalLearningEntry {
  const PersonalLearningEntry({
    required this.itemId,
    required this.category,
    required this.title,
    required this.meaning,
    required this.status,
    required this.saved,
    required this.updatedAtMs,
  });
  final String itemId, title, meaning;
  final LearningNotesCategory category;
  final StudyStatus status;
  final bool saved;
  final int updatedAtMs;
}

final class PersonalLearningSnapshot {
  const PersonalLearningSnapshot({
    this.profile = const LearnerProfile(),
    this.entries = const {},
    this.canEdit = true,
  });
  final LearnerProfile profile;
  final Map<String, PersonalLearningEntry> entries;
  final bool canEdit;

  StudyStatus statusOf(String id) => entries[id]?.status ?? StudyStatus.unseen;
  bool saved(String id) => entries[id]?.saved ?? false;

  List<PersonalLearningEntry> unlocated(Iterable<LearningNote> current) {
    final ids = current.map((n) => n.id).toSet();
    return entries.values.where((e) => !ids.contains(e.itemId)).toList()
      ..sort((a, b) => a.itemId.compareTo(b.itemId));
  }

  bool matches(LearningNote note, StudyFilter filter) => switch (filter) {
    StudyFilter.all => true,
    StudyFilter.saved => saved(note.id),
    StudyFilter.unseen => statusOf(note.id) == StudyStatus.unseen,
    StudyFilter.learning => statusOf(note.id) == StudyStatus.learning,
    StudyFilter.review => statusOf(note.id) == StudyStatus.review,
    StudyFilter.mastered => statusOf(note.id) == StudyStatus.mastered,
  };

  /// Review first, mastered last. Then target level, one step harder, one
  /// step easier, and other distances; unknown last within each status tier.
  /// Source order is the stable tie breaker. No item is hidden by ranking.
  List<LearningNote> order(Iterable<LearningNote> notes) {
    final original = notes.toList();
    if (!profile.recommended) return List.unmodifiable(original);
    int tier(LearningNote n) => switch (statusOf(n.id)) {
      StudyStatus.review => 0,
      StudyStatus.learning => 1,
      StudyStatus.unseen => 1,
      StudyStatus.mastered => 2,
    };
    int distance(LearningNote n) {
      final target = profile.level;
      if (target == null) return 0;
      final level = LearnerCefr.values
          .where((l) => l.name.toUpperCase() == n.cefr)
          .firstOrNull;
      if (level == null) return 99;
      final d = level.index - target.index;
      return d == 0 ? 0 : d.abs() * 2 - (d > 0 ? 1 : 0);
    }

    final indexed = original.indexed.toList()
      ..sort((a, b) {
        final status = tier(a.$2).compareTo(tier(b.$2));
        if (status != 0) return status;
        final level = distance(a.$2).compareTo(distance(b.$2));
        return level != 0 ? level : a.$1.compareTo(b.$1);
      });
    return List.unmodifiable(indexed.map((e) => e.$2));
  }
}
