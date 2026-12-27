import 'dart:async';

import 'package:flutter/foundation.dart' show kDebugMode;

import '../../../core/audio/audio_engine.dart';
import '../../../core/audio/audio_media_session_port.dart';
import '../../../core/diagnostics/playback_diagnostics.dart';
import '../../../core/sync/progress_policy.dart';
import '../../../core/sync/sync_contracts.dart';
import '../../library/domain/material_repository.dart';
import '../../progress/domain/progress_repository.dart';
import '../../subtitles/domain/subtitle_models.dart';
import '../../subtitles/domain/subtitle_timeline.dart';
import '../../sync/data/sync_diagnostics.dart';
import '../player_view_state.dart';
import 'material_playback_loader.dart';
import 'owned_source_deadline.dart';
import 'player_playback_startup.dart';
import 'player_session_resources.dart';

final class ProgressiveSubtitlePreparation {
  ProgressiveSubtitlePreparation({Stopwatch? clock, this.diagnostics})
    : clock = clock ?? (Stopwatch()..start());
  final Stopwatch clock;
  final PlaybackTrace? diagnostics;
  final localDone = Completer<void>();
  late final Future<void> subtitles;
  List<SubtitleTrack> tracks = const [];
  SubtitleLoadPhase phase = SubtitleLoadPhase.readingLocal;
  bool finalizing = false;
  bool attaching = false;
}

/// Orchestrates multi-stage material opening, progressive subtitle preview,
/// late subtitle attachment, and background learning-content hydration.
final class PlayerOpenCoordinator {
  PlayerOpenCoordinator({
    required this.audioEngine,
    required this.resources,
    required this.readState,
    required this.writeState,
    required this.readBundle,
    required this.writeBundle,
    required this.isCurrent,
    required this.cloudConsentEpoch,
    required this.sourceOpenBudget,
    required this.remoteResumeBudget,
    required this.readMediaSession,
    required this.readProgressRepository,
    required this.releaseSession,
    required this.revokeStartup,
    required this.createSession,
    required this.applySubtitleTracks,
    required this.refreshBookmarkAnchors,
    required this.persistDuration,
    required this.onPlayback,
    required this.onFlushProgress,
    required this.onRecordMaterialOpen,
    required this.runAudioCommand,
    required this.isBookmarked,
  });

  final AudioEngine audioEngine;
  final PlayerSessionResources resources;
  final PlayerViewState Function() readState;
  final void Function(PlayerViewState) writeState;
  final MaterialPlaybackBundle? Function() readBundle;
  final void Function(MaterialPlaybackBundle?) writeBundle;
  final bool Function(int generation) isCurrent;
  final int Function() cloudConsentEpoch;
  final Duration Function() sourceOpenBudget;
  final Duration Function() remoteResumeBudget;
  final Future<AudioMediaSessionPort> Function() readMediaSession;
  final Future<ProgressRepository> Function() readProgressRepository;
  final Future<void> Function({CheckpointState finalProgressState})
  releaseSession;
  final Future<void> Function(LearningMaterial material, int generation)
  revokeStartup;
  final Future<void> Function(int generation) createSession;
  final Future<bool> Function(
    LearningMaterial material,
    List<SubtitleTrack> tracks,
    int generation,
  )
  applySubtitleTracks;
  final Future<void> Function(
    String materialId,
    List<SubtitleTrack> tracks,
    int generation,
    PlaybackTrace? trace,
  )
  refreshBookmarkAnchors;
  final Future<void> Function(
    LearningMaterial material,
    int durationMs,
    int generation,
    PlaybackTrace? trace,
  )
  persistDuration;
  final void Function(PlaybackSnapshot) onPlayback;
  final Future<void> Function(
    String ownerId,
    String cloudUid, {
    bool force,
    bool periodic,
  })
  onFlushProgress;
  final void Function() onRecordMaterialOpen;
  final Future<void> Function(Future<void> Function() command) runAudioCommand;
  final bool Function(SubtitleCue?, SubtitleTrack?) isBookmarked;

  int _learningAttempt = 0;

  static bool isSyncConsentFailure(Object? error) =>
      error is SyncFailure && error.code == 'consent_required';

  static bool isResumeAuthorizationFailure(Object? error) =>
      error is SyncFailure &&
      (error.kind == SyncFailureKind.unauthenticated ||
          error.code == 'consent_required');

  Future<void> openMaterial({
    required LearningMaterial material,
    required ({String ownerId, String cloudUid}) scope,
    required int generation,
    required int consentEpoch,
    required Future<MaterialPlaybackLoader> Function() resolveLoader,
    required PlaybackTrace? trace,
    required Stopwatch started,
    String? initialCueId,
    int? initialSubtitleMs,
    bool autoplay = false,
  }) async {
    ProgressiveSubtitlePreparation? preparation;
    try {
      await traceStartupStage(
        trace,
        'previous_session_release',
        () => releaseSession(finalProgressState: CheckpointState.stopped),
      );
      if (!isCurrent(generation)) return;
      final loader = await traceStartupStage(
        trace,
        'loader_provider',
        resolveLoader,
      );
      if (!isCurrent(generation)) return;

      final resolved = await _resolveBundle(
        loader: loader,
        material: material,
        generation: generation,
        consentEpoch: consentEpoch,
        started: started,
        trace: trace,
      );
      if (resolved == null) return;
      preparation = resolved.preparation;
      final bundle = await _prepareAudioAndJoinSubtitles(
        material: material,
        bundle: resolved.bundle,
        preparation: preparation,
        remoteProgress: resolved.remoteProgress,
        generation: generation,
        started: started,
        trace: trace,
        initialCueId: initialCueId,
        initialSubtitleMs: initialSubtitleMs,
      );
      if (bundle == null) return;
      await _finalizeReadyState(
        material: material,
        bundle: bundle,
        preparation: preparation,
        scope: scope,
        generation: generation,
        started: started,
        trace: trace,
        initialCueId: initialCueId,
        initialSubtitleMs: initialSubtitleMs,
        autoplay: autoplay,
      );
    } catch (error) {
      await _handleOpenError(
        error: error,
        material: material,
        preparation: preparation,
        generation: generation,
        trace: trace,
      );
    }
  }

  Future<
    ({
      MaterialPlaybackBundle bundle,
      ProgressiveSubtitlePreparation? preparation,
      Future<Object?>? remoteProgress,
    })?
  >
  _resolveBundle({
    required MaterialPlaybackLoader loader,
    required LearningMaterial material,
    required int generation,
    required int consentEpoch,
    required Stopwatch started,
    required PlaybackTrace? trace,
  }) async {
    final progressive = loader is ProgressivePlaybackLoader ? loader : null;
    ProgressiveSubtitlePreparation? preparation;
    Future<Object?>? remoteProgress;
    MaterialPlaybackBundle bundle;

    if (progressive != null) {
      if (audioEngine.snapshot.playing) await audioEngine.pause();
      if (!isCurrent(generation)) return null;
      preparation = ProgressiveSubtitlePreparation(
        clock: started,
        diagnostics: trace,
      );
      writeState(
        readState().copyWith(learningSyncing: true, learningSyncFailed: false),
      );
      preparation.subtitles = prepareSubtitles(
        progressive,
        material,
        preparation,
        generation,
      );
      unawaited(
        prepareLearning(
          progressive,
          material,
          preparation.subtitles,
          generation,
          preparation.clock,
        ),
      );
      remoteProgress = _startRemoteProgress(progressive, material, trace);
      Object? progressAuthError;
      MediaSource? resolvedSource;
      unawaited(
        remoteProgress
            .then<void>((error) async {
              if (!isResumeAuthorizationFailure(error) ||
                  !isCurrent(generation)) {
                return;
              }
              progressAuthError = error;
              if (!isSyncConsentFailure(error) ||
                  resolvedSource?.isLocal == false) {
                await revokeStartup(material, generation);
              }
            })
            .catchError((Object _) {}),
      );
      final source = await traceStartupStage(
        trace,
        'audio_source_open',
        () => awaitOwnedSource(
          progressive.openAudio(material),
          budget: sourceOpenBudget(),
          release: (src) async => await src.release?.call(),
        ),
      );
      if (!isCurrent(generation)) {
        await source.release?.call();
        return null;
      }
      resolvedSource = source;
      if (!source.isLocal && isResumeAuthorizationFailure(progressAuthError)) {
        await source.release?.call();
        await revokeStartup(material, generation);
        return null;
      }
      bundle = MaterialPlaybackBundle(
        material: material,
        source: source,
        subtitleTracks: const [],
      );
    } else {
      bundle = await traceStartupStage(
        trace,
        'legacy_bundle_load',
        () => awaitOwnedSource(
          loader.load(material),
          budget: sourceOpenBudget(),
          release: (b) async => await b.source.release?.call(),
        ),
      );
      if (!isCurrent(generation)) {
        await bundle.source.release?.call();
        return null;
      }
    }
    if (!bundle.source.isLocal && consentEpoch != cloudConsentEpoch()) {
      await bundle.source.release?.call();
      await revokeStartup(material, generation);
      return null;
    }
    writeBundle(bundle);
    return (
      bundle: bundle,
      preparation: preparation,
      remoteProgress: remoteProgress,
    );
  }

  Future<Object?> _startRemoteProgress(
    ProgressivePlaybackLoader progressive,
    LearningMaterial material,
    PlaybackTrace? trace,
  ) =>
      traceStartupStage(
        trace,
        'remote_progress_refresh',
        () => progressive.refreshProgress(material),
      ).then<Object?>(
        (_) => null,
        onError: (Object error, StackTrace stack) => error,
      );

  Future<MaterialPlaybackBundle?> _prepareAudioAndJoinSubtitles({
    required LearningMaterial material,
    required MaterialPlaybackBundle bundle,
    required ProgressiveSubtitlePreparation? preparation,
    required Future<Object?>? remoteProgress,
    required int generation,
    required Stopwatch started,
    required PlaybackTrace? trace,
    String? initialCueId,
    int? initialSubtitleMs,
  }) async {
    final progressRepository = await PlayerPlaybackStartup(audioEngine).prepare(
      bundle,
      diagnostics: trace,
      mediaSession: readMediaSession,
      progressRepository: readProgressRepository,
      restorePosition:
          !bundle.isPreview && initialCueId == null && initialSubtitleMs == null,
      beforeResume: remoteProgress == null
          ? null
          : () => _awaitRemoteProgress(remoteProgress, trace),
      isCurrent: () => isCurrent(generation),
    );
    if (progressRepository == null || !isCurrent(generation)) return null;
    _lastProgressRepository = progressRepository;
    markOpenTiming('audioPrepared', started, generation);

    if (preparation != null) {
      await traceStartupStage(
        trace,
        'local_subtitles_join',
        () => preparation.localDone.future,
      );
      if ((initialCueId != null || initialSubtitleMs != null) &&
          englishTrack(preparation.tracks) == null) {
        await traceStartupStage(
          trace,
          'requested_cue_subtitles',
          () => preparation.subtitles,
        );
      }
      if (!isCurrent(generation)) return null;
      preparation.finalizing = true;
      final joined = MaterialPlaybackBundle(
        material: material,
        source: bundle.source,
        subtitleTracks: preparation.tracks,
      );
      writeBundle(joined);
      return joined;
    }
    return bundle;
  }

  ProgressRepository? _lastProgressRepository;

  Future<void> _awaitRemoteProgress(
    Future<Object?> remoteProgress,
    PlaybackTrace? trace,
  ) async {
    final error = await remoteProgress.timeout(
      remoteResumeBudget(),
      onTimeout: () {
        if (kDebugMode) {
          trace?.event('startup_resume_timeout', {'outcome': 'local_fallback'});
        }
        return null;
      },
    );
    if (error != null && kDebugMode) {
      trace?.event('remote_progress_unavailable', {
        'code': error is SyncFailure
            ? safeSyncCode(error.code)
            : 'progress_refresh_failed',
      });
    }
  }

  Future<void> _finalizeReadyState({
    required LearningMaterial material,
    required MaterialPlaybackBundle bundle,
    required ProgressiveSubtitlePreparation? preparation,
    required ({String ownerId, String cloudUid}) scope,
    required int generation,
    required Stopwatch started,
    required PlaybackTrace? trace,
    String? initialCueId,
    int? initialSubtitleMs,
    bool autoplay = false,
  }) async {
    final progressRepository = _lastProgressRepository!;
    final durationMs = audioEngine.snapshot.durationMs;
    if (initialSubtitleMs != null && initialCueId == null) {
      final offset = bundle.englishTrack?.offsetMs ?? 0;
      final position = initialSubtitleMs + offset;
      final bounded = position.clamp(
        0,
        durationMs ?? (position < 0 ? 0 : position),
      );
      await audioEngine.seekTo(Duration(milliseconds: bounded));
      if (!isCurrent(generation)) return;
    }
    if (!bundle.isPreview &&
        durationMs != null &&
        durationMs > 0 &&
        material.durationMs != durationMs) {
      unawaited(persistDuration(material, durationMs, generation, trace));
    }
    if (!bundle.isPreview) {
      unawaited(
        refreshBookmarkAnchors(
          material.id,
          bundle.subtitleTracks,
          generation,
          trace,
        ),
      );
    }
    if (!isCurrent(generation)) return;
    await traceStartupStage(
      trace,
      'learning_session_create',
      () => createSession(generation),
    );
    if (!isCurrent(generation)) return;
    await traceStartupStage(
      trace,
      'progress_recorder_start',
      () => resources.startProgress(
        recordProgress: !bundle.isPreview,
        audio: audioEngine,
        repository: progressRepository,
        material: material,
        isCurrent: () => isCurrent(generation),
        onPlayback: onPlayback,
        onPriorityCheckpoint: () =>
            onFlushProgress(scope.ownerId, scope.cloudUid, force: true),
        onPeriodicProgressSync: () =>
            onFlushProgress(scope.ownerId, scope.cloudUid, periodic: true),
      ),
    );
    if (!isCurrent(generation)) return;
    writeState(
      readState().copyWith(
        status: PlayerLoadStatus.ready,
        material: material,
        playback: audioEngine.snapshot,
        learning: resources.learning?.state,
        englishTrack: bundle.englishTrack,
        timeline: bundle.timeline,
        subtitleTracks: bundle.subtitleTracks,
        clearEnglishTrack: bundle.englishTrack == null,
        clearLearning: resources.learning == null,
        subtitlePhase: bundle.englishTrack != null
            ? SubtitleLoadPhase.ready
            : preparation == null
            ? SubtitleLoadPhase.empty
            : preparation.phase,
        isCurrentCueBookmarked:
            initialCueId != null ||
            isBookmarked(resources.learning?.state.currentCue, bundle.englishTrack),
      ),
    );
    if (readState().timeline != null) {
      markOpenTiming('subtitleVisible', started, generation);
    }
    markOpenTiming('playbackReady', started, generation);
    onRecordMaterialOpen();
    if (kDebugMode) trace?.event('startup_ready', {'outcome': 'ready'});
    if (preparation != null) {
      preparation.finalizing = false;
      await attachLateSubtitles(material, preparation, generation);
      if (!isCurrent(generation)) return;
    }
    if (initialCueId != null) {
      await resources.learning?.playCue(initialCueId);
      if (!isCurrent(generation)) return;
      writeState(
        readState().copyWith(
          playback: audioEngine.snapshot,
          learning: resources.learning?.state,
          isCurrentCueBookmarked: isBookmarked(
            resources.learning?.state.currentCue,
            bundle.englishTrack,
          ),
        ),
      );
    }
    if (autoplay && initialCueId == null) {
      await runAudioCommand(audioEngine.play);
    }
  }

  Future<void> _handleOpenError({
    required Object error,
    required LearningMaterial material,
    required ProgressiveSubtitlePreparation? preparation,
    required int generation,
    required PlaybackTrace? trace,
  }) async {
    if (kDebugMode) {
      trace?.event('startup_error', {
        'outcome': 'error',
        'type': error.runtimeType.toString(),
      });
    }
    if (!isCurrent(generation)) return;
    if (isResumeAuthorizationFailure(error) &&
        !(isSyncConsentFailure(error) && readBundle()?.source.isLocal == true)) {
      await revokeStartup(material, generation);
      return;
    }
    final message = error is TimeoutException
        ? '音訊來源準備逾時，請確認網路後重試。'
        : error is MaterialPlaybackException
        ? error.message
        : material.hasOfflineAudio && !material.cloudAudioUpdateAvailable
        ? '無法載入本機音訊，請檢查檔案後重試。'
        : '無法載入雲端音訊，請確認網路連線後重試。';
    writeState(
      readState().copyWith(
        status: PlayerLoadStatus.error,
        errorMessage: message,
        subtitlePhase: preparation == null && readState().timeline == null
            ? SubtitleLoadPhase.failed
            : null,
      ),
    );
    if (preparation != null) {
      preparation.finalizing = false;
      previewSubtitles(preparation, generation);
    }
  }

  void markOpenTiming(String name, Stopwatch clock, int generation) {
    final state = readState();
    if (!isCurrent(generation) || state.openTimingsMs.containsKey(name)) return;
    writeState(
      state.copyWith(
        openTimingsMs: Map.unmodifiable({
          ...state.openTimingsMs,
          name: clock.elapsedMilliseconds,
        }),
      ),
    );
  }

  SubtitleTrack? englishTrack(List<SubtitleTrack> tracks) => tracks
      .where(
        (track) =>
            track.isSelected &&
            track.languageTag.toLowerCase().startsWith('en'),
      )
      .firstOrNull;

  void previewSubtitles(
    ProgressiveSubtitlePreparation pending,
    int generation,
  ) {
    final state = readState();
    if (!isCurrent(generation) || pending.finalizing || state.isReady) return;
    final english = englishTrack(pending.tracks);
    final chinese = pending.tracks
        .where(
          (track) =>
              track.isSelected &&
              track.languageTag.toLowerCase().startsWith('zh'),
        )
        .firstOrNull;
    final unchanged =
        english != null &&
        identical(english, state.englishTrack) &&
        state.subtitleTracks.length == pending.tracks.length &&
        identical(
          chinese,
          state.subtitleTracks
              .where(
                (t) =>
                    t.isSelected &&
                    t.languageTag.toLowerCase().startsWith('zh'),
              )
              .firstOrNull,
        );
    writeState(
      state.copyWith(
        subtitleTracks: pending.tracks,
        englishTrack: english,
        timeline: english == null
            ? null
            : unchanged
            ? state.timeline
            : SubtitleTimeline(english, chinese),
        clearEnglishTrack: english == null,
        subtitlePhase: english != null ? SubtitleLoadPhase.ready : pending.phase,
      ),
    );
  }

  Future<void> prepareSubtitles(
    ProgressivePlaybackLoader loader,
    LearningMaterial material,
    ProgressiveSubtitlePreparation pending,
    int generation,
  ) async {
    try {
      pending.tracks = await traceStartupStage(
        pending.diagnostics,
        'local_subtitle_read',
        () => loader.readSubtitles(material),
      );
      markOpenTiming('localSubtitleRead', pending.clock, generation);
      previewSubtitles(pending, generation);
      if (englishTrack(pending.tracks) != null) {
        markOpenTiming('subtitleVisible', pending.clock, generation);
        await attachLateSubtitles(material, pending, generation);
      }
    } catch (_) {
      // A cloud copy may still recover an unavailable local subtitle.
    } finally {
      pending.localDone.complete();
    }
    if (!isCurrent(generation)) return;
    try {
      pending.phase = SubtitleLoadPhase.checkingCloud;
      previewSubtitles(pending, generation);
      if (readState().isReady && readState().timeline == null) {
        writeState(readState().copyWith(subtitlePhase: pending.phase));
      }
      await loader.refreshSubtitles(
        material,
        onDownload: () {
          pending.phase = SubtitleLoadPhase.downloading;
          previewSubtitles(pending, generation);
          if (isCurrent(generation) &&
              readState().isReady &&
              readState().timeline == null) {
            writeState(readState().copyWith(subtitlePhase: pending.phase));
          }
        },
      );
      if (!isCurrent(generation)) return;
      final refreshed = await loader.readSubtitles(material);
      if (!isCurrent(generation)) return;
      pending.tracks = refreshed;
      pending.phase = englishTrack(refreshed) == null
          ? SubtitleLoadPhase.empty
          : SubtitleLoadPhase.ready;
    } catch (_) {
      pending.phase = englishTrack(pending.tracks) == null
          ? SubtitleLoadPhase.failed
          : SubtitleLoadPhase.ready;
    }
    if (!isCurrent(generation)) return;
    previewSubtitles(pending, generation);
    await attachLateSubtitles(material, pending, generation);
    if (isCurrent(generation)) {
      if (readState().timeline != null) {
        markOpenTiming('subtitleVisible', pending.clock, generation);
      }
      markOpenTiming('subtitleSyncSettled', pending.clock, generation);
    }
  }

  Future<void> attachLateSubtitles(
    LearningMaterial material,
    ProgressiveSubtitlePreparation pending,
    int generation,
  ) async {
    if (!isCurrent(generation) ||
        !readState().isReady ||
        pending.finalizing ||
        pending.attaching ||
        readState().timeline != null) {
      return;
    }
    if (englishTrack(pending.tracks) == null) {
      writeState(readState().copyWith(subtitlePhase: pending.phase));
      return;
    }
    pending.attaching = true;
    try {
      if (await applySubtitleTracks(material, pending.tracks, generation) &&
          isCurrent(generation)) {
        writeState(readState().copyWith(subtitlePhase: SubtitleLoadPhase.ready));
      }
    } catch (_) {
      if (isCurrent(generation)) {
        writeState(
          readState().copyWith(subtitlePhase: SubtitleLoadPhase.failed),
        );
      }
    } finally {
      pending.attaching = false;
    }
  }

  Future<void> prepareLearning(
    ProgressivePlaybackLoader loader,
    LearningMaterial material,
    Future<void> subtitles,
    int generation,
    Stopwatch clock,
  ) async {
    final attempt = ++_learningAttempt;
    bool current() => isCurrent(generation) && attempt == _learningAttempt;
    try {
      await subtitles;
      if (!current()) return;
      await loader.refreshLearning(material);
      if (current()) writeState(readState().copyWith(learningSyncing: false));
    } catch (_) {
      if (current()) {
        writeState(
          readState().copyWith(learningSyncing: false, learningSyncFailed: true),
        );
      }
    } finally {
      if (current()) markOpenTiming('learningSyncSettled', clock, generation);
    }
  }
}
