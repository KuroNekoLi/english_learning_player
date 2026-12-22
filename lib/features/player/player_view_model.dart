import 'dart:async';

import 'package:flutter/foundation.dart' show kDebugMode;
import 'package:flutter/widgets.dart'
    show AppLifecycleListener, AppLifecycleState;

import '../../core/analytics/analytics_service.dart';
import '../../core/diagnostics/playback_diagnostics.dart';

import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/audio/audio_engine.dart';
import '../../core/audio/audio_engine_provider.dart';
import '../../core/db/account_database_providers.dart';
import '../../core/audio/speech_playback.dart';
import '../../core/audio/audio_media_session_provider.dart';
import '../../core/sync/progress_policy.dart';
import '../../core/sync/sync_contracts.dart';
import '../subtitles/domain/subtitle_timeline.dart';
import '../../features/learning/domain/learning_session.dart';
import '../../features/learning/learning_session_provider.dart';
import '../../features/bookmarks/bookmark_dependencies.dart';
import '../../features/bookmarks/domain/bookmark.dart';
import '../../features/bookmarks/bookmark_list_view_model.dart';
import '../library/domain/audio_import_source.dart';
import '../library/library_dependencies.dart';
import '../library/library_view_model.dart';
import '../library/material_repository.dart';
import '../progress/progress_dependencies.dart';
import '../sync/firebase_sync_dependencies.dart';
import '../sync/data/sync_diagnostics.dart';
import '../subtitles/domain/subtitle_models.dart';
import '../subtitles/services/subtitle_import_service.dart';
import '../subtitles/subtitle_dependencies.dart';
import 'player_dependencies.dart';
import 'playback_prewarm_provider.dart';
import 'services/material_playback_loader.dart';
import 'services/learning_clip_playback.dart';
import 'services/player_bookmarks.dart';
import 'services/player_playback_startup.dart';
import 'services/player_session_resources.dart';
import 'services/owned_source_deadline.dart';

import 'player_view_state.dart';

export 'player_view_state.dart';

final class PlayerPreviewResume {
  const PlayerPreviewResume({
    required this.material,
    required this.positionMs,
    required this.generation,
  });

  final LearningMaterial material;
  final int positionMs;
  final int generation;
}

final class PlayerViewModel extends Notifier<PlayerViewState> {
  late AudioEngine _audioEngine;
  late LearningClipPlayback _learningClip;
  late LearningSessionFactory _sessionFactory;
  final _resources = PlayerSessionResources();
  LearningSession? get _session => _resources.learning;
  MaterialPlaybackBundle? _bundle;
  int _openGeneration = 0;
  int _cloudConsentEpoch = 0;
  PlaybackTrace? _startupTrace;
  int _learningAttempt = 0;
  bool _disposed = false;
  bool _closingAccount = false;
  Object? _contextualPause;
  bool _contextualWasPlaying = false;
  bool _contextualPauseReady = false;

  PlayerBookmarkIndex _bookmarks = const {};
  bool _togglingBookmark = false;
  int _bookmarkAttempt = 0;

  @override
  PlayerViewState build() {
    _audioEngine = ref.watch(audioEngineProvider);
    _learningClip = LearningClipPlayback(_audioEngine);
    _sessionFactory = ref.watch(learningSessionFactoryProvider);
    ref.listen(accountScopeProvider, (previous, next) {
      if (previous != null &&
          (previous.ownerId != next.ownerId ||
              previous.cloudUid != next.cloudUid) &&
          state.material != null &&
          !_closingAccount) {
        unawaited(closeForAccountChange());
      }
    });
    final lifecycle = AppLifecycleListener(
      onStateChange: (lifecycleState) {
        if (!_disposed &&
            !_closingAccount &&
            state.material != null &&
            (lifecycleState == AppLifecycleState.inactive ||
                lifecycleState == AppLifecycleState.paused ||
                lifecycleState == AppLifecycleState.detached)) {
          unawaited(onLifecycleExit().catchError((Object _) {}));
        }
      },
    );
    ref.onDispose(lifecycle.dispose);
    ref.onDispose(() => unawaited(_disposeResources()));
    return const PlayerViewState();
  }

  MaterialPlaybackLoader? _sharedPlaybackLoader;

  Future<void> open(
    LearningMaterial material, {
    String? initialCueId,
    int? initialSubtitleMs,
    MaterialPlaybackLoader? playbackLoader,
    bool autoplay = false,
  }) async {
    _ensureUsable();
    if (_closingAccount || ref.read(localResetGateProvider)) return;
    final scope = ref.read(accountScopeProvider);
    if (playbackLoader != null && material.ownerId != scope.ownerId) return;
    if ((state.isReady || state.isLoading) &&
        state.material?.id == material.id &&
        state.material?.ownerId == material.ownerId &&
        state.material?.audioSha256 == material.audioSha256 &&
        initialCueId == null &&
        initialSubtitleMs == null) {
      if (state.isReady && autoplay && state.playback?.playing != true) {
        await togglePlayback();
      }
      return;
    }
    ref.read(playbackPrewarmProvider)?.cancel();
    cancelContextualPause();
    await _learningClip.stop(resumePlaying: false);
    if (_closingAccount ||
        _disposed ||
        !ref.mounted ||
        ref.read(accountScopeProvider).ownerId != scope.ownerId ||
        ref.read(accountScopeProvider).cloudUid != scope.cloudUid) {
      return;
    }
    if (state.isReady &&
        state.material?.id == material.id &&
        state.material?.ownerId == material.ownerId &&
        state.material?.audioSha256 == material.audioSha256 &&
        initialCueId == null &&
        initialSubtitleMs == null) {
      if (autoplay && state.playback?.playing != true) {
        await _runAudioCommand(_audioEngine.play);
      }
      return;
    }
    final generation = ++_openGeneration;
    _sharedPlaybackLoader = playbackLoader;
    final consentEpoch = _cloudConsentEpoch;
    state = PlayerViewState(
      status: PlayerLoadStatus.loading,
      material: material,
    );
    _ProgressivePreparation? preparation;
    final started = Stopwatch()..start();
    if (kDebugMode) {
      _startupTrace?.event('startup_cancelled', {'reason': 'superseded'});
      _startupTrace?.close();
      _startupTrace = PlaybackDiagnostics.beginStartup(
        materialId: material.id,
        title: material.title,
        generation: generation,
      );
    }
    final trace = kDebugMode ? _startupTrace : null;
    try {
      await traceStartupStage(
        trace,
        'previous_session_release',
        () => _releaseSession(finalProgressState: CheckpointState.stopped),
      );
      if (!_isCurrent(generation)) return;
      final loader = await traceStartupStage(
        trace,
        'loader_provider',
        () async =>
            playbackLoader ??
            await ref.read(materialPlaybackLoaderProvider.future),
      );
      if (!_isCurrent(generation)) return;
      final progressive = loader is ProgressivePlaybackLoader ? loader : null;
      Future<Object?>? remoteProgress;
      Object? progressAuthorizationError;
      MediaSource? resolvedSource;
      MaterialPlaybackBundle bundle;
      if (progressive != null) {
        // Stop the previous material while the new source is being resolved.
        if (_audioEngine.snapshot.playing) await _audioEngine.pause();
        if (!_isCurrent(generation)) return;
        preparation = _ProgressivePreparation(
          clock: started,
          diagnostics: trace,
        );
        state = state.copyWith(
          learningSyncing: true,
          learningSyncFailed: false,
        );
        final pending = preparation;
        // The subtitle branch publishes local data immediately. Cloud learning
        // hydration is chained to the verified subtitle revision, never to audio.
        pending.subtitles = _prepareSubtitles(
          progressive,
          material,
          pending,
          generation,
        );
        unawaited(
          _prepareLearning(
            progressive,
            material,
            pending.subtitles,
            generation,
            pending.clock,
          ),
        );
        // Progress freshness is independent of audio cache freshness. Start
        // the read for cached and cloud-only materials alike; startup only
        // consumes an already-finished result and never waits on the network.
        remoteProgress =
            traceStartupStage(
              trace,
              'remote_progress_refresh',
              () => progressive.refreshProgress(material),
            ).then<Object?>(
              (_) => null,
              onError: (Object error, StackTrace stack) => error,
            );
        // A late progress result never seeks the live session. Account
        // revocation or remote-source consent revocation still fails closed.
        unawaited(
          remoteProgress
              .then<void>((error) async {
                if (!_isResumeAuthorizationFailure(error) ||
                    !_isCurrent(generation)) {
                  return;
                }
                progressAuthorizationError = error;
                // Account failure remains fail-closed; sync consent only
                // controls remote media. Wait for actual source provenance.
                if (!_isSyncConsentFailure(error) ||
                    resolvedSource?.isLocal == false) {
                  await _revokeStartup(material, generation);
                }
              })
              .catchError((Object _) {}),
        );
        final source = await traceStartupStage(
          trace,
          'audio_source_open',
          () => awaitOwnedSource(
            progressive.openAudio(material),
            budget: ref.read(playerSourceOpenBudgetProvider),
            release: (source) async {
              await source.release?.call();
            },
          ),
        );
        if (!_isCurrent(generation)) {
          await source.release?.call();
          return;
        }
        resolvedSource = source;
        if (!source.isLocal &&
            _isResumeAuthorizationFailure(progressAuthorizationError)) {
          await source.release?.call();
          await _revokeStartup(material, generation);
          return;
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
            budget: ref.read(playerSourceOpenBudgetProvider),
            release: (bundle) async {
              await bundle.source.release?.call();
            },
          ),
        );
        if (!_isCurrent(generation)) {
          await bundle.source.release?.call();
          return;
        }
      }
      if (!bundle.source.isLocal && consentEpoch != _cloudConsentEpoch) {
        await bundle.source.release?.call();
        await _revokeStartup(material, generation);
        return;
      }
      _bundle = bundle;
      final progressRepository = await PlayerPlaybackStartup(_audioEngine)
          .prepare(
            bundle,
            diagnostics: trace,
            mediaSession: () => ref.read(audioMediaSessionProvider.future),
            progressRepository: () =>
                ref.read(progressRepositoryProvider.future),
            restorePosition:
                !bundle.isPreview &&
                initialCueId == null &&
                initialSubtitleMs == null,
            beforeResume: remoteProgress == null
                ? null
                : () async {
                    final waitBudget = ref.read(
                      playerRemoteResumeBudgetProvider,
                    );
                    final error = await remoteProgress!.timeout(
                      waitBudget,
                      onTimeout: () {
                        if (kDebugMode) {
                          trace?.event('startup_resume_timeout', {
                            'outcome': 'local_fallback',
                          });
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
                  },
            isCurrent: () => _isCurrent(generation),
          );
      if (progressRepository == null || !_isCurrent(generation)) return;
      _markOpenTiming('audioPrepared', started, generation);
      if (preparation != null) {
        await traceStartupStage(
          trace,
          'local_subtitles_join',
          () => preparation!.localDone.future,
        );
        if ((initialCueId != null || initialSubtitleMs != null) &&
            _englishTrack(preparation.tracks) == null) {
          await traceStartupStage(
            trace,
            'requested_cue_subtitles',
            () => preparation!.subtitles,
          );
        }
        if (!_isCurrent(generation)) return;
        preparation.finalizing = true;
        bundle = MaterialPlaybackBundle(
          material: material,
          source: bundle.source,
          subtitleTracks: preparation.tracks,
        );
        _bundle = bundle;
      }
      final durationMs = _audioEngine.snapshot.durationMs;
      if (initialSubtitleMs != null && initialCueId == null) {
        final offset = bundle.englishTrack?.offsetMs ?? 0;
        final position = initialSubtitleMs + offset;
        final bounded = position.clamp(
          0,
          durationMs ?? (position < 0 ? 0 : position),
        );
        await _audioEngine.seekTo(Duration(milliseconds: bounded));
        if (!_isCurrent(generation)) return;
      }
      if (!bundle.isPreview &&
          durationMs != null &&
          durationMs > 0 &&
          material.durationMs != durationMs) {
        unawaited(_persistDuration(material, durationMs, generation, trace));
      }
      if (!bundle.isPreview) {
        unawaited(
          _refreshBookmarkAnchors(
            material.id,
            bundle.subtitleTracks,
            generation,
            trace,
          ),
        );
      }
      if (!_isCurrent(generation)) return;
      await traceStartupStage(
        trace,
        'learning_session_create',
        () => _createSession(generation),
      );
      if (!_isCurrent(generation)) return;
      await traceStartupStage(
        trace,
        'progress_recorder_start',
        () => _resources.startProgress(
          recordProgress: !bundle.isPreview,
          audio: _audioEngine,
          repository: progressRepository,
          material: material,
          isCurrent: () => _isCurrent(generation),
          onPlayback: _updatePlayback,
          onPriorityCheckpoint: () =>
              _flushProgressToCloud(scope.ownerId, scope.cloudUid, force: true),
          onPeriodicProgressSync: () => _flushProgressToCloud(
            scope.ownerId,
            scope.cloudUid,
            periodic: true,
          ),
        ),
      );
      if (!_isCurrent(generation)) return;
      state = state.copyWith(
        status: PlayerLoadStatus.ready,
        material: material,
        playback: _audioEngine.snapshot,
        learning: _session?.state,
        englishTrack: bundle.englishTrack,
        timeline: bundle.timeline,
        subtitleTracks: bundle.subtitleTracks,
        clearEnglishTrack: bundle.englishTrack == null,
        clearLearning: _session == null,
        subtitlePhase: bundle.englishTrack != null
            ? SubtitleLoadPhase.ready
            : preparation == null
            ? SubtitleLoadPhase.empty
            : preparation.phase,
        isCurrentCueBookmarked:
            initialCueId != null ||
            _isBookmarked(_session?.state.currentCue, bundle.englishTrack),
      );
      if (state.timeline != null) {
        _markOpenTiming('subtitleVisible', started, generation);
      }
      _markOpenTiming('playbackReady', started, generation);
      ref.read(analyticsServiceProvider).record(AnalyticsEvent.materialOpen);
      if (kDebugMode) trace?.event('startup_ready', {'outcome': 'ready'});
      if (preparation != null) {
        preparation.finalizing = false;
        // If the cloud finished during session setup, attach the first verified
        // tracks now. Existing visible tracks are not replaced mid-playback.
        await _attachLateSubtitles(material, preparation, generation);
        if (!_isCurrent(generation)) return;
      }
      if (initialCueId != null) {
        await _session?.playCue(initialCueId);
        if (!_isCurrent(generation)) return;
        state = state.copyWith(
          playback: _audioEngine.snapshot,
          learning: _session?.state,
          isCurrentCueBookmarked: _isBookmarked(
            _session?.state.currentCue,
            bundle.englishTrack,
          ),
        );
      }
      if (autoplay && initialCueId == null) {
        await _runAudioCommand(_audioEngine.play);
      }
    } catch (error) {
      if (kDebugMode) {
        trace?.event('startup_error', {
          'outcome': 'error',
          'type': error.runtimeType.toString(),
        });
      }
      if (!_isCurrent(generation)) return;
      if (_isResumeAuthorizationFailure(error) &&
          !(_isSyncConsentFailure(error) && _bundle?.source.isLocal == true)) {
        await _revokeStartup(material, generation);
        return;
      }
      final message = error is TimeoutException
          ? '音訊來源準備逾時，請確認網路後重試。'
          : error is MaterialPlaybackException
          ? error.message
          : material.hasOfflineAudio && !material.cloudAudioUpdateAvailable
          ? '無法載入本機音訊，請檢查檔案後重試。'
          : '無法載入雲端音訊，請確認網路連線後重試。';
      state = state.copyWith(
        status: PlayerLoadStatus.error,
        errorMessage: message,
        subtitlePhase: preparation == null && state.timeline == null
            ? SubtitleLoadPhase.failed
            : null,
      );
      if (preparation != null) {
        preparation.finalizing = false;
        _previewSubtitles(preparation, generation);
      }
    } finally {
      if (kDebugMode) {
        if (!_isCurrent(generation)) {
          trace?.event('startup_cancelled', {'reason': 'generation_changed'});
        }
        trace?.close();
        if (identical(_startupTrace, trace)) _startupTrace = null;
      }
    }
  }

  bool _isSyncConsentFailure(Object? error) =>
      error is SyncFailure && error.code == 'consent_required';

  /// Revoking cloud synchronization must not unload an offline file/blob.
  Future<void> onCloudSyncDisabled() async {
    ++_cloudConsentEpoch;
    if (_bundle?.source.isLocal == false) {
      await closeForAccountChange();
    }
  }

  bool _isResumeAuthorizationFailure(Object? error) =>
      error is SyncFailure &&
      (error.kind == SyncFailureKind.unauthenticated ||
          error.code == 'consent_required');

  Future<void> _revokeStartup(LearningMaterial material, int generation) async {
    if (!_isCurrent(generation)) return;
    cancelContextualPause();
    _closingAccount = true;
    ++_openGeneration;
    // Fail closed immediately, even if native cleanup is slow.
    state = PlayerViewState(
      material: material,
      status: PlayerLoadStatus.error,
      subtitlePhase: SubtitleLoadPhase.failed,
      errorMessage: '雲端播放授權已失效，請重新登入或確認同步權限。',
    );
    try {
      await _learningClip.stop(resumePlaying: false);
      await Future.wait([_releaseSession(), _audioEngine.unload()]);
    } finally {
      _closingAccount = false;
    }
  }

  void _markOpenTiming(String name, Stopwatch clock, int generation) {
    if (!_isCurrent(generation) || state.openTimingsMs.containsKey(name)) {
      return;
    }
    state = state.copyWith(
      openTimingsMs: Map.unmodifiable({
        ...state.openTimingsMs,
        name: clock.elapsedMilliseconds,
      }),
    );
  }

  SubtitleTrack? _englishTrack(List<SubtitleTrack> tracks) => tracks
      .where(
        (track) =>
            track.isSelected &&
            track.languageTag.toLowerCase().startsWith('en'),
      )
      .firstOrNull;

  void _previewSubtitles(_ProgressivePreparation pending, int generation) {
    if (!_isCurrent(generation) || pending.finalizing || state.isReady) return;
    final english = _englishTrack(pending.tracks);
    final chinese = pending.tracks
        .where(
          (track) =>
              track.isSelected &&
              track.languageTag.toLowerCase().startsWith('zh'),
        )
        .firstOrNull;
    // Keep the existing timeline instance across loading-phase notifications.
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
    state = state.copyWith(
      subtitleTracks: pending.tracks,
      englishTrack: english,
      timeline: english == null
          ? null
          : unchanged
          ? state.timeline
          : SubtitleTimeline(english, chinese),
      clearEnglishTrack: english == null,
      subtitlePhase: english != null ? SubtitleLoadPhase.ready : pending.phase,
    );
  }

  Future<void> _prepareSubtitles(
    ProgressivePlaybackLoader loader,
    LearningMaterial material,
    _ProgressivePreparation pending,
    int generation,
  ) async {
    try {
      pending.tracks = await traceStartupStage(
        pending.diagnostics,
        'local_subtitle_read',
        () => loader.readSubtitles(material),
      );
      _markOpenTiming('localSubtitleRead', pending.clock, generation);
      _previewSubtitles(pending, generation);
      if (_englishTrack(pending.tracks) != null) {
        _markOpenTiming('subtitleVisible', pending.clock, generation);
        await _attachLateSubtitles(material, pending, generation);
      }
    } catch (_) {
      // A cloud copy may still recover an unavailable local subtitle.
    } finally {
      pending.localDone.complete();
    }
    if (!_isCurrent(generation)) return;
    try {
      pending.phase = SubtitleLoadPhase.checkingCloud;
      _previewSubtitles(pending, generation);
      if (state.isReady && state.timeline == null) {
        state = state.copyWith(subtitlePhase: pending.phase);
      }
      await loader.refreshSubtitles(
        material,
        onDownload: () {
          pending.phase = SubtitleLoadPhase.downloading;
          _previewSubtitles(pending, generation);
          if (_isCurrent(generation) &&
              state.isReady &&
              state.timeline == null) {
            state = state.copyWith(subtitlePhase: pending.phase);
          }
        },
      );
      if (!_isCurrent(generation)) return;
      final refreshed = await loader.readSubtitles(material);
      if (!_isCurrent(generation)) return;
      pending.tracks = refreshed;
      pending.phase = _englishTrack(refreshed) == null
          ? SubtitleLoadPhase.empty
          : SubtitleLoadPhase.ready;
    } catch (_) {
      pending.phase = _englishTrack(pending.tracks) == null
          ? SubtitleLoadPhase.failed
          : SubtitleLoadPhase.ready;
    }
    if (!_isCurrent(generation)) return;
    _previewSubtitles(pending, generation);
    await _attachLateSubtitles(material, pending, generation);
    if (_isCurrent(generation)) {
      if (state.timeline != null) {
        _markOpenTiming('subtitleVisible', pending.clock, generation);
      }
      _markOpenTiming('subtitleSyncSettled', pending.clock, generation);
    }
  }

  Future<void> _attachLateSubtitles(
    LearningMaterial material,
    _ProgressivePreparation pending,
    int generation,
  ) async {
    if (!_isCurrent(generation) ||
        !state.isReady ||
        pending.finalizing ||
        pending.attaching ||
        state.timeline != null) {
      return;
    }
    if (_englishTrack(pending.tracks) == null) {
      state = state.copyWith(subtitlePhase: pending.phase);
      return;
    }
    pending.attaching = true;
    try {
      if (await _applySubtitleTracks(material, pending.tracks, generation) &&
          _isCurrent(generation)) {
        state = state.copyWith(subtitlePhase: SubtitleLoadPhase.ready);
      }
    } catch (_) {
      if (_isCurrent(generation)) {
        state = state.copyWith(subtitlePhase: SubtitleLoadPhase.failed);
      }
    } finally {
      pending.attaching = false;
    }
  }

  Future<void> _prepareLearning(
    ProgressivePlaybackLoader loader,
    LearningMaterial material,
    Future<void> subtitles,
    int generation,
    Stopwatch clock,
  ) async {
    final attempt = ++_learningAttempt;
    bool current() => _isCurrent(generation) && attempt == _learningAttempt;
    try {
      await subtitles;
      if (!current()) return;
      await loader.refreshLearning(material);
      if (current()) {
        state = state.copyWith(learningSyncing: false);
      }
    } catch (_) {
      if (current()) {
        state = state.copyWith(
          learningSyncing: false,
          learningSyncFailed: true,
        );
      }
    } finally {
      if (current()) _markOpenTiming('learningSyncSettled', clock, generation);
    }
  }

  Future<void> retryLearning() async {
    final material = state.material;
    if (material == null ||
        state.learningSyncing ||
        state.subtitlesPending ||
        _closingAccount) {
      return;
    }
    final generation = _openGeneration;
    final loader = await ref.read(materialPlaybackLoaderProvider.future);
    if (!_isCurrent(generation) ||
        loader is! ProgressivePlaybackLoader ||
        state.learningSyncing) {
      return;
    }
    state = state.copyWith(learningSyncing: true, learningSyncFailed: false);
    await _prepareLearning(
      loader,
      material,
      Future<void>.value(),
      generation,
      Stopwatch()..start(),
    );
  }

  Future<void> retrySubtitles() async {
    final material = state.material;
    if (material == null || state.subtitlesPending || _closingAccount) return;
    final generation = _openGeneration;
    final loader = await ref.read(materialPlaybackLoaderProvider.future);
    if (!_isCurrent(generation) ||
        loader is! ProgressivePlaybackLoader ||
        state.subtitlesPending) {
      return;
    }
    final pending = _ProgressivePreparation();
    state = state.copyWith(
      subtitlePhase: SubtitleLoadPhase.readingLocal,
      learningSyncing: true,
      learningSyncFailed: false,
    );
    pending.subtitles = _prepareSubtitles(
      loader,
      material,
      pending,
      generation,
    );
    unawaited(
      _prepareLearning(
        loader,
        material,
        pending.subtitles,
        generation,
        pending.clock,
      ),
    );
    await pending.subtitles;
  }

  void _updatePlayback(PlaybackSnapshot snapshot) {
    // Native media controls can operate directly on AudioEngine. A new
    // play after our pause has settled is explicit user intent; never
    // automatically resume over a subsequent native pause. Preview
    // snapshots are already suppressed by PlayerSessionResources.
    if (_contextualPauseReady &&
        (snapshot.playing ||
            snapshot.processingState == AudioProcessingState.error ||
            snapshot.processingState == AudioProcessingState.completed)) {
      cancelContextualPause();
    }
    if (snapshot.processingState == AudioProcessingState.error &&
        _bundle?.source.uri.scheme == 'https') {
      state = state.copyWith(
        status: PlayerLoadStatus.error,
        playback: snapshot,
        errorMessage: '串流中斷，請重試以繼續播放。',
      );
      return;
    }
    if (state.status != PlayerLoadStatus.error) {
      state = state.copyWith(playback: snapshot, clearError: true);
    }
  }

  /// A temporary study surface borrows only the pause state, not the
  /// source, seek position or LearningSession. Explicit transport actions
  /// and lifecycle exit revoke its permission to resume.
  Future<Object?> beginContextualPause() async {
    if (_contextualPause != null ||
        _learningClip.active ||
        !state.isReady ||
        state.playback == null ||
        _closingAccount) {
      return null;
    }
    final token = _contextualPause = Object();
    final generation = _openGeneration;
    _contextualWasPlaying = _audioEngine.snapshot.playing;
    if (_contextualWasPlaying) {
      await _runAudioCommand(
        _audioEngine.pause,
        persistProgress: true,
        preserveContextualPause: true,
      );
    }
    if (!_isCurrent(generation) ||
        _contextualPause != token ||
        _audioEngine.snapshot.playing ||
        state.errorMessage != null) {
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
    final generation = _openGeneration;
    try {
      await _learningClip.stop(resumePlaying: false);
      if (!_isCurrent(generation) || _contextualPause != token) return;
      await ref.read(speechPlaybackProvider).stopAll();
      if (!_isCurrent(generation) ||
          _contextualPause != token ||
          !authorized()) {
        return;
      }
      if (_contextualWasPlaying &&
          !_audioEngine.snapshot.playing &&
          _audioEngine.snapshot.processingState !=
              AudioProcessingState.completed &&
          _audioEngine.snapshot.processingState != AudioProcessingState.error) {
        await _runAudioCommand(() async {
          if (_contextualPause == token &&
              _isCurrent(generation) &&
              authorized()) {
            await _audioEngine.play();
          }
        }, preserveContextualPause: true);
      }
    } finally {
      if (_contextualPause == token) cancelContextualPause();
    }
  }

  Future<void> togglePlayback() async {
    cancelContextualPause();
    if (_learningClip.active) {
      await stopLearningClip();
      return;
    }
    final playback = state.playback;
    if (!state.isReady || playback == null) return;
    if (playback.playing) {
      await _runAudioCommand(
        _audioEngine.pause,
        persistProgress: true,
        progressReason: 'pause',
      );
    } else {
      await _runAudioCommand(_audioEngine.play);
      if (ref.mounted && state.playback?.playing == true) {
        ref.read(analyticsServiceProvider).record(AnalyticsEvent.playbackStart);
      }
    }
  }

  Future<void> seekTo(
    int positionMs, {
    bool preserveContextualPause = false,
  }) async {
    if (!preserveContextualPause) cancelContextualPause();
    await _learningClip.stop(resumePlaying: false);
    _session?.cancelOneShotPlayback();
    await _runAudioCommand(
      () => _audioEngine.seekTo(Duration(milliseconds: positionMs)),
      persistProgress: true,
      progressReason: 'seek',
      preserveContextualPause: preserveContextualPause,
    );
  }

  Future<void> onLifecycleExit() async {
    if (kDebugMode) {
      PlaybackDiagnostics.eventFor(state.material?.id, 'cancel_requested', {
        'reason': 'lifecycle_exit',
      });
    }
    cancelContextualPause();
    await _learningClip.stop(resumePlaying: false);
    await _resources.onLifecycleExit(_audioEngine.snapshot);
  }

  Future<void> stopLearningClip({bool resumePlaying = true}) =>
      _learningClip.stop(resumePlaying: resumePlaying);

  /// Only the current open material can lend its loaded source. The caller
  /// resolves the validated occurrence immediately before this command.
  Future<bool> playLearningClip(
    String materialId,
    String key,
    TimeRange range, {
    required bool Function() authorized,
    PlaybackTrace? diagnostics,
  }) async {
    if (_learningClip.active ||
        _closingAccount ||
        !state.isReady ||
        state.material?.id != materialId ||
        _session == null ||
        _session?.state.mode == LearningMode.intensive ||
        state.normalVisibility == SubtitleVisibility.hidden ||
        !authorized()) {
      if (kDebugMode) {
        diagnostics?.event('rejected', {'reason': 'player_guard'});
      }
      return false;
    }
    final generation = _openGeneration;
    final session = _session!;
    await ref.read(speechPlaybackProvider).stopAll();
    if (!_isCurrent(generation) ||
        !identical(_session, session) ||
        !authorized() ||
        _session?.state.mode == LearningMode.intensive ||
        state.normalVisibility == SubtitleVisibility.hidden) {
      if (kDebugMode) {
        diagnostics?.event('rejected', {'reason': 'guard_after_speech_stop'});
      }
      return false;
    }
    bool current() => _isCurrent(generation) && identical(_session, session);
    try {
      return await _learningClip.play(
        range,
        isCurrent: current,
        mayStart: authorized,
        diagnostics: diagnostics,
        suspend: (value) {
          _resources.previewSuspended = value;
          session.setPreviewSuspended(value);
          if (!current()) return;
          state = state.copyWith(
            learningClipKey: value ? key : null,
            clearLearningClip: !value,
            playback: value ? state.playback : _audioEngine.snapshot,
          );
        },
      );
    } catch (error) {
      if (kDebugMode) {
        diagnostics?.event('player_error', {
          'type': error.runtimeType.toString(),
        });
      }
      if (current()) state = state.copyWith(errorMessage: '無法播放或恢復原音片段。');
      return false;
    }
  }

  /// Pauses progress recording while another feature temporarily borrows the
  /// shared AudioEngine. The caller must later restore this session.
  Future<PlayerPreviewResume?> suspendForOriginalContext() async {
    await _learningClip.stop(resumePlaying: false);
    final material = state.material;
    if (!state.isReady || material == null || _bundle == null) return null;
    final generation = _openGeneration;
    final snapshot = _audioEngine.snapshot;
    if (snapshot.playing) await _audioEngine.pause();
    await _resources.savePosition(_audioEngine.snapshot);
    await _resources.close(CheckpointState.paused);
    if (!_isCurrent(generation)) return null;
    state = state.copyWith(
      playback: _audioEngine.snapshot,
      clearLearning: true,
    );
    return PlayerPreviewResume(
      material: material,
      positionMs: snapshot.positionMs,
      generation: generation,
    );
  }

  Future<void> resumeAfterOriginalContext(PlayerPreviewResume? resume) async {
    if (resume == null || !_isCurrent(resume.generation)) return;
    try {
      final MaterialPlaybackLoader loader =
          _sharedPlaybackLoader ??
          (await ref.read(materialPlaybackLoaderProvider.future));
      final bundle = await loader.load(resume.material);
      if (!_isCurrent(resume.generation)) {
        await bundle.source.release?.call();
        return;
      }
      await _audioEngine.load(bundle.source);
      if (!_isCurrent(resume.generation)) return;
      await _audioEngine.seekTo(Duration(milliseconds: resume.positionMs));
      _bundle = bundle;
      if (!bundle.isPreview) {
        await _loadBookmarkAnchors(
          resume.material.id,
          bundle.subtitleTracks,
          resume.generation,
        );
      }
      if (!_isCurrent(resume.generation)) return;
      await _createSession(resume.generation);
      final progressRepository = await ref.read(
        progressRepositoryProvider.future,
      );
      if (!_isCurrent(resume.generation)) return;
      await _resources.startProgress(
        recordProgress: !bundle.isPreview,
        audio: _audioEngine,
        repository: progressRepository,
        material: resume.material,
        isCurrent: () => _isCurrent(resume.generation),
        onPlayback: _updatePlayback,
        onPriorityCheckpoint: () {
          final scope = ref.read(accountScopeProvider);
          return _flushProgressToCloud(
            scope.ownerId,
            scope.cloudUid,
            force: true,
          );
        },
        onPeriodicProgressSync: () {
          final scope = ref.read(accountScopeProvider);
          return _flushProgressToCloud(
            scope.ownerId,
            scope.cloudUid,
            periodic: true,
          );
        },
      );
      if (!_isCurrent(resume.generation)) return;
      state = state.copyWith(
        playback: _audioEngine.snapshot,
        learning: _session?.state,
        englishTrack: bundle.englishTrack,
        subtitleTracks: bundle.subtitleTracks,
        timeline: bundle.timeline,
        clearLearning: _session == null,
        clearEnglishTrack: bundle.englishTrack == null,
        isCurrentCueBookmarked: _isBookmarked(
          _session?.state.currentCue,
          state.englishTrack,
        ),
      );
    } catch (_) {
      if (_isCurrent(resume.generation)) {
        state = state.copyWith(errorMessage: '無法恢復原教材播放，請重新開啟教材。');
      }
    }
  }

  Future<void> setSpeed(double speed) =>
      _runAudioCommand(() => _audioEngine.setSpeed(speed));

  Future<void> replay() async {
    final session = _session;
    if (session != null) {
      await _runAudioCommand(
        () => session.replay(preserveLoop: _loopCuePlayback),
        persistProgress: true,
      );
    }
  }

  Future<void> playCue(String cueId) async {
    final session = _session;
    if (session != null) {
      await _runAudioCommand(
        () => session.playCue(
          cueId,
          continuous: _continuousCuePlayback,
          loop: _loopCuePlayback,
        ),
        persistProgress: true,
      );
    }
  }

  Future<void> nextCue() async {
    final session = _session;
    if (session != null) {
      await _runAudioCommand(
        () => session.nextCue(
          continuous: _continuousCuePlayback,
          loop: _loopCuePlayback,
        ),
        persistProgress: true,
      );
    }
  }

  Future<void> previousCue() async {
    final session = _session;
    if (session != null) {
      await _runAudioCommand(
        () => session.previousCue(
          continuous: _continuousCuePlayback,
          loop: _loopCuePlayback,
        ),
        persistProgress: true,
      );
    }
  }

  bool get _continuousCuePlayback =>
      state.learning?.mode != LearningMode.intensive &&
      state.learning?.playbackMode == CuePlaybackMode.continuous;
  bool get _loopCuePlayback =>
      state.learning?.playbackMode == CuePlaybackMode.repeatCue;

  Future<void> setCuePlaybackMode(CuePlaybackMode mode) async {
    final session = _session;
    if (session != null) {
      await _runAudioCommand(() => session.setPlaybackMode(mode));
    }
  }

  Future<void> toggleCueLoop() async {
    final session = _session;
    final loopIsActive = state.playback?.currentLoop != null;
    if (session != null) {
      await _runAudioCommand(() => session.setCueLoopEnabled(!loopIsActive));
      if (!loopIsActive && ref.mounted && state.playback?.currentLoop != null) {
        ref.read(analyticsServiceProvider).record(AnalyticsEvent.cueLoopStart);
      }
    }
  }

  void toggleIntensiveMode() {
    cancelContextualPause();
    if (_learningClip.active) {
      unawaited(
        _learningClip.stop(resumePlaying: false).then((_) {
          if (!_disposed) toggleIntensiveMode();
        }),
      );
      return;
    }
    final session = _session;
    if (session == null) return;
    if (session.state.mode == LearningMode.intensive) {
      unawaited(_runAudioCommand(session.exitIntensive));
    } else {
      session.enterIntensive();
      _syncLearningState(session.state);
      if (session.state.mode == LearningMode.intensive) {
        ref
            .read(analyticsServiceProvider)
            .record(AnalyticsEvent.intensiveModeStart);
      }
    }
  }

  void revealNext() {
    final session = _session;
    if (session == null) return;
    switch (session.state.phase) {
      case IntensivePhase.blindListening:
        session.revealEnglish();
      case IntensivePhase.englishShown:
        session.revealChinese();
      case IntensivePhase.bilingualShown:
        session.resetCue();
    }
    _syncLearningState(session.state);
  }

  void setNormalVisibility(SubtitleVisibility visibility) {
    cancelContextualPause();
    if (_learningClip.active) {
      unawaited(_learningClip.stop(resumePlaying: false));
    }
    final changed = state.normalVisibility != visibility;
    state = state.copyWith(normalVisibility: visibility);
    _session?.setNormalVisibility(visibility);
    if (_session != null) _syncLearningState(_session!.state);
    if (changed) {
      ref.read(analyticsServiceProvider).record(AnalyticsEvent.subtitleToggle);
    }
  }

  Future<void> selectSubtitleTrack(SubtitleTrack track) async {
    final material = state.material;
    if (material == null || track.materialId != material.id) return;
    await _saveSubtitleTrack(track, manual: true);
  }

  Future<AudioImportSource?> pickSubtitle() async {
    try {
      return await ref.read(subtitleFilePickerProvider).pickSubtitle();
    } catch (_) {
      if (ref.mounted) state = state.copyWith(errorMessage: '無法開啟字幕檔案。');
      return null;
    }
  }

  Future<bool> importSubtitle({required AudioImportSource source}) async {
    await _learningClip.stop(resumePlaying: false);
    final material = state.material;
    final generation = _openGeneration;
    if (material == null || !state.isReady) return false;
    try {
      final service = await ref.read(playerSubtitlesProvider.future);
      if (!_isCurrent(generation)) return false;
      final tracks = await service.import(material, source);
      return await _applySubtitleTracks(material, tracks, generation);
    } on SubtitleLanguageDetectionException {
      if (_isCurrent(generation)) {
        state = state.copyWith(errorMessage: '無法判斷字幕語言或雙語格式，請檢查 SRT 內容與檔名。');
      }
      return false;
    } catch (_) {
      if (_isCurrent(generation)) {
        state = state.copyWith(errorMessage: '字幕匯入失敗，請確認 SRT 格式。');
      }
      return false;
    }
  }

  Future<void> setSubtitleOffset(SubtitleTrack track, int offsetMs) async {
    if (offsetMs == track.offsetMs) return;
    await _saveSubtitleTrack(
      track.copyWith(offsetMs: offsetMs),
      manual: track.selectionMode == SubtitleSelectionMode.manual,
    );
  }

  Future<void> toggleBookmark() async {
    final material = state.material;
    final track = state.englishTrack;
    final cue = state.learning?.currentCue;
    if (_closingAccount ||
        _togglingBookmark ||
        state.bookmarkPhase == BookmarkLoadPhase.loading ||
        material == null ||
        track == null ||
        cue == null) {
      return;
    }
    final generation = _openGeneration;
    final key = PlayerBookmarks.key(track, cue);
    _togglingBookmark = true;
    try {
      if (state.bookmarkPhase == BookmarkLoadPhase.failed) {
        await _refreshBookmarkAnchors(
          material.id,
          state.subtitleTracks,
          generation,
          null,
        );
        if (!_isCurrent(generation) ||
            state.bookmarkPhase != BookmarkLoadPhase.ready) {
          return;
        }
      }
      final service = PlayerBookmarks(
        await ref.read(bookmarkRepositoryProvider.future),
      );
      if (!_isCurrent(generation) ||
          !identical(state.englishTrack, track) ||
          state.bookmarkPhase != BookmarkLoadPhase.ready) {
        return;
      }
      final attempt = _bookmarkAttempt;
      final saved = await service.toggle(material, track, cue, _bookmarks[key]);
      if (!_isCurrent(generation)) return;
      if (attempt != _bookmarkAttempt) {
        ref.invalidate(bookmarkListViewModelProvider);
        await _refreshBookmarkAnchors(
          material.id,
          state.subtitleTracks,
          generation,
          null,
        );
        return;
      }
      _bookmarks = Map.unmodifiable({
        for (final entry in _bookmarks.entries)
          if (entry.key != key) entry.key: entry.value,
        key: ?saved,
      });
      ref.invalidate(bookmarkListViewModelProvider);
      state = state.copyWith(
        isCurrentCueBookmarked: _isBookmarked(
          state.learning?.currentCue,
          state.englishTrack,
        ),
        clearError: true,
      );
    } catch (_) {
      if (_isCurrent(generation)) {
        state = state.copyWith(errorMessage: '收藏儲存失敗，請重試。');
      }
    } finally {
      _togglingBookmark = false;
    }
  }

  Future<void> _saveSubtitleTrack(
    SubtitleTrack track, {
    required bool manual,
  }) async {
    await _learningClip.stop(resumePlaying: false);
    final generation = _openGeneration;
    final material = state.material;
    if (material == null || !state.isReady) return;
    try {
      final service = await ref.read(playerSubtitlesProvider.future);
      if (!_isCurrent(generation)) return;
      final tracks = await service.save(track, manual: manual);
      await _applySubtitleTracks(material, tracks, generation);
    } catch (_) {
      if (_isCurrent(generation)) {
        state = state.copyWith(errorMessage: '字幕設定儲存失敗');
      }
    }
  }

  Future<bool> _applySubtitleTracks(
    LearningMaterial material,
    List<SubtitleTrack> tracks,
    int generation,
  ) async {
    final current = _bundle;
    if (!_isCurrent(generation) || current == null) return false;
    final wasIntensive = _session?.state.mode == LearningMode.intensive;
    final bundle = MaterialPlaybackBundle(
      material: material,
      source: current.source,
      subtitleTracks: tracks,
    );
    unawaited(_refreshBookmarkAnchors(material.id, tracks, generation, null));
    if (!_isCurrent(generation)) return false;
    _bundle = bundle;
    await _createSession(generation, wasIntensive: wasIntensive);
    if (!_isCurrent(generation) || !identical(_bundle, bundle)) return false;
    state = state.copyWith(
      learning: _session?.state,
      englishTrack: bundle.englishTrack,
      subtitleTracks: tracks,
      timeline: bundle.timeline,
      clearLearning: _session == null,
      clearEnglishTrack: bundle.englishTrack == null,
      isCurrentCueBookmarked: _isBookmarked(
        _session?.state.currentCue,
        bundle.englishTrack,
      ),
    );
    return true;
  }

  Future<void> _createSession(
    int generation, {
    bool wasIntensive = false,
  }) async {
    await _resources.closeLearning();
    if (!_isCurrent(generation)) return;
    final bundle = _bundle;
    final english = bundle?.englishTrack;
    if (bundle == null || english == null) return;
    final session = _sessionFactory.create(
      englishTrack: english,
      chineseTrack: bundle.chineseTrack,
      timeline: bundle.timeline,
      normalVisibility: state.normalVisibility,
    );
    if (wasIntensive) session.enterIntensive();
    _resources.attachLearning(session, _syncLearningState);
  }

  void _syncLearningState(LearningSessionState learning) {
    if (_disposed || !state.isReady) return;
    state = state.copyWith(
      learning: learning,
      clearLearning: false,
      isCurrentCueBookmarked: _isBookmarked(
        learning.currentCue,
        state.englishTrack,
      ),
    );
  }

  Future<void> _persistDuration(
    LearningMaterial material,
    int durationMs,
    int generation,
    PlaybackTrace? trace,
  ) async {
    try {
      await traceStartupStage(trace, 'duration_metadata_save', () async {
        final materials = await ref.read(materialRepositoryProvider.future);
        if (!_isCurrent(generation)) return;
        await materials.saveDuration(
          materialId: material.id,
          durationMs: durationMs,
        );
        if (_isCurrent(generation)) ref.invalidate(libraryViewModelProvider);
      });
    } catch (_) {
      // Metadata can be refreshed on the next open.
    }
  }

  Future<void> _refreshBookmarkAnchors(
    String materialId,
    List<SubtitleTrack> tracks,
    int generation,
    PlaybackTrace? trace,
  ) async {
    if (!_isCurrent(generation)) return;
    final attempt = ++_bookmarkAttempt;
    bool current() => _isCurrent(generation) && attempt == _bookmarkAttempt;
    state = state.copyWith(bookmarkPhase: BookmarkLoadPhase.loading);
    try {
      final bookmarks = await traceStartupStage(
        trace,
        'bookmark_load',
        () async {
          final service = PlayerBookmarks(
            await ref.read(bookmarkRepositoryProvider.future),
          );
          if (!current()) return const <(String, int, String), Bookmark>{};
          return service.load(materialId, tracks);
        },
      );
      if (!current()) return;
      _bookmarks = bookmarks;
      state = state.copyWith(
        bookmarkPhase: BookmarkLoadPhase.ready,
        isCurrentCueBookmarked: _isBookmarked(
          state.learning?.currentCue,
          state.englishTrack,
        ),
      );
    } catch (_) {
      if (current()) {
        state = state.copyWith(bookmarkPhase: BookmarkLoadPhase.failed);
      }
    }
  }

  Future<void> _loadBookmarkAnchors(
    String materialId,
    List<SubtitleTrack> tracks,
    int generation,
  ) async {
    await _refreshBookmarkAnchors(materialId, tracks, generation, null);
  }

  bool _isBookmarked(SubtitleCue? cue, SubtitleTrack? track) =>
      cue != null &&
      track != null &&
      _bookmarks.containsKey(PlayerBookmarks.key(track, cue));

  Future<void> _runAudioCommand(
    Future<void> Function() command, {
    bool persistProgress = false,
    String progressReason = 'seek',
    bool preserveContextualPause = false,
  }) async {
    if (!preserveContextualPause) cancelContextualPause();
    final generation = _openGeneration;
    if (_closingAccount || !state.isReady) return;
    await _learningClip.stop(resumePlaying: false);
    if (!_isCurrent(generation)) return;
    try {
      await command();
      if (!_isCurrent(generation)) return;
      state = state.copyWith(playback: _audioEngine.snapshot, clearError: true);
      if (persistProgress) {
        await _resources.savePosition(
          _audioEngine.snapshot,
          reason: progressReason,
        );
      }
    } catch (_) {
      if (_isCurrent(generation)) {
        state = state.copyWith(errorMessage: '播放操作失敗，請重試。');
      }
    }
  }

  Future<void> _flushProgressToCloud(
    String ownerId,
    String cloudUid, {
    bool force = false,
    bool periodic = false,
  }) async {
    if (!ref.mounted) return;
    try {
      final runtime = await ref.read(firebaseSyncRuntimeProvider.future);
      if (!ref.mounted ||
          runtime == null ||
          runtime.scopeId != ownerId ||
          runtime.uid != cloudUid) {
        return;
      }
      await runtime.syncProgress(force: force, periodic: periodic);
    } catch (_) {
      // The durable local progress outbox remains queued for the next poll.
    }
  }

  /// Finish pending progress on the current account, then unload its media.
  Future<void> closeForAccountChange() => _closeSession('account_changed');

  /// Save the current position before a Newsroom recording takes the engine.
  Future<void> closeForPractice() => _closeSession('practice');

  Future<void> _closeSession(String reason) async {
    _cancelStartupTrace(reason);
    cancelContextualPause();
    _closingAccount = true;
    _openGeneration++;
    if (!_disposed && ref.mounted) state = const PlayerViewState();
    await _learningClip.stop(resumePlaying: false);
    try {
      await Future.wait([_releaseSession(), _audioEngine.unload()]);
    } finally {
      if (!_disposed && ref.mounted) state = const PlayerViewState();
      _closingAccount = false;
    }
  }

  Future<void> _releaseSession({
    CheckpointState finalProgressState = CheckpointState.paused,
  }) async {
    _bundle = null;
    _bookmarks = const {};
    await _resources.close(finalProgressState);
  }

  Future<void> _disposeResources() async {
    _cancelStartupTrace('disposed');
    cancelContextualPause();
    _disposed = true;
    _openGeneration++;
    await _learningClip.stop(resumePlaying: false);
    await _releaseSession(finalProgressState: CheckpointState.paused);
  }

  void _cancelStartupTrace(String reason) {
    if (kDebugMode) {
      _startupTrace?.event('startup_cancelled', {'reason': reason});
      _startupTrace?.close();
      _startupTrace = null;
    }
  }

  bool _isCurrent(int generation) =>
      !_disposed && !_closingAccount && generation == _openGeneration;

  void _ensureUsable() {
    if (_disposed) throw StateError('PlayerViewModel has been disposed.');
  }
}

final class _ProgressivePreparation {
  _ProgressivePreparation({Stopwatch? clock, this.diagnostics})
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

final playerViewModelProvider =
    NotifierProvider.autoDispose<PlayerViewModel, PlayerViewState>(
      PlayerViewModel.new,
    );
