import '../../../core/audio/audio_engine.dart';
import '../../../core/account/account_scope.dart';
import '../../../core/files/media_store.dart';
import '../../../core/sync/sync_contracts.dart';
import '../../library/domain/material_repository.dart';
import '../../subtitles/domain/subtitle_models.dart';
import '../../subtitles/domain/subtitle_timeline.dart';

abstract interface class MaterialPlaybackLoader {
  Future<MaterialPlaybackBundle> load(LearningMaterial material);
}

/// Independent resources for the workspace. Legacy callers can still load a
/// complete bundle via MaterialPlaybackLoader.
abstract interface class ProgressivePlaybackLoader
    implements MaterialPlaybackLoader {
  Future<List<SubtitleTrack>> readSubtitles(LearningMaterial material);
  Future<void> refreshSubtitles(
    LearningMaterial material, {
    required void Function() onDownload,
  });
  Future<MediaSource> openAudio(LearningMaterial material);
  Future<void> refreshProgress(LearningMaterial material);
  Future<void> refreshLearning(LearningMaterial material);
}

final class MaterialPlaybackBundle {
  MaterialPlaybackBundle({
    required this.material,
    required this.source,
    required List<SubtitleTrack> subtitleTracks,
    this.isPreview = false,
  }) : subtitleTracks = List.unmodifiable(subtitleTracks);

  final LearningMaterial material;
  final MediaSource source;
  final List<SubtitleTrack> subtitleTracks;

  /// A self-contained audition that does not belong to the learner's library.
  final bool isPreview;

  late final SubtitleTimeline? timeline = switch (englishTrack) {
    final english? => SubtitleTimeline(english, chineseTrack),
    null => null,
  };

  SubtitleTrack? get englishTrack => _selectedTrack('en');
  SubtitleTrack? get chineseTrack => _selectedTrack('zh');

  SubtitleTrack? _selectedTrack(String language) {
    for (final track in subtitleTracks) {
      final tag = track.languageTag.toLowerCase();
      if (track.isSelected && tag.startsWith(language)) return track;
    }
    return null;
  }
}

final class MaterialPlaybackService implements ProgressivePlaybackLoader {
  const MaterialPlaybackService({
    required this._repository,
    required this._storage,
    required this._scope,
    this._openStream,
    this._openRemoteSource,
    this._openProgressiveStream,
    this._openProgressiveRemoteSource,
    this._refreshSubtitles,
    this._refreshProgress,
    this._refreshLearning,
  });

  final MaterialRepository _repository;
  final MediaStore _storage;
  final AccountScope _scope;
  final Future<Uri?> Function(String materialId)? _openStream;
  final Future<MediaSource?> Function(String materialId)? _openRemoteSource;

  final Future<Uri?> Function(String materialId)? _openProgressiveStream;
  final Future<MediaSource?> Function(String materialId)?
  _openProgressiveRemoteSource;
  final Future<void> Function(String materialId, void Function() onDownload)?
  _refreshSubtitles;
  final Future<void> Function(String materialId)? _refreshProgress,
      _refreshLearning;

  void _checkMaterial(LearningMaterial material) {
    if (material.ownerId != _scope.ownerId) {
      throw ArgumentError.value(material.ownerId, 'material.ownerId');
    }
  }

  @override
  Future<List<SubtitleTrack>> readSubtitles(LearningMaterial material) {
    _checkMaterial(material);
    return _repository.listSubtitleTracks(material.id);
  }

  @override
  Future<void> refreshSubtitles(
    LearningMaterial material, {
    required void Function() onDownload,
  }) async {
    _checkMaterial(material);
    await _refreshSubtitles?.call(material.id, onDownload);
  }

  @override
  Future<void> refreshProgress(LearningMaterial material) async {
    _checkMaterial(material);
    await _refreshProgress?.call(material.id);
  }

  @override
  Future<void> refreshLearning(LearningMaterial material) async {
    _checkMaterial(material);
    await _refreshLearning?.call(material.id);
  }

  @override
  Future<MediaSource> openAudio(LearningMaterial material) async {
    _checkMaterial(material);
    final asset = await _repository.audioAssetForMaterial(material.id);
    if (asset == null) throw const MaterialPlaybackException('教材音訊資料不存在');
    return _openSource(material, asset, progressive: true);
  }

  @override
  Future<MaterialPlaybackBundle> load(LearningMaterial material) async {
    if (material.ownerId != _scope.ownerId) {
      throw ArgumentError.value(material.ownerId, 'material.ownerId');
    }
    final asset = await _repository.audioAssetForMaterial(material.id);
    if (asset == null) {
      throw const MaterialPlaybackException('教材音訊資料不存在');
    }
    final source = await _openSource(material, asset);
    try {
      final tracks = await _repository.listSubtitleTracks(material.id);
      return MaterialPlaybackBundle(
        material: material,
        source: source,
        subtitleTracks: tracks,
      );
    } catch (_) {
      await source.release?.call();
      rethrow;
    }
  }

  Future<MediaSource> _openSource(
    LearningMaterial material,
    StoredAudioAsset asset, {
    bool progressive = false,
  }) async {
    MediaSource fromStored(StoredMediaReference ref) => MediaSource(
      materialId: material.id,
      uri: ref.uri,
      isLocal: true,
      release: ref.release,
    );
    if (!material.cloudAudioUpdateAvailable && asset.relativePath.isNotEmpty) {
      final cached = await _storage.open(asset.relativePath);
      if (cached != null) return fromStored(cached);
    }
    try {
      final remoteOpener = progressive
          ? _openProgressiveRemoteSource ?? _openRemoteSource
          : _openRemoteSource;
      final streamOpener = progressive
          ? _openProgressiveStream ?? _openStream
          : _openStream;
      final remote = await remoteOpener?.call(material.id);
      if (remote != null) return remote;
      final uri = remoteOpener == null
          ? await streamOpener?.call(material.id)
          : null;
      if (uri != null) return MediaSource(materialId: material.id, uri: uri);
    } on SyncFailure {
      if (asset.relativePath.isEmpty) {
        throw const MaterialPlaybackException('無法串流教材，請確認網路與同步權限後重試。');
      }
    }
    if (asset.relativePath.isEmpty) {
      throw const MaterialPlaybackException('這份教材尚未下載，請連線並開啟教材同步。');
    }
    final cached = await _storage.open(asset.relativePath);
    if (cached != null) return fromStored(cached);
    throw const MaterialPlaybackException('教材音訊檔案遺失');
  }
}

final class MaterialPlaybackException implements Exception {
  const MaterialPlaybackException(this.message);

  final String message;
}
