import 'dart:async';

import '../../../core/diagnostics/playback_diagnostics.dart';
import '../../../core/files/audio_import_source.dart';
import '../../bookmarks/domain/bookmark.dart';
import '../../bookmarks/domain/bookmark_repository.dart';
import '../../learning/domain/learning_session.dart';
import '../../library/domain/material_repository.dart';
import '../../subtitles/domain/subtitle_models.dart';
import '../../subtitles/services/subtitle_import_service.dart';
import '../player_view_state.dart';
import 'learning_clip_playback.dart';
import 'material_playback_loader.dart';
import 'player_bookmarks.dart';
import 'player_session_resources.dart';
import 'player_subtitles.dart';

/// Owns subtitle track selection/import/offset mutations and bookmark index
/// synchronization for the currently loaded material.
final class PlayerTrackBookmarkCoordinator {
  PlayerTrackBookmarkCoordinator({
    required this.learningClip,
    required this.resources,
    required this.readState,
    required this.writeState,
    required this.readBundle,
    required this.writeBundle,
    required this.isCurrent,
    required this.openGeneration,
    required this.isClosingAccount,
    required this.readSubtitlesService,
    required this.readBookmarkRepository,
    required this.invalidateBookmarkList,
    required this.createSession,
  });

  final LearningClipPlayback learningClip;
  final PlayerSessionResources resources;
  final PlayerViewState Function() readState;
  final void Function(PlayerViewState) writeState;
  final MaterialPlaybackBundle? Function() readBundle;
  final void Function(MaterialPlaybackBundle?) writeBundle;
  final bool Function(int generation) isCurrent;
  final int Function() openGeneration;
  final bool Function() isClosingAccount;
  final Future<PlayerSubtitles> Function() readSubtitlesService;
  final Future<BookmarkRepository> Function() readBookmarkRepository;
  final void Function() invalidateBookmarkList;
  final Future<void> Function(int generation, {bool wasIntensive}) createSession;

  PlayerBookmarkIndex _bookmarks = const {};
  bool _togglingBookmark = false;
  int _bookmarkAttempt = 0;

  void clear() {
    _bookmarks = const {};
  }

  bool isBookmarked(SubtitleCue? cue, SubtitleTrack? track) =>
      cue != null &&
      track != null &&
      _bookmarks.containsKey(PlayerBookmarks.key(track, cue));

  Future<void> selectSubtitleTrack(SubtitleTrack track) async {
    final material = readState().material;
    if (material == null || track.materialId != material.id) return;
    await saveSubtitleTrack(track, manual: true);
  }

  Future<bool> importSubtitle({required AudioImportSource source}) async {
    await learningClip.stop(resumePlaying: false);
    final state = readState();
    final material = state.material;
    final generation = openGeneration();
    if (material == null || !state.isReady) return false;
    try {
      final service = await readSubtitlesService();
      if (!isCurrent(generation)) return false;
      final tracks = await service.import(material, source);
      return await applySubtitleTracks(material, tracks, generation);
    } on SubtitleLanguageDetectionException {
      if (isCurrent(generation)) {
        writeState(
          readState().copyWith(errorMessage: '無法判斷字幕語言或雙語格式，請檢查 SRT 內容與檔名。'),
        );
      }
      return false;
    } catch (_) {
      if (isCurrent(generation)) {
        writeState(readState().copyWith(errorMessage: '字幕匯入失敗，請確認 SRT 格式。'));
      }
      return false;
    }
  }

  Future<void> setSubtitleOffset(SubtitleTrack track, int offsetMs) async {
    if (offsetMs == track.offsetMs) return;
    await saveSubtitleTrack(
      track.copyWith(offsetMs: offsetMs),
      manual: track.selectionMode == SubtitleSelectionMode.manual,
    );
  }

  Future<void> saveSubtitleTrack(
    SubtitleTrack track, {
    required bool manual,
  }) async {
    await learningClip.stop(resumePlaying: false);
    final generation = openGeneration();
    final state = readState();
    final material = state.material;
    if (material == null || !state.isReady) return;
    try {
      final service = await readSubtitlesService();
      if (!isCurrent(generation)) return;
      final tracks = await service.save(track, manual: manual);
      await applySubtitleTracks(material, tracks, generation);
    } catch (_) {
      if (isCurrent(generation)) {
        writeState(readState().copyWith(errorMessage: '字幕設定儲存失敗'));
      }
    }
  }

  Future<bool> applySubtitleTracks(
    LearningMaterial material,
    List<SubtitleTrack> tracks,
    int generation,
  ) async {
    final current = readBundle();
    if (!isCurrent(generation) || current == null) return false;
    final wasIntensive = resources.learning?.state.mode == LearningMode.intensive;
    final bundle = MaterialPlaybackBundle(
      material: material,
      source: current.source,
      subtitleTracks: tracks,
    );
    unawaited(refreshBookmarkAnchors(material.id, tracks, generation, null));
    if (!isCurrent(generation)) return false;
    writeBundle(bundle);
    await createSession(generation, wasIntensive: wasIntensive);
    if (!isCurrent(generation) || !identical(readBundle(), bundle)) {
      return false;
    }
    writeState(
      readState().copyWith(
        learning: resources.learning?.state,
        englishTrack: bundle.englishTrack,
        subtitleTracks: tracks,
        timeline: bundle.timeline,
        clearLearning: resources.learning == null,
        clearEnglishTrack: bundle.englishTrack == null,
        isCurrentCueBookmarked: isBookmarked(
          resources.learning?.state.currentCue,
          bundle.englishTrack,
        ),
      ),
    );
    return true;
  }

  Future<void> toggleBookmark() async {
    final state = readState();
    final material = state.material;
    final track = state.englishTrack;
    final cue = state.learning?.currentCue;
    if (isClosingAccount() ||
        _togglingBookmark ||
        state.bookmarkPhase == BookmarkLoadPhase.loading ||
        material == null ||
        track == null ||
        cue == null) {
      return;
    }
    final generation = openGeneration();
    final key = PlayerBookmarks.key(track, cue);
    _togglingBookmark = true;
    try {
      if (readState().bookmarkPhase == BookmarkLoadPhase.failed) {
        await refreshBookmarkAnchors(
          material.id,
          readState().subtitleTracks,
          generation,
          null,
        );
        if (!isCurrent(generation) ||
            readState().bookmarkPhase != BookmarkLoadPhase.ready) {
          return;
        }
      }
      final service = PlayerBookmarks(await readBookmarkRepository());
      if (!isCurrent(generation) ||
          !identical(readState().englishTrack, track) ||
          readState().bookmarkPhase != BookmarkLoadPhase.ready) {
        return;
      }
      final attempt = _bookmarkAttempt;
      final saved = await service.toggle(material, track, cue, _bookmarks[key]);
      if (!isCurrent(generation)) return;
      if (attempt != _bookmarkAttempt) {
        invalidateBookmarkList();
        await refreshBookmarkAnchors(
          material.id,
          readState().subtitleTracks,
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
      invalidateBookmarkList();
      final next = readState();
      writeState(
        next.copyWith(
          isCurrentCueBookmarked: isBookmarked(
            next.learning?.currentCue,
            next.englishTrack,
          ),
          clearError: true,
        ),
      );
    } catch (_) {
      if (isCurrent(generation)) {
        writeState(readState().copyWith(errorMessage: '收藏儲存失敗，請重試。'));
      }
    } finally {
      _togglingBookmark = false;
    }
  }

  Future<void> refreshBookmarkAnchors(
    String materialId,
    List<SubtitleTrack> tracks,
    int generation,
    PlaybackTrace? trace,
  ) async {
    if (!isCurrent(generation)) return;
    final attempt = ++_bookmarkAttempt;
    bool current() => isCurrent(generation) && attempt == _bookmarkAttempt;
    writeState(readState().copyWith(bookmarkPhase: BookmarkLoadPhase.loading));
    try {
      final bookmarks = await traceStartupStage(
        trace,
        'bookmark_load',
        () async {
          final service = PlayerBookmarks(await readBookmarkRepository());
          if (!current()) return const <(String, int, String), Bookmark>{};
          return service.load(materialId, tracks);
        },
      );
      if (!current()) return;
      _bookmarks = bookmarks;
      final next = readState();
      writeState(
        next.copyWith(
          bookmarkPhase: BookmarkLoadPhase.ready,
          isCurrentCueBookmarked: isBookmarked(
            next.learning?.currentCue,
            next.englishTrack,
          ),
        ),
      );
    } catch (_) {
      if (current()) {
        writeState(
          readState().copyWith(bookmarkPhase: BookmarkLoadPhase.failed),
        );
      }
    }
  }
}
