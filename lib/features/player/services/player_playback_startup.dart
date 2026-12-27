import 'dart:async';

import '../../../core/audio/audio_engine.dart';
import '../../../core/diagnostics/playback_diagnostics.dart';
import '../../../core/audio/audio_media_session_port.dart';
import '../../progress/domain/progress_repository.dart';
import 'material_playback_loader.dart';

/// Prepares an audio source and its resume position for a playback session.
final class PlayerPlaybackStartup {
  const PlayerPlaybackStartup(this._audio);

  final AudioEngine _audio;

  Future<ProgressRepository?> prepare(
    MaterialPlaybackBundle bundle, {
    required Future<AudioMediaSessionPort> Function() mediaSession,
    required Future<ProgressRepository> Function() progressRepository,
    required bool restorePosition,
    required bool Function() isCurrent,
    Future<void> Function()? beforeResume,
    PlaybackTrace? diagnostics,
  }) async {
    await traceStartupStage(
      diagnostics,
      'audio_engine_load',
      () => _audio.load(bundle.source),
    );
    if (!isCurrent()) return null;
    if (beforeResume != null) {
      await traceStartupStage(diagnostics, 'remote_resume_wait', beforeResume);
    }
    if (!isCurrent()) return null;
    final repository = await traceStartupStage(
      diagnostics,
      'progress_repository',
      progressRepository,
    );
    if (!isCurrent()) return null;
    if (restorePosition) {
      final positionMs =
          await traceStartupStage(
            diagnostics,
            'local_resume_read',
            () => repository.resumePosition(bundle.material.id),
          ) ??
          0;
      if (!isCurrent()) return null;
      if (positionMs > 0) {
        await traceStartupStage(
          diagnostics,
          'resume_seek',
          () => _audio.seekTo(Duration(milliseconds: positionMs)),
        );
      }
    }
    if (!isCurrent()) return null;
    // OS notification / control-center metadata is optional. A slow
    // platform bridge must never block the authorized foreground source.
    unawaited(
      _publishMediaSession(bundle, mediaSession, isCurrent, diagnostics),
    );
    return isCurrent() ? repository : null;
  }

  Future<void> _publishMediaSession(
    MaterialPlaybackBundle bundle,
    Future<AudioMediaSessionPort> Function() mediaSession,
    bool Function() isCurrent,
    PlaybackTrace? diagnostics,
  ) async {
    try {
      final media = await traceStartupStage(
        diagnostics,
        'media_session_provider',
        mediaSession,
      );
      if (!isCurrent()) return;
      await traceStartupStage(
        diagnostics,
        'media_session_publish',
        () => media.publishMediaItem(
          id: bundle.material.id,
          title: bundle.material.title,
          durationMs: _audio.snapshot.durationMs,
        ),
      );
    } catch (_) {
      // A platform media session failure cannot block foreground playback.
    }
    if (!isCurrent()) return;
  }
}
