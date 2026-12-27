import 'package:crypto/crypto.dart';

import '../../../core/files/media_store.dart';
import '../../../core/sync/sync_contracts.dart';
import '../../learning_content/domain/learning_content_repository.dart';
import '../../subtitles/domain/subtitle_models.dart';
import '../data/sqlite_material_repository.dart';
import '../domain/material_repository.dart';

enum OfflineMaterialReadiness { ready, incomplete, unknown }

/// Verify actual local file presence against the already verified audio asset
/// identity. No audio blob read, no remote call; a fresh download still hashes
/// bytes before publication.
Future<bool> hasCurrentOfflineAudio(
  MediaStore store,
  StoredAudioAsset? asset,
  CloudMaterialMetadata metadata, {
  bool verifyBytes = false,
}) async {
  if (asset == null ||
      asset.relativePath.isEmpty ||
      asset.sha256 != metadata.sha256 ||
      asset.byteLength != metadata.byteLength ||
      asset.mediaType != metadata.mediaType) {
    return false;
  }
  try {
    final reference = await store.open(asset.relativePath);
    if (reference == null) return false;
    await reference.release?.call();
    if (!verifyBytes) return true;
    var length = 0;
    final digest = await sha256
        .bind(
          store.read(asset.relativePath).map((chunk) {
            length += chunk.length;
            if (length > metadata.byteLength) {
              throw const FormatException('Audio length changed');
            }
            return chunk;
          }),
        )
        .first;
    return length == metadata.byteLength &&
        digest.toString() == metadata.sha256;
  } catch (_) {
    return false;
  }
}

/// Only declare a complete offline news lesson when the local snapshot's
/// EN/ZH manifests, selected subtitle bytes/projection, and validated learning
/// document all agree. Absence of metadata is not evidence of completeness.
Future<OfflineMaterialReadiness> verifyOfflineMaterial({
  required String materialId,
  required SqliteMaterialRepository repository,
  required MediaStore media,
  required LearningContentRepository learning,
}) async {
  final metadata = await repository.readCloudMaterial(materialId);
  if (metadata == null) return OfflineMaterialReadiness.unknown;
  final asset = await repository.audioAssetForMaterial(materialId);
  if (!await hasCurrentOfflineAudio(media, asset, metadata)) {
    return OfflineMaterialReadiness.incomplete;
  }
  final manifests = await repository.readOfflineMaterialManifests(materialId);
  final languages = manifests.subtitles
      .map((m) => (m['languageTag'] as String?)?.toLowerCase().split('-').first)
      .toSet();
  final documentId = manifests.learning?['documentId'];
  if (!languages.containsAll({'en', 'zh'}) || documentId is! String) {
    return OfflineMaterialReadiness.unknown;
  }
  final tracks = await repository.listSubtitleTracks(materialId);
  if (!manifests.subtitles.every(
    (m) => tracks.any((t) => matchesOfflineSubtitle(t, m, manifests.subtitles)),
  )) {
    return OfflineMaterialReadiness.incomplete;
  }
  final current = await learning.current(materialId);
  return current?.revision.documentId == documentId &&
          current?.canLocate == true
      ? OfflineMaterialReadiness.ready
      : OfflineMaterialReadiness.incomplete;
}

bool matchesOfflineSubtitle(
  SubtitleTrack track,
  Map<String, Object?> manifest,
  List<Map<String, Object?>> manifests,
) {
  final language = manifest['languageTag'];
  final digest = manifest['sha256'];
  if (!track.isSelected ||
      language is! String ||
      digest is! String ||
      track.languageTag.toLowerCase() != language.toLowerCase() ||
      track.offsetMs != (manifest['offsetMs'] ?? 0) ||
      track.cues.isEmpty ||
      (track.isDownloadedReplica && track.revision != manifest['revision'])) {
    return false;
  }
  final raw = track.originalBytes;
  if (raw.length != manifest['byteLength'] ||
      sha256.convert(raw).toString() != digest) {
    return false;
  }
  final projection = manifest['cueProjection'];
  final expectsBilingual =
      projection == 'bilingual' ||
      (projection == null &&
          manifests.any(
            (other) =>
                other['languageTag'] is String &&
                (other['languageTag'] as String).split('-').first !=
                    language.split('-').first &&
                other['sha256'] == digest,
          ));
  return track.usesBilingualProjection == expectsBilingual;
}
