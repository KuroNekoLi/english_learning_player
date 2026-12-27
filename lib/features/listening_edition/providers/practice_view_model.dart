import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/audio/audio_engine.dart';
import '../../../core/audio/audio_engine_provider.dart';
import '../../../core/account/account_scope_providers.dart';
import '../../player/player_view_model.dart';
import '../domain/edition.dart';
import 'edition_view_model.dart';
import '../data/shared_newsroom_client.dart';

enum Exercise { listen, quiz, finished }

enum Reveal { blind, english, bilingual }

final practiceProvider = NotifierProvider<PracticeViewModel, Practice>(
  PracticeViewModel.new,
);
final playbackProvider = StreamProvider<PlaybackSnapshot>((ref) async* {
  final engine = ref.watch(audioEngineProvider);
  yield engine.snapshot;
  yield* engine.snapshots;
});

class Practice {
  const Practice({
    this.queue = const [],
    this.at = 0,
    this.reveal = Reveal.blind,
    this.exercise = Exercise.listen,
    this.continuous = false,
    this.review = false,
    this.repeat = false,
    this.speed = 1,
    this.error = false,
    this.heard = false,
    this.replayed = false,
    this.modifiedSpeed = false,
    this.wrong = const {},
    this.solved = false,
    this.understood = 0,
  });
  final List<Clip> queue;
  final int at, understood;
  final Exercise exercise;
  final Reveal reveal;
  final bool continuous, review, repeat, error, solved;
  final double speed;
  final bool heard, replayed, modifiedSpeed;
  bool completed(String clipKey) =>
      queue.isNotEmpty && current.key == clipKey && heard && !error;
  final Set<int> wrong;
  Clip get current => queue[at];
  Story get story => current.story;
  bool get last => at == queue.length - 1;
  Clip get audio =>
      exercise == Exercise.quiz ? story.clip(story.quiz.cue) : current;
  Practice copy({
    int? at,
    Exercise? exercise,
    Reveal? reveal,
    bool? continuous,
    bool? repeat,
    bool? error,
    bool? heard,
    bool? replayed,
    bool? modifiedSpeed,
    double? speed,
    Set<int>? wrong,
    bool? solved,
    int? understood,
  }) => Practice(
    queue: queue,
    at: at ?? this.at,
    exercise: exercise ?? this.exercise,
    reveal: reveal ?? this.reveal,
    continuous: continuous ?? this.continuous,
    review: review,
    repeat: repeat ?? this.repeat,
    error: error ?? this.error,
    heard: heard ?? this.heard,
    replayed: replayed ?? this.replayed,
    modifiedSpeed: modifiedSpeed ?? this.modifiedSpeed,
    speed: speed ?? this.speed,
    wrong: wrong ?? this.wrong,
    solved: solved ?? this.solved,
    understood: understood ?? this.understood,
  );
}

/// A clip is a complete local recording. The engine owns decoding, pause,
/// seek and speed. Only a completion from the active load can advance a queue.
class PracticeViewModel extends Notifier<Practice> {
  late AudioEngine _engine;
  int _generation = 0;
  String? _active;
  bool _advance = false;
  bool _atEnd = false;
  (int, int)? _range;
  bool _stoppingRange = false;
  EditionViewModel get _journal => ref.read(editionProvider.notifier);
  @override
  Practice build() {
    _engine = ref.watch(audioEngineProvider);
    ref.listen(accountScopeProvider, (before, after) {
      if (before?.ownerId != after.ownerId ||
          before?.cloudUid != after.cloudUid) {
        resetPreview();
      }
    });
    final sub = _engine.snapshots.listen(_observe);
    ref.onDispose(() {
      _generation++;
      unawaited(sub.cancel());
    });
    return const Practice();
  }

  void _observe(PlaybackSnapshot snapshot) {
    if (_active == null || snapshot.materialId != _active) return;
    if (snapshot.processingState == AudioProcessingState.error) {
      _advance = false;
      state = state.copy(error: true);
    }
    final range = _range;
    if (range != null &&
        _advance &&
        !_stoppingRange &&
        snapshot.positionMs >= range.$2) {
      _advance = false;
      _stoppingRange = true;
      _atEnd = true;
      unawaited(_guard(_engine.pause));
      return;
    }
    // A seek or play may repeat the terminal snapshot before the next ready event.
    final ended = snapshot.processingState == AudioProcessingState.completed;
    final justEnded = ended && !_atEnd;
    _atEnd = ended;
    if (!justEnded || !_advance) return;
    _advance = false;
    state = state.copy(heard: true);
    if (state.repeat) {
      replay();
    } else if (state.continuous &&
        !state.last &&
        state.exercise == Exercise.listen) {
      go(state.at + 1);
    }
  }

  void open(Story story, {int? index, bool continuous = false}) {
    state = Practice(
      queue: List.generate(story.lines.length, story.clip),
      continuous: continuous,
      speed: state.speed,
    );
    go(index ?? ref.read(editionProvider).start(story));
  }

  void review(List<Clip> clips, {double? onceAt, bool continuous = false}) {
    if (clips.isEmpty) return;
    state = Practice(
      queue: List.unmodifiable(clips),
      review: true,
      continuous: continuous,
      speed: state.speed,
      modifiedSpeed: (onceAt ?? state.speed) != 1,
    );
    go(0, onceAt: onceAt);
  }

  void go(int at, {double? onceAt}) {
    if (at < 0 || at >= state.queue.length) return;
    state = state.copy(
      at: at,
      heard: false,
      replayed: false,
      modifiedSpeed: (onceAt ?? state.speed) != 1,
      exercise: Exercise.listen,
      reveal: state.continuous ? Reveal.bilingual : Reveal.blind,
      wrong: {},
      solved: false,
    );
    if (!state.review) _journal.checkpoint(state.current);
    unawaited(_load(onceAt: onceAt));
  }

  void preview(
    Clip clip,
    int startMs,
    int endMs,
    Future<Uri> Function() source,
  ) {
    state = Practice(queue: [clip], review: true, speed: state.speed);
    unawaited(_load(window: (startMs, endMs), source: source, onceAt: 1));
  }

  Future<void> _load({
    double? onceAt,
    (int, int)? window,
    Future<Uri> Function()? source,
  }) async {
    _range = window;
    _stoppingRange = false;
    final generation = ++_generation;
    _advance = false;
    final clip = state.audio;
    final id = '${clip.key}.$generation';
    _active = id;
    _atEnd = false;
    state = state.copy(error: false);
    await _guard(() async {
      if (ref.read(playerViewModelProvider.exists) &&
          ref.read(playerViewModelProvider).material != null) {
        await ref.read(playerViewModelProvider.notifier).closeForPractice();
        if (!ref.mounted || generation != _generation) return;
      }
      final cloudId = clip.story.cloudMaterialId;
      Uri uri;
      if (source != null) {
        uri = await source();
      } else if (cloudId == null) {
        uri = clip.uri;
      } else {
        final client = ref.read(sharedNewsroomClientProvider);
        if (client != null) {
          uri = await client.clip(cloudId, clip.story.revision, clip.index);
          if (!ref.mounted ||
              !identical(ref.read(sharedNewsroomClientProvider), client)) {
            return;
          }
        } else {
          final showcase = ref.read(publicShowcaseClientProvider);
          if (showcase == null) {
            throw StateError('Shared edition session expired.');
          }
          uri = await showcase.clip(cloudId, clip.story.revision, clip.index);
          if (!ref.mounted ||
              !identical(ref.read(publicShowcaseClientProvider), showcase)) {
            return;
          }
        }
      }
      if (!ref.mounted || generation != _generation) return;
      await _engine.load(MediaSource(materialId: id, uri: uri));
      if (generation != _generation) return;
      if (window != null) {
        await _engine.seekTo(Duration(milliseconds: window.$1));
        if (generation != _generation) return;
      }
      await _engine.setSpeed(onceAt ?? state.speed);
      if (generation != _generation) return;
      _advance = true;
      await _engine.play();
    });
  }

  Future<void> _guard(Future<void> Function() action) async {
    final generation = _generation;
    try {
      await action();
    } catch (_) {
      if (generation == _generation && ref.mounted) {
        _advance = false;
        state = state.copy(error: true);
      }
    }
  }

  void replay() {
    state = state.copy(replayed: true);
    if (state.error) {
      unawaited(_load());
      return;
    }
    final generation = _generation;
    _advance = false;
    unawaited(
      _guard(() async {
        _stoppingRange = false;
        await _engine.seekTo(Duration(milliseconds: _range?.$1 ?? 0));
        if (generation != _generation) return;
        _advance = true;
        await _engine.play();
      }),
    );
  }

  void toggle() {
    if (_stoppingRange ||
        state.error ||
        _engine.snapshot.processingState == AudioProcessingState.completed) {
      replay();
      return;
    }
    if (_engine.snapshot.playing) {
      _advance = false;
      unawaited(_guard(_engine.pause));
    } else {
      _advance = true;
      unawaited(_guard(_engine.play));
    }
  }

  void seek(double fraction) {
    final duration = _engine.snapshot.durationMs;
    if (duration == null || duration <= 0 || state.error) return;
    final position = Duration(
      milliseconds: (duration * fraction).round().clamp(0, duration - 1),
    );
    final generation = _generation;
    unawaited(
      _guard(() async {
        await _engine.seekTo(position);
        if (generation != _generation) return;
        _advance = true;
        if (!_engine.snapshot.playing) await _engine.play();
      }),
    );
  }

  void speed() {
    final next = switch (state.speed) {
      1.0 => 0.8,
      0.8 => 0.65,
      0.65 => 1.2,
      _ => 1.0,
    };
    state = state.copy(speed: next, modifiedSpeed: true);
    unawaited(_guard(() => _engine.setSpeed(next)));
  }

  void loop() {
    state = state.copy(repeat: !state.repeat, continuous: false);
    if (state.repeat && !_engine.snapshot.playing) replay();
  }

  void continuous() {
    final on = !state.continuous;
    state = state.copy(
      continuous: on,
      repeat: false,
      reveal: on ? Reveal.bilingual : Reveal.blind,
    );
    if (on && !_engine.snapshot.playing) replay();
  }

  void reveal() {
    state = state.copy(
      reveal: Reveal.values[(state.reveal.index + 1) % Reveal.values.length],
    );
  }

  void next() {
    if (state.exercise != Exercise.listen || state.review) return;
    if (!state.last) {
      go(state.at + 1);
      return;
    }
    state = state.copy(
      exercise: Exercise.quiz,
      repeat: false,
      continuous: false,
    );
    unawaited(_load());
  }

  void answer(int choice) {
    if (state.exercise != Exercise.quiz || state.solved) return;
    if (choice == state.story.quiz.answer) {
      state = state.copy(solved: true);
    } else {
      state = state.copy(wrong: {...state.wrong, choice});
      replay();
    }
  }

  void rate(bool understood) {
    if (!state.review || state.exercise != Exercise.listen) return;
    _journal.rate(state.current, understood);
    if (understood) state = state.copy(understood: state.understood + 1);
    if (state.last) {
      finish();
    } else {
      go(state.at + 1);
    }
  }

  void finish() {
    if (!state.review) _journal.finish(state.story);
    close();
    state = state.copy(
      exercise: Exercise.finished,
      repeat: false,
      continuous: false,
    );
  }

  void resetPreview() {
    close();
    state = Practice(speed: state.speed);
  }

  void close() {
    final ownsSource =
        _active != null && _engine.snapshot.materialId == _active;
    _generation++;
    _range = null;
    _active = null;
    _advance = false;
    if (ownsSource) unawaited(_guard(_engine.unload));
  }
}
