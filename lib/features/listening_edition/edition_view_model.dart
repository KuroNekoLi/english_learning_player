import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'edition.dart';
import 'edition_repository.dart';

final editionRepositoryProvider = Provider<EditionRepository>(
  (_) => EditionRepository(null),
);
final editionProvider = NotifierProvider<EditionViewModel, Journal>(
  EditionViewModel.new,
);

/// Per-account listening attempt record used for opt-in comfort-pace estimation.
/// Separates unassisted normal-speed news answers from hints, slow play, replays,
/// and revisit contexts. Never sent to any shared index or content generator.
class FirstListenRecord {
  const FirstListenRecord({
    required this.materialId,
    required this.wpm,
    required this.correct,
    required this.assisted,
    required this.slowed,
    required this.replayed,
    required this.contextType,
    required this.atMs,
    this.attemptKey = '',
  });
  final String materialId;
  final int wpm;
  final bool correct, assisted, slowed, replayed;
  final String contextType; // 'news' | 'revisit_new' | 'revisit_same'
  final int atMs;
  final String attemptKey;

  bool get isValidComfortSample =>
      contextType == 'news' &&
      correct &&
      !assisted &&
      !slowed &&
      !replayed &&
      wpm >= 55 &&
      wpm <= 320 &&
      materialId.isNotEmpty;

  Map<String, dynamic> toJson() => {
    'm': materialId,
    'w': wpm,
    'c': correct,
    'a': assisted,
    's': slowed,
    'r': replayed,
    't': contextType,
    'ts': atMs,
    if (attemptKey.isNotEmpty) 'id': attemptKey,
  };

  static FirstListenRecord? fromJson(Object? raw) {
    if (raw is! Map) return null;
    final m = raw['m'],
        w = raw['w'],
        c = raw['c'],
        t = raw['t'],
        ts = raw['ts'];
    if (m is! String ||
        m.isEmpty ||
        w is! int ||
        c is! bool ||
        t is! String ||
        ts is! int) {
      return null;
    }
    if (t != 'news' && t != 'revisit_new' && t != 'revisit_same') return null;
    return FirstListenRecord(
      materialId: m,
      wpm: w,
      correct: c,
      assisted: raw['a'] == true,
      slowed: raw['s'] == true,
      replayed: raw['r'] == true,
      contextType: t,
      atMs: ts,
      attemptKey: raw['id'] is String ? raw['id'] : '',
    );
  }
}

class Journal {
  const Journal({
    this.saved = const {},
    this.done = const {},
    this.progress = const {},
    this.dark = false,
    this.temporary = false,
    this.learned = const {},
    this.reviewAfter = const {},
    this.skippedRevisits = const {},
    this.personalRecommendations = false,
    this.firstListens = const [],
    this.heardQuestions = const {},
    this.onboardingDone = false,
    this.paceGoal = 'balanced',
    this.dailyMinutesGoal = 5,
  });
  final Set<String> saved, done, learned;
  final Map<String, int> progress, reviewAfter, skippedRevisits;
  final bool personalRecommendations, onboardingDone;
  final String paceGoal;
  final int dailyMinutesGoal;
  final List<FirstListenRecord> firstListens;
  final Set<String> heardQuestions;
  bool due(String key, DateTime now) =>
      !learned.contains(key) ||
      (reviewAfter[key] ?? 9007199254740991) <= now.millisecondsSinceEpoch;
  bool isRevisitSkipped(String key, DateTime now) =>
      (skippedRevisits[key] ?? 0) > now.millisecondsSinceEpoch;
  final bool dark, temporary;
  List<Clip> get sentences => [
    for (final key in saved)
      for (final clip in allClips)
        if (clip.key == key) clip,
  ];
  List<Clip> get pending =>
      sentences.where((clip) => !learned.contains(clip.key)).toList();
  int start(Story story) =>
      (progress[story.key] ?? 0).clamp(0, story.lines.length - 1);
  Journal copy({
    Set<String>? saved,
    Set<String>? done,
    Set<String>? learned,
    Map<String, int>? progress,
    Map<String, int>? reviewAfter,
    Map<String, int>? skippedRevisits,
    bool? dark,
    bool? temporary,
    bool? personalRecommendations,
    List<FirstListenRecord>? firstListens,
    Set<String>? heardQuestions,
    bool? onboardingDone,
    String? paceGoal,
    int? dailyMinutesGoal,
  }) => Journal(
    saved: saved ?? this.saved,
    done: done ?? this.done,
    learned: learned ?? this.learned,
    progress: progress ?? this.progress,
    reviewAfter: reviewAfter ?? this.reviewAfter,
    skippedRevisits: skippedRevisits ?? this.skippedRevisits,
    dark: dark ?? this.dark,
    temporary: temporary ?? this.temporary,
    personalRecommendations:
        personalRecommendations ?? this.personalRecommendations,
    firstListens: firstListens ?? this.firstListens,
    heardQuestions: heardQuestions ?? this.heardQuestions,
    onboardingDone: onboardingDone ?? this.onboardingDone,
    paceGoal: paceGoal ?? this.paceGoal,
    dailyMinutesGoal: dailyMinutesGoal ?? this.dailyMinutesGoal,
  );
  Map<String, dynamic> json() => {
    'saved': saved.toList(),
    'done': done.toList(),
    'progress': progress,
    'reviewAfter': reviewAfter,
    'skippedRevisits': skippedRevisits,
    'dark': dark,
    'learned': learned.toList(),
    'personalRecommendations': personalRecommendations,
    'heardQuestions': heardQuestions.toList(),
    'firstListens': firstListens.map((r) => r.toJson()).toList(),
    'onboardingDone': onboardingDone,
    'paceGoal': paceGoal,
    'dailyMinutesGoal': dailyMinutesGoal,
  };
}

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
