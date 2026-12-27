import '../../subtitles/domain/subtitle_models.dart';

enum MaterialStatus {
  importing,
  localReady,
  uploading,
  cloudReady,
  error,
  archived,
}

final class LearningMaterial {
  const LearningMaterial({
    required this.id,
    required this.ownerId,
    required this.title,
    this.sourceFileName,
    this.publishedAt,
    this.publishedAtPrecision,
    this.sourceChannelId,
    this.sourceChannelName,
    required this.audioAssetId,
    required this.status,
    required this.createdAt,
    this.downloadedAt,
    this.audioSha256,
    this.byteLength = 0,
    this.audioTrackCount = 1,
    this.hasOfflineAudio = true,
    this.cloudAudioUpdateAvailable = false,
    this.durationMs,
    this.subtitleTracks = const [],
    this.cloudSubtitleLanguages = const [],
    this.hasCloudLearning = false,
    this.isPlatform = false,
  });

  final String id;
  final String ownerId;
  final String title;
  final String? sourceFileName;
  final DateTime? publishedAt;
  final String? publishedAtPrecision;
  final String? sourceChannelId;
  final String? sourceChannelName;
  final String audioAssetId;
  final MaterialStatus status;
  final DateTime createdAt;
  final DateTime? downloadedAt;
  final String? audioSha256;
  final int byteLength;
  final int audioTrackCount;
  final bool hasOfflineAudio;
  final bool cloudAudioUpdateAvailable;
  final int? durationMs;
  final List<MaterialSubtitleTrackSummary> subtitleTracks;

  /// Cloud manifests are availability evidence, not downloaded content.
  final List<String> cloudSubtitleLanguages;
  final bool hasCloudLearning;
  final bool isPlatform;
}

/// Lightweight track metadata for library rows; cue bodies remain in the
/// subtitle repository and are not loaded just to render the library.
final class MaterialSubtitleTrackSummary {
  const MaterialSubtitleTrackSummary({
    required this.languageTag,
    required this.sourceName,
    required this.isSelected,
  });

  final String languageTag;
  final String sourceName;
  final bool isSelected;
}

/// Local read boundary. Each instance is scoped to one local profile or UID.
abstract interface class MaterialRepository {
  Future<List<LearningMaterial>> listMaterials();

  Future<void> saveDuration({
    required String materialId,
    required int durationMs,
  });

  Future<StoredAudioAsset?> audioAssetForMaterial(String materialId);

  Future<InsertMaterialResult> insertAudio({
    required StoredAudioAsset asset,
    required String sourceKey,
    required String title,
    String? sourceFileName,
    required String materialId,
    required DateTime createdAt,
  });

  Future<SubtitleTrack> saveSubtitleTrack(
    SubtitleTrack track, {
    required bool manual,
  });

  Future<List<SubtitleTrack>> listSubtitleTracks(String materialId);
}

abstract interface class SourceMaterialReplacementRepository {
  Future<LearningMaterial> replaceAudioFromSource({
    required StoredAudioAsset asset,
    required String sourceKey,
    required String materialId,
    required String sourceFileName,
    required DateTime updatedAt,
  });
}

abstract interface class CloudSubtitleCacheRepository {
  Future<List<SubtitleTrack>> listSubtitleTracks(String materialId);
  Future<SubtitleTrack> saveDownloadedSubtitleTrack(SubtitleTrack track);
}

abstract interface class SubtitleTrackBatchWriter {
  Future<List<SubtitleTrack>> saveSubtitleTracks(
    List<SubtitleTrack> tracks, {
    required bool manual,
  });
}

/// Local source catalog used to make full folder scans idempotent. Paths stay
/// inside the account's local database and are never part of cloud metadata.
abstract interface class FolderReconciliationRepository {
  Future<List<FolderSourceRecord>> listFolderSources(String bindingId);

  Future<void> finishFolderScan({
    required String bindingId,
    required Set<String> inventoryPaths,
  });

  Future<void> saveFolderSource({
    required String bindingId,
    required String relativePath,
    required String materialId,
    required String contentSha256,
  });

  Future<void> addToFolderPlaylist({
    required String bindingId,
    required String materialId,
    required String title,
  });
}

final class FolderSourceRecord {
  const FolderSourceRecord({
    required this.relativePath,
    required this.materialId,
    required this.contentSha256,
    required this.present,
  });

  final String relativePath;
  final String materialId;
  final String contentSha256;
  final bool present;
}

final class StoredAudioAsset {
  const StoredAudioAsset({
    required this.id,
    required this.sha256,
    required this.byteLength,
    required this.mediaType,
    required this.relativePath,
  });

  final String id;
  final String sha256;
  final int byteLength;
  final String mediaType;
  final String relativePath;
}

final class InsertMaterialResult {
  const InsertMaterialResult({
    required this.material,
    required this.wasDuplicate,
  });

  final LearningMaterial material;
  final bool wasDuplicate;
}

/// Persists verified downloaded media without creating a new upload operation.
abstract interface class CloudMaterialCacheRepository {
  Future<LearningMaterial> cacheCloudAudio({
    required String materialId,
    required StoredAudioAsset asset,
    required String title,
    required DateTime cachedAt,
  });
}
