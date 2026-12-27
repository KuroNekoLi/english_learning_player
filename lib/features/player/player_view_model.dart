import 'dart:async';

import 'package:flutter/foundation.dart' show kDebugMode;
import 'package:flutter/widgets.dart'
    show AppLifecycleListener, AppLifecycleState;
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/account/account_scope_providers.dart';
import '../../core/analytics/analytics_service.dart';
import '../../core/audio/audio_engine.dart';
import '../../core/audio/audio_engine_provider.dart';
import '../../core/audio/audio_media_session_provider.dart';
import '../../core/audio/player_preview_session_port.dart';
import '../../core/audio/speech_playback.dart';
import '../../core/diagnostics/playback_diagnostics.dart';
import '../../core/files/audio_import_source.dart';
import '../../core/sync/progress_policy.dart';
import '../bookmarks/bookmark_dependencies.dart';
import '../bookmarks/bookmark_list_view_model.dart';
import '../learning/domain/learning_session.dart';
import '../learning/learning_session_provider.dart';
import '../library/domain/material_repository.dart';
import '../library/library_dependencies.dart';
import '../library/library_view_model.dart';
import '../progress/progress_dependencies.dart';
import '../subtitles/domain/subtitle_models.dart';
import '../subtitles/subtitle_dependencies.dart';
import '../sync/firebase_sync_dependencies.dart';
import 'playback_prewarm_provider.dart';
import 'player_dependencies.dart';
import 'player_view_state.dart';
import 'services/learning_clip_playback.dart';
import 'services/material_playback_loader.dart';
import 'services/player_interruption_coordinator.dart';
import 'services/player_open_coordinator.dart';
import 'services/player_session_resources.dart';
import 'services/player_track_bookmark_coordinator.dart';

export 'player_view_state.dart';
export 'services/player_interruption_coordinator.dart' show PlayerPreviewResume;

final class PlayerViewModel extends Notifier<PlayerViewState> {
  late AudioEngine _audioEngine;
  late LearningClipPlayback _learningClip;
  late LearningSessionFactory _sessionFactory;
  late PlayerOpenCoordinator _opener;
  late PlayerInterruptionCoordinator _interruptions;
  late PlayerTrackBookmarkCoordinator _tracks;

  final _resources = PlayerSessionResources();
  LearningSession? get _session => _resources.learning;
  MaterialPlaybackBundle? _bundle;
  MaterialPlaybackLoader? _sharedPlaybackLoader;
  int _openGeneration = 0;
  int _cloudConsentEpoch = 0;
  PlaybackTrace? _startupTrace;
  bool _disposed = false;
  bool _closingAccount = false;

  @override
  PlayerViewState build() {
    _audioEngine = ref.watch(audioEngineProvider);
    _learningClip = LearningClipPlayback(_audioEngine);
    _sessionFactory = ref.watch(learningSessionFactoryProvider);
    _interruptions = PlayerInterruptionCoordinator(
      audioEngine: _audioEngine,
      learningClip: _learningClip,
      resources: _resources,
      readState: () => state,
      writeState: (next) => state = next,
      isCurrent: _isCurrent,
      openGeneration: () => _openGeneration,
      isClosingAccount: () => _closingAccount,
      stopSpeech: () => ref.read(speechPlaybackProvider).stopAll(),
      runAudioCommand: _runAudioCommand,
    );
    _tracks = PlayerTrackBookmarkCoordinator(
      learningClip: _learningClip,
      resources: _resources,
      readState: () => state,
      writeState: (next) => state = next,
      readBundle: () => _bundle,
      writeBundle: (bundle) => _bundle = bundle,
      isCurrent: _isCurrent,
      openGeneration: () => _openGeneration,
      isClosingAccount: () => _closingAccount,
      readSubtitlesService: () => ref.read(playerSubtitlesProvider.future),
      readBookmarkRepository: () => ref.read(bookmarkRepositoryProvider.future),
      invalidateBookmarkList: () => ref.invalidate(bookmarkListViewModelProvider),
      createSession: _createSession,
    );
    _opener = PlayerOpenCoordinator(
      audioEngine: _audioEngine,
      resources: _resources,
      readState: () => state,
      writeState: (next) => state = next,
      readBundle: () => _bundle,
      writeBundle: (bundle) => _bundle = bundle,
      isCurrent: _isCurrent,
      cloudConsentEpoch: () => _cloudConsentEpoch,
      sourceOpenBudget: () => ref.read(playerSourceOpenBudgetProvider),
      remoteResumeBudget: () => ref.read(playerRemoteResumeBudgetProvider),
      readMediaSession: () => ref.read(audioMediaSessionProvider.future),
      readProgressRepository: () => ref.read(progressRepositoryProvider.future),
      releaseSession: _releaseSession,
      revokeStartup: _revokeStartup,
      createSession: _createSession,
      applySubtitleTracks: _tracks.applySubtitleTracks,
      refreshBookmarkAnchors: _tracks.refreshBookmarkAnchors,
      persistDuration: _persistDuration,
      onPlayback: _updatePlayback,
      onFlushProgress: _flushProgressToCloud,
      onRecordMaterialOpen: () =>
          ref.read(analyticsServiceProvider).record(AnalyticsEvent.materialOpen),
      runAudioCommand: _runAudioCommand,
      isBookmarked: _tracks.isBookmarked,
    );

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
    if (_isSameActiveMaterial(material, initialCueId, initialSubtitleMs)) {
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
    if (_isSameActiveMaterial(material, initialCueId, initialSubtitleMs) &&
        state.isReady) {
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
    final started = Stopwatch()..start();
    PlaybackTrace? trace;
    if (kDebugMode) {
      _cancelStartupTrace('superseded');
      trace = _startupTrace = PlaybackDiagnostics.beginStartup(
        materialId: material.id,
        title: material.title,
        generation: generation,
      );
    }
    try {
      await _opener.openMaterial(
        material: material,
        scope: (ownerId: scope.ownerId, cloudUid: scope.cloudUid),
        generation: generation,
        consentEpoch: consentEpoch,
        resolveLoader: () async =>
            playbackLoader ??
            await ref.read(materialPlaybackLoaderProvider.future),
        trace: trace,
        started: started,
        initialCueId: initialCueId,
        initialSubtitleMs: initialSubtitleMs,
        autoplay: autoplay,
      );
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

  bool _isSameActiveMaterial(
    LearningMaterial material,
    String? initialCueId,
    int? initialSubtitleMs,
  ) =>
      (state.isReady || state.isLoading) &&
      state.material?.id == material.id &&
      state.material?.ownerId == material.ownerId &&
      state.material?.audioSha256 == material.audioSha256 &&
      initialCueId == null &&
      initialSubtitleMs == null;

  /// Revoking cloud synchronization must not unload an offline file/blob.
  Future<void> onCloudSyncDisabled() async {
    ++_cloudConsentEpoch;
    if (_bundle?.source.isLocal == false) {
      await closeForAccountChange();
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
    await _opener.prepareLearning(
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
    final pending = ProgressiveSubtitlePreparation();
    state = state.copyWith(
      subtitlePhase: SubtitleLoadPhase.readingLocal,
      learningSyncing: true,
      learningSyncFailed: false,
    );
    pending.subtitles = _opener.prepareSubtitles(
      loader,
      material,
      pending,
      generation,
    );
    unawaited(
      _opener.prepareLearning(
        loader,
        material,
        pending.subtitles,
        generation,
        pending.clock,
      ),
    );
    await pending.subtitles;
  }

  Future<Object?> beginContextualPause() =>
      _interruptions.beginContextualPause();

  void cancelContextualPause() => _interruptions.cancelContextualPause();

  Future<void> endContextualPause(
    Object token, {
    required bool Function() authorized,
  }) => _interruptions.endContextualPause(token, authorized: authorized);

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
      _interruptions.stopLearningClip(resumePlaying: resumePlaying);

  Future<bool> playLearningClip(
    String materialId,
    String key,
    TimeRange range, {
    required bool Function() authorized,
    PlaybackTrace? diagnostics,
  }) => _interruptions.playLearningClip(
    materialId,
    key,
    range,
    authorized: authorized,
    diagnostics: diagnostics,
  );

  Future<PlayerPreviewResume?> suspendForOriginalContext() =>
      _interruptions.suspendForOriginalContext(bundle: _bundle);

  Future<void> resumeAfterOriginalContext(PlayerSuspensionHandle? handle) =>
      _interruptions.resumeAfterOriginalContext(
        handle,
        resolveLoader: () async =>
            _sharedPlaybackLoader ??
            await ref.read(materialPlaybackLoaderProvider.future),
        setBundle: (bundle) => _bundle = bundle,
        loadBookmarks: (materialId, tracks, generation) =>
            _tracks.refreshBookmarkAnchors(materialId, tracks, generation, null),
        createSession: _createSession,
        readProgressRepository: () => ref.read(progressRepositoryProvider.future),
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
        isBookmarked: _tracks.isBookmarked,
      );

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

  Future<void> selectSubtitleTrack(SubtitleTrack track) =>
      _tracks.selectSubtitleTrack(track);

  Future<AudioImportSource?> pickSubtitle() async {
    try {
      return await ref.read(subtitleFilePickerProvider).pickSubtitle();
    } catch (_) {
      if (ref.mounted) state = state.copyWith(errorMessage: '無法開啟字幕檔案。');
      return null;
    }
  }

  Future<bool> importSubtitle({required AudioImportSource source}) =>
      _tracks.importSubtitle(source: source);

  Future<void> setSubtitleOffset(SubtitleTrack track, int offsetMs) =>
      _tracks.setSubtitleOffset(track, offsetMs);

  Future<void> toggleBookmark() => _tracks.toggleBookmark();

  Future<void> closeForAccountChange() => _closeSession('account_changed');

  Future<void> closeForPractice() => _closeSession('practice');

  Future<void> _revokeStartup(LearningMaterial material, int generation) async {
    if (!_isCurrent(generation)) return;
    cancelContextualPause();
    _closingAccount = true;
    ++_openGeneration;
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

  void _updatePlayback(PlaybackSnapshot snapshot) {
    if (_interruptions.contextualPauseReady &&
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
      isCurrentCueBookmarked: _tracks.isBookmarked(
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
    _tracks.clear();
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

final playerViewModelProvider =
    NotifierProvider.autoDispose<PlayerViewModel, PlayerViewState>(
      PlayerViewModel.new,
    );
