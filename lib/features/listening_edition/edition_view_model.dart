import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'edition.dart';
import 'edition_repository.dart';

final editionRepositoryProvider = Provider<EditionRepository>(
  (_) => throw StateError('Missing edition storage'),
);
final editionProvider = NotifierProvider<EditionViewModel, Journal>(
  EditionViewModel.new,
);

class Journal {
  const Journal({
    this.saved = const {},
    this.done = const {},
    this.progress = const {},
    this.dark = false,
    this.temporary = false,
    this.learned = const {},
    this.reviewAfter = const {},
  });
  final Set<String> saved, done, learned;
  final Map<String, int> progress, reviewAfter;
  bool due(String key, DateTime now) =>
      !learned.contains(key) ||
      (reviewAfter[key] ?? 9007199254740991) <= now.millisecondsSinceEpoch;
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
    bool? dark,
    bool? temporary,
  }) => Journal(
    saved: saved ?? this.saved,
    done: done ?? this.done,
    learned: learned ?? this.learned,
    progress: progress ?? this.progress,
    reviewAfter: reviewAfter ?? this.reviewAfter,
    dark: dark ?? this.dark,
    temporary: temporary ?? this.temporary,
  );
  Map<String, dynamic> json() => {
    'saved': saved.toList(),
    'done': done.toList(),
    'progress': progress,
    'reviewAfter': reviewAfter,
    'dark': dark,
    'learned': learned.toList(),
  };
}

class EditionViewModel extends Notifier<Journal> {
  @override
  Journal build() {
    final repo = ref.watch(editionRepositoryProvider);
    try {
      final data = repo.read();
      Set<String> keys(String name) =>
          (data[name] as List? ?? []).whereType<String>().toSet();
      return Journal(
        saved: keys('saved'),
        done: keys('done'),
        progress: Map<String, int>.from(data['progress'] ?? {}),
        dark: data['dark'] == true,
        temporary: repo.temporary,
        learned: keys('learned'),
        reviewAfter: Map<String, int>.from(data['reviewAfter'] ?? {}),
      );
    } catch (_) {
      return const Journal(temporary: true);
    }
  }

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
  void rate(Clip clip, bool understood, {DateTime? reviewDay}) {
    final learned = {...state.learned};
    if (understood) {
      learned.add(clip.key);
    } else {
      learned.remove(clip.key);
    }
    final due = {...state.reviewAfter}..remove(clip.key);
    if (understood && reviewDay != null) {
      due[clip.key] = DateTime(
        reviewDay.year,
        reviewDay.month,
        reviewDay.day + 1,
      ).millisecondsSinceEpoch;
    }
    _set(state.copy(learned: learned, reviewAfter: due));
  }
}
