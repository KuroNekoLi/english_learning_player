import 'dart:async';

import '../../../core/audio/audio_engine.dart';
import '../../../core/audio/speech_playback.dart';
import '../../../core/db/account_scope.dart';
import '../../library/material_repository.dart';
import '../../player/player_view_model.dart';
import '../../player/services/material_playback_loader.dart';
import '../domain/original_word_context.dart';

final class OriginalContextAvailability {
  const OriginalContextAvailability(this.canPlay, this.message);

  final bool canPlay;
  final String message;
}

/// Plays a saved subtitle range through the app's shared audio gateway.
final class OriginalContextPlayback {
  OriginalContextPlayback(
    this._audio,
    this._materials,
    this._loader,
    this._scope,
    this._speech,
    this._suspendPlayer,
    this._resumePlayer,
  );

  final AudioEngine _audio;
  final MaterialRepository _materials;
  final MaterialPlaybackLoader _loader;
  final AccountScope _scope;
  final SpeechPlayback _speech;
  final Future<PlayerPreviewResume?> Function() _suspendPlayer;
  final Future<void> Function(PlayerPreviewResume?) _resumePlayer;
  final Object _speechOwner = Object();
  int _generation = 0;
  StreamSubscription<PlaybackSnapshot>? _subscription;
  Completer<void>? _playing;
  Completer<void>? _activeDone;
  String? _activeMaterialId;
  bool _disposed = false;

  Future<OriginalContextAvailability> availability(
    OriginalWordContext context,
  ) async {
    if (!context.isPlayableRange) {
      return const OriginalContextAvailability(false, '目前無法播放原音');
    }
    try {
      final matches = await _materials.listMaterials();
      final material = _findMaterial(matches, context.materialId);
      if (material == null) {
        return const OriginalContextAvailability(false, '目前無法播放原音');
      }
      if (material.ownerId != _scope.ownerId) {
        return const OriginalContextAvailability(false, '目前無法播放原音');
      }
      if (await _materials.audioAssetForMaterial(material.id) == null) {
        if (material.status == MaterialStatus.cloudReady ||
            material.status == MaterialStatus.uploading) {
          return const OriginalContextAvailability(false, '此裝置尚未下載');
        }
        return const OriginalContextAvailability(false, '目前無法播放原音');
      }
      return const OriginalContextAvailability(true, '');
    } catch (_) {
      return const OriginalContextAvailability(false, '目前無法播放原音');
    }
  }

  Object? _requestOwner;

  Future<bool> play(
    OriginalWordContext context, {
    Object? owner,
    void Function()? onStarted,
  }) => _playRange(
    context.startMs,
    context.endMs,
    owner: owner ?? Object(),
    sourceLoader: () async {
      if (!(await availability(context)).canPlay) return null;
      final material = _findMaterial(
        await _materials.listMaterials(),
        context.materialId,
      );
      if (material == null || material.ownerId != _scope.ownerId) return null;
      final source = (await _loader.load(material)).source;
      if (source.materialId != context.materialId) {
        await source.release?.call();
        return null;
      }
      return source;
    },
    onStarted: onStarted,
  );

  /// Only accepts an already-authorized scoped media source from the
  /// vocabulary transport. No legacy material lookup by a bare ID.
  Future<bool> playVerified({
    required Object owner,
    required int startMs,
    required int endMs,
    required Future<MediaSource> Function() sourceLoader,
    required bool Function() accessCurrent,
    void Function()? onStarted,
  }) => _playRange(
    startMs,
    endMs,
    owner: owner,
    sourceLoader: sourceLoader,
    accessCurrent: accessCurrent,
    unloadWhenFinished: true,
    onStarted: onStarted,
  );

  Future<bool> _playRange(
    int startMs,
    int endMs, {
    required Object owner,
    required Future<MediaSource?> Function() sourceLoader,
    bool Function()? accessCurrent,
    bool unloadWhenFinished = false,
    void Function()? onStarted,
  }) async {
    if (_disposed || startMs < 0 || endMs <= startMs) return false;
    final generation = ++_generation;
    _requestOwner = owner;
    bool current() => _current(generation) && (accessCurrent?.call() ?? true);
    await _stopActive();
    if (!current()) return false;
    PlayerPreviewResume? resume;
    MediaSource? source;
    var sourceLoaded = false;
    final done = Completer<void>();
    _activeDone = done;
    Timer? deadline;
    try {
      source = await sourceLoader();
      if (source == null || !current()) return false;
      await _speech.stop(_speechOwner);
      resume = await _suspendPlayer();
      if (!current()) return false;
      await _audio.setSentenceLoop(null);
      await _audio.load(source);
      sourceLoaded = true;
      if (!current()) return false;
      final duration = _audio.snapshot.durationMs;
      final start = startMs.clamp(0, duration ?? endMs);
      final end = endMs.clamp(0, duration ?? endMs);
      if (end <= start) return false;
      await _audio.seekTo(Duration(milliseconds: start));
      if (!current()) return false;
      final sourceId = source.materialId;
      _activeMaterialId = sourceId;
      _playing = Completer<void>();
      final completion = _playing!;
      var finished = false;
      _subscription = _audio.snapshots.listen((snapshot) {
        if (!_current(generation)) return;
        if (snapshot.materialId != sourceId) {
          if (!completion.isCompleted) completion.complete();
          return;
        }
        if (!current() ||
            snapshot.positionMs >= end ||
            snapshot.processingState == AudioProcessingState.completed ||
            snapshot.processingState == AudioProcessingState.error) {
          finished =
              current() &&
              snapshot.processingState != AudioProcessingState.error &&
              (snapshot.positionMs >= end ||
                  snapshot.processingState == AudioProcessingState.completed);
          unawaited(_audio.pause().catchError((Object _) {}));
          if (!completion.isCompleted) completion.complete();
        }
      });
      if (unloadWhenFinished) {
        deadline = Timer(const Duration(minutes: 2), () {
          if (_audio.snapshot.materialId == sourceId) {
            unawaited(_audio.pause().catchError((Object _) {}));
          }
          if (!completion.isCompleted) completion.complete();
        });
      }
      await _audio.play();
      if (current()) onStarted?.call();
      await completion.future;
      return current() && finished;
    } catch (_) {
      return false;
    } finally {
      deadline?.cancel();
      try {
        await _subscription?.cancel();
        _subscription = null;
        _playing = null;
        _activeMaterialId = null;
        if (source != null && !sourceLoaded) await source.release?.call();
        final sourceStillOwned =
            !sourceLoaded || _audio.snapshot.materialId == source?.materialId;
        if (unloadWhenFinished && sourceLoaded && sourceStillOwned) {
          await _audio.unload().catchError((Object _) {});
        }
        if (!_disposed &&
            sourceStillOwned &&
            (sourceLoaded || resume != null)) {
          await _resumePlayer(resume);
        }
      } finally {
        if (!done.isCompleted) done.complete();
        if (identical(_activeDone, done)) _activeDone = null;
        if (_current(generation)) _requestOwner = null;
      }
    }
  }

  Future<void> stopIfOwned(Object owner) async {
    if (identical(_requestOwner, owner)) await stop();
  }

  Future<void> stop() async {
    _generation++;
    _requestOwner = null;
    await _stopActive();
  }

  Future<void> _stopActive() async {
    final materialId = _activeMaterialId;
    final completion = _playing;
    final activeDone = _activeDone;
    if (materialId != null && _audio.snapshot.materialId == materialId) {
      await _audio.pause().catchError((Object _) {});
    }
    if (completion != null && !completion.isCompleted) completion.complete();
    if (activeDone != null) await activeDone.future;
  }

  Future<void> dispose() async {
    _disposed = true;
    await stop();
    await _speech.stop(_speechOwner);
  }

  bool _current(int generation) => !_disposed && generation == _generation;

  LearningMaterial? _findMaterial(List<LearningMaterial> materials, String id) {
    for (final material in materials) {
      if (material.id == id) return material;
    }
    return null;
  }
}
