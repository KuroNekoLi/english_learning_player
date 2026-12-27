import 'dart:async';

import 'package:flutter/foundation.dart' show kDebugMode;

import '../../../core/audio/audio_engine.dart';
import '../../../core/audio/player_preview_session_port.dart';
import '../../../core/diagnostics/playback_diagnostics.dart';
import '../../../core/sync/progress_policy.dart';
import '../../learning/domain/learning_session.dart';
import '../../library/domain/material_repository.dart';
import '../../progress/domain/progress_repository.dart';
import '../../subtitles/domain/subtitle_models.dart';
import '../player_view_state.dart';
import 'learning_clip_playback.dart';
import 'material_playback_loader.dart';
import 'player_session_resources.dart';

final class PlayerPreviewResume implements PlayerSuspensionHandle {
  const PlayerPreviewResume({
    required this.material,
    required this.positionMs,
    required this.generation,
  });

  final LearningMaterial material;
  final int positionMs;
  final int generation;
}

/// Owns temporary playback interruptions: contextual study pauses,
/// inline learning clip playback, and original-context engine suspension.
final class PlayerInterruptionCoordinator {
  PlayerInterruptionCoordinator({
    required this.audioEngine,
    required this.learningClip,
    required this.resources,
    required this.readState,
    required this.writeState,
    required this.isCurrent,
    required this.openGeneration,
    required this.isClosingAccount,
    required this.stopSpeech,
    required this.runAudioCommand,
  });

  final AudioEngine audioEngine;
  final LearningClipPlayback learningClip;
  final PlayerSessionResources resources;
  final PlayerViewState Function() readState;
  final void Function(PlayerViewState) writeState;
  final bool Function(int generation) isCurrent;
  final int Function() openGeneration;
  final bool Function() isClosingAccount;
  final Future<void> Function() stopSpeech;
  final Future<void> Function(
    Future<void> Function() command, {
    bool persistProgress,
    String progressReason,
    bool preserveContextualPause,
  })
  runAudioCommand;

  Object? _contextualPause;
  bool _contextualWasPlaying = false;
  bool _contextualPauseReady = false;

  bool get contextualPauseReady => _contextualPauseReady;

  Future<Object?> beginContextualPause() async {
    final state = readState();
    if (_contextualPause != null ||
        learningClip.active ||
        !state.isReady ||
        state.playback == null ||
        isClosingAccount()) {
      return null;
    }
    final token = _contextualPause = Object();
    final generation = openGeneration();
    _contextualWasPlaying = audioEngine.snapshot.playing;
    if (_contextualWasPlaying) {
      await runAudioCommand(
        audioEngine.pause,
        persistProgress: true,
        progressReason: 'seek',
        preserveContextualPause: true,
      );
    }
    if (!isCurrent(generation) ||
        _contextualPause != token ||
        audioEngine.snapshot.playing ||
        readState().errorMessage != null) {
      if (_contextualPause == token) cancelContextualPause();
      return null;
    }
    _contextualPauseReady = true;
    return token;
  }

  void cancelContextualPause() {
    _contextualPause = null;
    _contextualWasPlaying = false;
    _contextualPauseReady = false;
  }

  Future<void> endContextualPause(
    Object token, {
    required bool Function() authorized,
  }) async {
    if (_contextualPause != token) return;
    final generation = openGeneration();
    try {
      await learningClip.stop(resumePlaying: false);
      if (!isCurrent(generation) || _contextualPause != token) return;
      await stopSpeech();
      if (!isCurrent(generation) ||
          _contextualPause != token ||
          !authorized()) {
        return;
      }
      if (_contextualWasPlaying &&
          !audioEngine.snapshot.playing &&
          audioEngine.snapshot.processingState !=
              AudioProcessingState.completed &&
          audioEngine.snapshot.processingState != AudioProcessingState.error) {
        await runAudioCommand(() async {
          if (_contextualPause == token &&
              isCurrent(generation) &&
              authorized()) {
            await audioEngine.play();
          }
        }, preserveContextualPause: true);
      }
    } finally {
      if (_contextualPause == token) cancelContextualPause();
    }
  }

  Future<void> stopLearningClip({bool resumePlaying = true}) =>
      learningClip.stop(resumePlaying: resumePlaying);

  Future<bool> playLearningClip(
    String materialId,
    String key,
    TimeRange range, {
    required bool Function() authorized,
    PlaybackTrace? diagnostics,
  }) async {
    final state = readState();
    final session = resources.learning;
    if (learningClip.active ||
        isClosingAccount() ||
        !state.isReady ||
        state.material?.id != materialId ||
        session == null ||
        session.state.mode == LearningMode.intensive ||
        state.normalVisibility == SubtitleVisibility.hidden ||
        !authorized()) {
      if (kDebugMode) {
        diagnostics?.event('rejected', {'reason': 'player_guard'});
      }
      return false;
    }
    final generation = openGeneration();
    await stopSpeech();
    if (!isCurrent(generation) ||
        !identical(resources.learning, session) ||
        !authorized() ||
        resources.learning?.state.mode == LearningMode.intensive ||
        readState().normalVisibility == SubtitleVisibility.hidden) {
      if (kDebugMode) {
        diagnostics?.event('rejected', {'reason': 'guard_after_speech_stop'});
      }
      return false;
    }
    bool current() =>
        isCurrent(generation) && identical(resources.learning, session);
    try {
      return await learningClip.play(
        range,
        isCurrent: current,
        mayStart: authorized,
        diagnostics: diagnostics,
        suspend: (value) {
          resources.previewSuspended = value;
          session.setPreviewSuspended(value);
          if (!current()) return;
          writeState(
            readState().copyWith(
              learningClipKey: value ? key : null,
              clearLearningClip: !value,
              playback: value ? readState().playback : audioEngine.snapshot,
            ),
          );
        },
      );
    } catch (error) {
      if (kDebugMode) {
        diagnostics?.event('player_error', {
          'type': error.runtimeType.toString(),
        });
      }
      if (current()) {
        writeState(readState().copyWith(errorMessage: '無法播放或恢復原音片段。'));
      }
      return false;
    }
  }

  Future<PlayerPreviewResume?> suspendForOriginalContext({
    required MaterialPlaybackBundle? bundle,
  }) async {
    await learningClip.stop(resumePlaying: false);
    final state = readState();
    final material = state.material;
    if (!state.isReady || material == null || bundle == null) return null;
    final generation = openGeneration();
    final snapshot = audioEngine.snapshot;
    if (snapshot.playing) await audioEngine.pause();
    await resources.savePosition(audioEngine.snapshot);
    await resources.close(CheckpointState.paused);
    if (!isCurrent(generation)) return null;
    writeState(
      readState().copyWith(playback: audioEngine.snapshot, clearLearning: true),
    );
    return PlayerPreviewResume(
      material: material,
      positionMs: snapshot.positionMs,
      generation: generation,
    );
  }

  Future<void> resumeAfterOriginalContext(
    PlayerSuspensionHandle? handle, {
    required Future<MaterialPlaybackLoader> Function() resolveLoader,
    required void Function(MaterialPlaybackBundle) setBundle,
    required Future<void> Function(
      String materialId,
      List<SubtitleTrack> tracks,
      int generation,
    )
    loadBookmarks,
    required Future<void> Function(int generation) createSession,
    required Future<ProgressRepository> Function() readProgressRepository,
    required void Function(PlaybackSnapshot) onPlayback,
    required Future<void> Function() onPriorityCheckpoint,
    required Future<void> Function() onPeriodicProgressSync,
    required bool Function(SubtitleCue?, SubtitleTrack?) isBookmarked,
  }) async {
    final resume = handle is PlayerPreviewResume ? handle : null;
    if (resume == null || !isCurrent(resume.generation)) return;
    try {
      final loader = await resolveLoader();
      final bundle = await loader.load(resume.material);
      if (!isCurrent(resume.generation)) {
        await bundle.source.release?.call();
        return;
      }
      await audioEngine.load(bundle.source);
      if (!isCurrent(resume.generation)) return;
      await audioEngine.seekTo(Duration(milliseconds: resume.positionMs));
      setBundle(bundle);
      if (!bundle.isPreview) {
        await loadBookmarks(
          resume.material.id,
          bundle.subtitleTracks,
          resume.generation,
        );
      }
      if (!isCurrent(resume.generation)) return;
      await createSession(resume.generation);
      final progressRepository = await readProgressRepository();
      if (!isCurrent(resume.generation)) return;
      await resources.startProgress(
        recordProgress: !bundle.isPreview,
        audio: audioEngine,
        repository: progressRepository,
        material: resume.material,
        isCurrent: () => isCurrent(resume.generation),
        onPlayback: onPlayback,
        onPriorityCheckpoint: onPriorityCheckpoint,
        onPeriodicProgressSync: onPeriodicProgressSync,
      );
      if (!isCurrent(resume.generation)) return;
      writeState(
        readState().copyWith(
          playback: audioEngine.snapshot,
          learning: resources.learning?.state,
          englishTrack: bundle.englishTrack,
          subtitleTracks: bundle.subtitleTracks,
          timeline: bundle.timeline,
          clearLearning: resources.learning == null,
          clearEnglishTrack: bundle.englishTrack == null,
          isCurrentCueBookmarked: isBookmarked(
            resources.learning?.state.currentCue,
            readState().englishTrack,
          ),
        ),
      );
    } catch (_) {
      if (isCurrent(resume.generation)) {
        writeState(readState().copyWith(errorMessage: '無法恢復原教材播放，請重新開啟教材。'));
      }
    }
  }
}
