import 'edition.dart';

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
