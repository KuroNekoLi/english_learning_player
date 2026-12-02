import '../../../core/audio/audio_engine.dart';
import '../../../core/db/account_scope.dart';
import '../../../core/files/media_store.dart';
import '../../../core/sync/sync_contracts.dart';
import '../../library/material_repository.dart';
import '../../subtitles/domain/subtitle_models.dart';
import '../../subtitles/domain/subtitle_timeline.dart';

abstract interface class MaterialPlaybackLoader {
  Future<MaterialPlaybackBundle> load(LearningMaterial material);
}

final class MaterialPlaybackBundle {
  MaterialPlaybackBundle({
    required this.material,
    required this.source,
    required List<SubtitleTrack> subtitleTracks,
  }) : subtitleTracks = List.unmodifiable(subtitleTracks);

  final LearningMaterial material;
  final MediaSource source;
  final List<SubtitleTrack> subtitleTracks;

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

final class MaterialPlaybackService implements MaterialPlaybackLoader {
  const MaterialPlaybackService({
    required this._repository,
    required this._storage,
    required this._scope,
    this._openStream,
    this._openRemoteSource,
  });

  final MaterialRepository _repository;
  final MediaStore _storage;
  final AccountScope _scope;
  final Future<Uri?> Function(String materialId)? _openStream;
  final Future<MediaSource?> Function(String materialId)? _openRemoteSource;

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
    StoredAudioAsset asset,
  ) async {
    MediaSource fromStored(StoredMediaReference ref) => MediaSource(
      materialId: material.id,
      uri: ref.uri,
      release: ref.release,
    );
    if (!material.cloudAudioUpdateAvailable && asset.relativePath.isNotEmpty) {
      final cached = await _storage.open(asset.relativePath);
      if (cached != null) return fromStored(cached);
    }
    try {
      final remote = await _openRemoteSource?.call(material.id);
      if (remote != null) return remote;
      final uri = _openRemoteSource == null
          ? await _openStream?.call(material.id)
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
