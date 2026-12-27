import '../../core/audio/audio_engine.dart';
import '../learning/domain/learning_session.dart';
import '../library/domain/material_repository.dart';
import '../subtitles/domain/subtitle_models.dart';
import '../subtitles/domain/subtitle_timeline.dart';

enum PlayerLoadStatus { idle, loading, ready, error }

enum BookmarkLoadPhase { loading, ready, failed }

/// Subtitle availability is independent of audio transport readiness.
enum SubtitleLoadPhase {
  readingLocal,
  checkingCloud,
  downloading,
  ready,
  empty,
  failed,
}

final class PlayerViewState {
  const PlayerViewState({
    this.status = PlayerLoadStatus.idle,
    this.material,
    this.playback,
    this.learning,
    this.timeline,
    this.normalVisibility = SubtitleVisibility.bilingual,
    this.englishTrack,
    this.subtitleTracks = const [],
    this.errorMessage,
    this.isCurrentCueBookmarked = false,
    this.bookmarkPhase = BookmarkLoadPhase.ready,
    this.learningClipKey,
    this.subtitlePhase = SubtitleLoadPhase.readingLocal,
    this.learningSyncing = false,
    this.learningSyncFailed = false,
    this.openTimingsMs = const {},
  });

  final PlayerLoadStatus status;
  final LearningMaterial? material;
  final PlaybackSnapshot? playback;
  final LearningSessionState? learning;
  final SubtitleTimeline? timeline;
  final SubtitleVisibility normalVisibility;
  final SubtitleTrack? englishTrack;
  final List<SubtitleTrack> subtitleTracks;
  final String? errorMessage;
  final bool isCurrentCueBookmarked;
  final BookmarkLoadPhase bookmarkPhase;
  final String? learningClipKey;
  final SubtitleLoadPhase subtitlePhase;
  final bool learningSyncing, learningSyncFailed;
  final Map<String, int> openTimingsMs;

  bool get subtitlesPending =>
      subtitlePhase == SubtitleLoadPhase.readingLocal ||
      subtitlePhase == SubtitleLoadPhase.checkingCloud ||
      subtitlePhase == SubtitleLoadPhase.downloading;

  bool get isLoading => status == PlayerLoadStatus.loading;
  bool get isReady => status == PlayerLoadStatus.ready;

  PlayerViewState copyWith({
    PlayerLoadStatus? status,
    LearningMaterial? material,
    PlaybackSnapshot? playback,
    LearningSessionState? learning,
    SubtitleTimeline? timeline,
    SubtitleVisibility? normalVisibility,
    SubtitleTrack? englishTrack,
    List<SubtitleTrack>? subtitleTracks,
    String? errorMessage,
    bool clearLearning = false,
    bool clearEnglishTrack = false,
    bool clearError = false,
    bool? isCurrentCueBookmarked,
    BookmarkLoadPhase? bookmarkPhase,
    String? learningClipKey,
    bool clearLearningClip = false,
    SubtitleLoadPhase? subtitlePhase,
    bool? learningSyncing,
    bool? learningSyncFailed,
    Map<String, int>? openTimingsMs,
  }) => PlayerViewState(
    status: status ?? this.status,
    subtitlePhase: subtitlePhase ?? this.subtitlePhase,
    learningSyncing: learningSyncing ?? this.learningSyncing,
    learningSyncFailed: learningSyncFailed ?? this.learningSyncFailed,
    openTimingsMs: openTimingsMs ?? this.openTimingsMs,
    learningClipKey: clearLearningClip
        ? null
        : learningClipKey ?? this.learningClipKey,
    material: material ?? this.material,
    playback: playback ?? this.playback,
    learning: clearLearning ? null : learning ?? this.learning,
    timeline: clearEnglishTrack ? null : timeline ?? this.timeline,
    normalVisibility: normalVisibility ?? this.normalVisibility,
    englishTrack: clearEnglishTrack ? null : englishTrack ?? this.englishTrack,
    subtitleTracks: subtitleTracks ?? this.subtitleTracks,
    errorMessage: clearError ? null : errorMessage ?? this.errorMessage,
    bookmarkPhase: bookmarkPhase ?? this.bookmarkPhase,
    isCurrentCueBookmarked:
        isCurrentCueBookmarked ?? this.isCurrentCueBookmarked,
  );
}
