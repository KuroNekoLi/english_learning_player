import 'dart:async';

import '../../../core/audio/audio_engine.dart';
import '../../subtitles/domain/subtitle_time.dart';
import '../../subtitles/domain/subtitle_timeline.dart';
import '../../subtitles/domain/subtitle_models.dart';
import '../../subtitles/domain/subtitle_synchronizer.dart';

enum LearningMode { normal, intensive }

enum CuePlaybackMode { continuous, pauseAfterCue, repeatCue }

enum IntensivePhase { blindListening, englishShown, bilingualShown }

enum SubtitleVisibility { bilingual, englishOnly, chineseOnly, hidden }

final class LearningSessionState {
  LearningSessionState({
    required this.mode,
    required this.phase,
    this.playbackMode = CuePlaybackMode.continuous,
    required this.subtitleVisibility,
    required this.currentCue,
    required List<SubtitleCue> translationCues,
  }) : translationCues = List.unmodifiable(translationCues);

  final LearningMode mode;
  final CuePlaybackMode playbackMode;
  final IntensivePhase phase;
  final SubtitleVisibility subtitleVisibility;
  final SubtitleCue? currentCue;
  final List<SubtitleCue> translationCues;

  bool get hasTranslation => translationCues.isNotEmpty;

  /// Presentation layer can render this when bilingual reveal has no match.
  String? get translationPlaceholder =>
      currentCue == null || hasTranslation ? null : '未提供翻譯';
}

/// Coordinates cue-aware study actions while keeping playback behind AudioEngine.
final class LearningSession {
  LearningSession({
    required this._audioEngine,
    required SubtitleTrack englishTrack,
    SubtitleTrack? chineseTrack,
    SubtitleTimeline? timeline,
    this.normalVisibility = SubtitleVisibility.bilingual,
  }) : _englishTrack = englishTrack,
       _englishSynchronizer = SubtitleSynchronizer(
         cues: englishTrack.cues,
         offsetMs: englishTrack.offsetMs,
       ) {
    if (chineseTrack != null &&
        (chineseTrack.materialId != englishTrack.materialId ||
            chineseTrack.ownerId != englishTrack.ownerId)) {
      throw ArgumentError('Subtitle tracks must belong to the same material.');
    }
    if (!englishTrack.languageTag.toLowerCase().startsWith('en') ||
        chineseTrack != null &&
            !chineseTrack.languageTag.toLowerCase().startsWith('zh')) {
      throw ArgumentError(
        'Expected an English track and an optional Chinese track.',
      );
    }
    _cuesById = {for (final cue in englishTrack.cues) cue.id: cue};
    _sortedCues = englishTrack.cues.toList()
      ..sort((a, b) {
        final byTime = _audioStart(a).compareTo(_audioStart(b));
        return byTime != 0 ? byTime : a.id.compareTo(b.id);
      });
    _timeline = timeline ?? SubtitleTimeline(englishTrack, chineseTrack);
    _state = _createState(_audioEngine.snapshot);
    _audioSubscription = _audioEngine.snapshots.listen(_onPlaybackSnapshot);
  }

  final AudioEngine _audioEngine;
  final SubtitleTrack _englishTrack;
  final SubtitleSynchronizer _englishSynchronizer;
  final StreamController<LearningSessionState> _events =
      StreamController<LearningSessionState>.broadcast(sync: true);

  late final Map<String, SubtitleCue> _cuesById;
  late final List<SubtitleCue> _sortedCues;
  late final SubtitleTimeline _timeline;
  late final StreamSubscription<PlaybackSnapshot> _audioSubscription;
  late LearningSessionState _state;
  LearningMode _mode = LearningMode.normal;
  IntensivePhase _phase = IntensivePhase.blindListening;
  SubtitleCue? _currentCue;
  int? _oneShotCueEndMs;
  bool _sessionLoopEnabled = false;
  bool _pauseAfterCue = false;
  bool _disposed = false;
  bool _previewSuspended = false;

  SubtitleVisibility normalVisibility;

  LearningSessionState get state => _state;

  Stream<LearningSessionState> get states => Stream.multi((controller) {
    controller.add(_state);
    final subscription = _events.stream.listen(
      controller.add,
      onError: controller.addError,
      onDone: controller.close,
    );
    controller.onCancel = subscription.cancel;
  });

  void enterIntensive() {
    _ensureUsable();
    _mode = LearningMode.intensive;
    _phase = IntensivePhase.blindListening;
    _publish();
  }

  void setNormalVisibility(SubtitleVisibility visibility) {
    _ensureUsable();
    normalVisibility = visibility;
    if (_mode == LearningMode.normal) _publish();
  }

  Future<void> exitIntensive() async {
    _ensureUsable();
    if (_sessionLoopEnabled) {
      await _audioEngine.setSentenceLoop(null);
      _sessionLoopEnabled = false;
    }
    _mode = LearningMode.normal;
    _publish();
  }

  void revealEnglish() {
    _ensureUsable();
    if (_mode != LearningMode.intensive ||
        _phase != IntensivePhase.blindListening) {
      return;
    }
    _phase = IntensivePhase.englishShown;
    _publish();
  }

  void revealChinese() {
    _ensureUsable();
    if (_mode != LearningMode.intensive ||
        _phase != IntensivePhase.englishShown) {
      return;
    }
    // Reveal remains available without a translation so the view can show its
    // explicit "未提供翻譯" state instead of trapping the learner.
    _phase = IntensivePhase.bilingualShown;
    _publish();
  }

  void resetCue() {
    _ensureUsable();
    if (_mode != LearningMode.intensive) return;
    _phase = IntensivePhase.blindListening;
    _publish();
  }

  /// Replays the active cue from its offset-adjusted start without changing
  /// the current reveal phase.
  Future<bool> replay({bool preserveLoop = false}) async {
    _ensureUsable();
    if (!_isActiveMaterial) return false;
    final cue = _currentCue;
    if (cue == null) return false;
    final range = _audioRangeFor(cue);
    if (range == null) return false;
    if (preserveLoop && _sessionLoopEnabled) {
      await _audioEngine.seekTo(Duration(milliseconds: range.startMs));
      await _audioEngine.play();
      _refreshFromPlayback();
      return true;
    }
    _oneShotCueEndMs = null;
    if (_audioEngine.snapshot.currentLoop != null) {
      await _audioEngine.setSentenceLoop(null);
      _sessionLoopEnabled = false;
    }
    await _audioEngine.seekTo(Duration(milliseconds: range.startMs));
    _oneShotCueEndMs = range.endMs;
    await _audioEngine.play();
    _refreshFromPlayback();
    return true;
  }

  /// Enables or clears the active cue loop. Enabling starts replay at cue start.
  Future<bool> setCueLoopEnabled(bool enabled) async {
    _ensureUsable();
    if (!_isActiveMaterial) return false;
    final cue = _currentCue;
    if (cue == null) return false;
    _oneShotCueEndMs = null;
    if (!enabled) {
      await _audioEngine.setSentenceLoop(null);
      _sessionLoopEnabled = false;
      _refreshFromPlayback();
      return true;
    }

    final range = _audioRangeFor(cue);
    if (range == null) return false;
    await _audioEngine.setSentenceLoop(range);
    _sessionLoopEnabled = true;
    await _audioEngine.seekTo(Duration(milliseconds: range.startMs));
    await _audioEngine.play();
    _refreshFromPlayback();
    return true;
  }

  /// Advances in audio-time order, clears the old loop and masks the new cue.
  Future<bool> nextCue({bool continuous = false, bool loop = false}) async {
    _ensureUsable();
    if (!_isActiveMaterial) return false;
    if (_sortedCues.isEmpty) return false;

    final positionMs = _audioEngine.snapshot.positionMs;
    final current = _currentCue;
    final currentIndex = current == null
        ? -1
        : _sortedCues.indexWhere((cue) => cue.id == current.id);
    final next = currentIndex >= 0
        ? (currentIndex + 1 < _sortedCues.length
              ? _sortedCues[currentIndex + 1]
              : null)
        : _sortedCues.cast<SubtitleCue?>().firstWhere(
            (cue) => _audioStart(cue!) >= positionMs,
            orElse: () => null,
          );
    if (next == null) return false;

    return playCue(next.id, continuous: continuous, loop: loop);
  }

  /// Plays the previous English cue in audio-time order.
  Future<bool> previousCue({bool continuous = false, bool loop = false}) async {
    _ensureUsable();
    if (!_isActiveMaterial || _sortedCues.isEmpty) return false;
    final currentIndex = _currentCue == null
        ? _sortedCues.indexWhere(
            (cue) => _audioStart(cue) >= _audioEngine.snapshot.positionMs,
          )
        : _sortedCues.indexWhere((cue) => cue.id == _currentCue!.id);
    final previousIndex = currentIndex < 0
        ? _sortedCues.length - 1
        : currentIndex - 1;
    if (previousIndex < 0 || previousIndex >= _sortedCues.length) return false;
    return playCue(
      _sortedCues[previousIndex].id,
      continuous: continuous,
      loop: loop,
    );
  }

  /// Plays a selected English cue. Selecting another cue returns intensive
  /// mode to blind listening; selecting the active cue preserves its reveal.
  Future<bool> playCue(
    String cueId, {
    bool continuous = false,
    bool loop = false,
  }) async {
    _ensureUsable();
    if (!_isActiveMaterial) return false;
    final cue = _cuesById[cueId];
    if (cue == null) return false;
    final range = _audioRangeFor(cue);
    if (range == null) return false;

    final isSameCue = _currentCue?.id == cue.id;
    _oneShotCueEndMs = null;
    if (_audioEngine.snapshot.currentLoop != null) {
      await _audioEngine.setSentenceLoop(null);
      _sessionLoopEnabled = false;
    }
    await _audioEngine.seekTo(Duration(milliseconds: range.startMs));
    if (loop) {
      await _audioEngine.setSentenceLoop(range);
      _sessionLoopEnabled = true;
    } else if (!continuous || _pauseAfterCue) {
      _oneShotCueEndMs = range.endMs;
    }
    await _audioEngine.play();
    if (_mode == LearningMode.intensive && !isSameCue) {
      _phase = IntensivePhase.blindListening;
    }
    _refreshFromPlayback();
    return true;
  }

  Future<void> dispose() async {
    if (_disposed) return;
    _disposed = true;
    await _audioSubscription.cancel();
    await _events.close();
  }

  LearningSessionState _createState(PlaybackSnapshot snapshot) {
    _currentCue = snapshot.materialId != _englishTrack.materialId
        ? null
        : _englishSynchronizer.at(
            snapshot.positionMs,
            previousCueId: _currentCue?.id,
          );
    return LearningSessionState(
      mode: _mode,
      phase: _phase,
      playbackMode: _sessionLoopEnabled
          ? CuePlaybackMode.repeatCue
          : _pauseAfterCue
          ? CuePlaybackMode.pauseAfterCue
          : CuePlaybackMode.continuous,
      subtitleVisibility: _effectiveVisibility(),
      currentCue: _currentCue,
      translationCues: _currentCue == null
          ? const []
          : _timeline.translationsFor(_currentCue!.id),
    );
  }

  SubtitleVisibility _effectiveVisibility() {
    if (_mode == LearningMode.normal) return normalVisibility;
    return switch (_phase) {
      IntensivePhase.blindListening => SubtitleVisibility.hidden,
      IntensivePhase.englishShown => SubtitleVisibility.englishOnly,
      IntensivePhase.bilingualShown => SubtitleVisibility.bilingual,
    };
  }

  int _audioStart(SubtitleCue cue) =>
      subtitleToAudioMs(cue.startMs, _englishTrack.offsetMs);

  bool get _isActiveMaterial =>
      _audioEngine.snapshot.materialId == _englishTrack.materialId;

  Future<void> setPlaybackMode(CuePlaybackMode mode) async {
    _ensureUsable();
    _pauseAfterCue = mode == CuePlaybackMode.pauseAfterCue;
    _oneShotCueEndMs = null;
    if (mode == CuePlaybackMode.repeatCue) {
      await setCueLoopEnabled(true);
    } else if (_sessionLoopEnabled ||
        _audioEngine.snapshot.currentLoop != null) {
      await setCueLoopEnabled(false);
    }
    if (_pauseAfterCue && _currentCue != null) {
      _oneShotCueEndMs = _audioRangeFor(_currentCue!)?.endMs;
    }
    _publish();
  }

  /// Disables the card's one-sentence stop when the user seeks freely.
  void cancelOneShotPlayback() {
    _oneShotCueEndMs = null;
  }

  TimeRange? _audioRangeFor(SubtitleCue cue) {
    final startMs = _audioStart(cue);
    final endMs = subtitleToAudioMs(cue.endMs, _englishTrack.offsetMs);
    final durationMs = _audioEngine.snapshot.durationMs;
    final boundedStart = startMs < 0 ? 0 : startMs;
    final boundedEnd = durationMs != null && endMs > durationMs
        ? durationMs
        : endMs;
    if (boundedEnd <= boundedStart) return null;
    return TimeRange(boundedStart, boundedEnd);
  }

  /// A temporary in-place clip must not move the normal cue/one-shot state.
  void setPreviewSuspended(bool value) {
    if (_disposed) return;
    _previewSuspended = value;
    if (!value) _refreshFromPlayback();
  }

  void _onPlaybackSnapshot(PlaybackSnapshot snapshot) {
    if (_disposed || _previewSuspended) return;
    if (snapshot.materialId != _englishTrack.materialId) {
      _sessionLoopEnabled = false;
      _oneShotCueEndMs = null;
    }
    if (_pauseAfterCue &&
        _oneShotCueEndMs == null &&
        snapshot.playing &&
        snapshot.materialId == _englishTrack.materialId) {
      final cue = _englishSynchronizer.at(snapshot.positionMs);
      if (cue != null) _oneShotCueEndMs = _audioRangeFor(cue)?.endMs;
    }
    final oneShotEndMs = _oneShotCueEndMs;
    if (snapshot.playing &&
        oneShotEndMs != null &&
        snapshot.positionMs >= oneShotEndMs) {
      _oneShotCueEndMs = null;
      unawaited(_audioEngine.pause().catchError((Object _) {}));
    }
    _state = _createState(snapshot);
    _events.add(_state);
  }

  void _refreshFromPlayback() {
    _state = _createState(_audioEngine.snapshot);
    _events.add(_state);
  }

  void _publish() {
    if (_disposed) return;
    _state = _createState(_audioEngine.snapshot);
    _events.add(_state);
  }

  void _ensureUsable() {
    if (_disposed) throw StateError('LearningSession has been disposed.');
  }
}
