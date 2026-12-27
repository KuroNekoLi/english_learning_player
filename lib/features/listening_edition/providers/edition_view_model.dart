import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../domain/journal.dart';
import '../domain/edition.dart';
import '../data/edition_repository.dart';

export '../domain/journal.dart';

final editionRepositoryProvider = Provider<EditionRepository>(
  (_) => EditionRepository(null),
);
final editionProvider = NotifierProvider<EditionViewModel, Journal>(
  EditionViewModel.new,
);

class EditionViewModel extends Notifier<Journal> {
  static const _maxFirstListens = 50;

  @override
  Journal build() {
    final repo = ref.watch(editionRepositoryProvider);
    try {
      final data = repo.claimGuestProgress() ?? repo.read();
      final rawPace = data['paceGoal'];
      final rawMinutes = data['dailyMinutesGoal'];
      final pace = rawPace == 'easy' || rawPace == 'challenge'
          ? rawPace as String
          : 'balanced';
      final minutes = rawMinutes == 10 || rawMinutes == 15
          ? rawMinutes as int
          : 5;
      Set<String> keys(String name) =>
          (data[name] as List? ?? []).whereType<String>().toSet();
      final listens = <FirstListenRecord>[
        for (final entry in (data['firstListens'] as List? ?? const []))
          ?FirstListenRecord.fromJson(entry),
      ];
      final rawSkipped = data['skippedRevisits'];
      final skipped = <String, int>{
        if (rawSkipped is Map)
          for (final entry in rawSkipped.entries)
            if (entry.key is String && entry.value is int)
              entry.key as String: entry.value as int,
      };
      return Journal(
        saved: keys('saved'),
        done: keys('done'),
        progress: Map<String, int>.from(data['progress'] ?? {}),
        dark: data['dark'] == true,
        temporary: repo.temporary,
        learned: keys('learned'),
        reviewAfter: Map<String, int>.from(data['reviewAfter'] ?? {}),
        skippedRevisits: skipped,
        personalRecommendations: data['personalRecommendations'] == true,
        onboardingDone: data['onboardingDone'] == true,
        paceGoal: pace,
        dailyMinutesGoal: minutes,
        heardQuestions: keys('heardQuestions'),
        // Legacy self-ratings have no evidence that the clip was played.
        firstListens: List.unmodifiable(
          listens.where((r) => r.attemptKey.isNotEmpty),
        ),
      );
    } catch (_) {
      return const Journal(temporary: true);
    }
  }

  void setPersonalRecommendations(bool enabled) =>
      _set(state.copy(personalRecommendations: enabled));

  void completeOnboarding({
    required String paceGoal,
    required int dailyMinutesGoal,
  }) => _set(
    state.copy(
      onboardingDone: true,
      paceGoal: paceGoal == 'easy' || paceGoal == 'challenge'
          ? paceGoal
          : 'balanced',
      dailyMinutesGoal: dailyMinutesGoal == 10 || dailyMinutesGoal == 15
          ? dailyMinutesGoal
          : 5,
      personalRecommendations: true,
    ),
  );

  void dismissOnboarding() => _set(state.copy(onboardingDone: true));
  void reopenOnboarding() => _set(state.copy(onboardingDone: false));

  // A completed listen survives navigation, even if the learner left before answering.
  bool previouslyHeard(String key) {
    if (state.heardQuestions.contains(key)) return true;
    _set(state.copy(heardQuestions: {key, ...state.heardQuestions.take(499)}));
    return false;
  }

  void recordFirstListen(FirstListenRecord record) {
    if (record.attemptKey.isEmpty ||
        state.firstListens.any(
          (r) =>
              r.attemptKey == record.attemptKey &&
              r.contextType == record.contextType,
        )) {
      return;
    }
    final next = [
      record,
      ...state.firstListens,
    ].take(_maxFirstListens).toList(growable: false);
    _set(state.copy(firstListens: List.unmodifiable(next)));
  }

  void skipRevisitToday(String key, {DateTime? now}) {
    final t = now ?? DateTime.now();
    final nowMs = t.millisecondsSinceEpoch;
    final midnightMs = DateTime(
      t.year,
      t.month,
      t.day + 1,
    ).millisecondsSinceEpoch;
    final next = <String, int>{
      for (final entry in state.skippedRevisits.entries)
        if (entry.value > nowMs) entry.key: entry.value,
      key: midnightMs,
    };
    _set(state.copy(skippedRevisits: next));
  }

  void clearPersonalHistory() => _set(
    state.copy(
      personalRecommendations: false,
      firstListens: const [],
      heardQuestions: const {},
      skippedRevisits: const {},
    ),
  );

  void _set(Journal value) {
    state = value;
    if (!value.temporary) unawaited(_write(value));
  }

  Future<void> _write(Journal value) async {
    var saved = false;
    try {
      saved = await ref.read(editionRepositoryProvider).save(value.json());
    } catch (_) {
      saved = false;
    }
    if (ref.mounted && !saved) state = state.copy(temporary: true);
  }

  void theme() => _set(state.copy(dark: !state.dark));
  void bookmark(String key) {
    final saved = {key, ...state.saved};
    if (state.saved.contains(key)) saved.remove(key);
    _set(
      state.copy(
        saved: saved,
        reviewAfter: {...state.reviewAfter}..remove(key),
        learned: {...state.learned}..remove(key),
      ),
    );
  }

  void checkpoint(Clip clip) => _set(
    state.copy(progress: {...state.progress, clip.story.key: clip.index}),
  );
  void finish(Story story) => _set(
    state.copy(
      done: {...state.done, story.key},
      progress: {...state.progress}..remove(story.key),
    ),
  );
  void rate(Clip clip, bool understood, {DateTime? reviewDay}) =>
      _rate(clip.key, understood, reviewDay);

  void rateTerm(String key, bool understood, DateTime now) {
    if (understood && !state.saved.contains(key)) return;
    _rate(key, understood, now);
  }

  void _rate(String key, bool understood, DateTime? reviewDay) {
    final learned = {...state.learned};
    if (understood) {
      learned.add(key);
    } else {
      learned.remove(key);
    }
    final due = {...state.reviewAfter}..remove(key);
    if (understood && reviewDay != null) {
      due[key] = DateTime(
        reviewDay.year,
        reviewDay.month,
        reviewDay.day + 1,
      ).millisecondsSinceEpoch;
    }
    _set(
      state.copy(
        saved: key.startsWith('vocab/') ? {key, ...state.saved} : state.saved,
        learned: learned,
        reviewAfter: due,
      ),
    );
  }
}
