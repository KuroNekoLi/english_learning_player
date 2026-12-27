import 'package:uuid/uuid.dart';

import '../../../core/files/audio_file_type.dart';
import '../../../core/files/media_store.dart';
import '../../../core/files/audio_import_source.dart';
import '../domain/material_repository.dart';

final class AudioImportService {
  AudioImportService({
    required this._repository,
    required this._mediaStore,
    this._uuid = const Uuid(),
  });

  final MaterialRepository _repository;
  final MediaStore _mediaStore;
  final Uuid _uuid;

  Future<ImportResult> importAudio(
    AudioImportSource source, {
    void Function(int bytesCopied, int? totalBytes)? onProgress,
  }) async {
    AudioFileType.fromName(source.name);
    final stored = await _copyAndHash(source, onProgress);
    final now = DateTime.now().toUtc();
    final result = await _repository.insertAudio(
      asset: StoredAudioAsset(
        id: _uuid.v4(),
        sha256: stored.sha256,
        byteLength: stored.byteLength,
        mediaType: stored.mediaType,
        relativePath: stored.relativePath,
      ),
      sourceKey: source.sourceKey,
      title: _titleFromName(source.name),
      sourceFileName: source.name,
      materialId: _uuid.v4(),
      createdAt: now,
    );
    return ImportResult(
      material: result.material,
      wasDuplicate: result.wasDuplicate,
    );
  }

  Future<LearningMaterial> replaceAudioFromSource(
    AudioImportSource source, {
    required String materialId,
    required String expectedSha256,
    void Function(int bytesCopied, int? totalBytes)? onProgress,
  }) async {
    AudioFileType.fromName(source.name);
    final repository = _repository;
    if (repository is! SourceMaterialReplacementRepository) {
      throw StateError('Source audio replacement is not supported.');
    }
    final stored = await _copyAndHash(source, onProgress);
    if (stored.sha256 != expectedSha256) {
      throw const AudioImportException('source_changed_during_import');
    }
    return (repository as SourceMaterialReplacementRepository)
        .replaceAudioFromSource(
          asset: StoredAudioAsset(
            id: _uuid.v4(),
            sha256: stored.sha256,
            byteLength: stored.byteLength,
            mediaType: stored.mediaType,
            relativePath: stored.relativePath,
          ),
          sourceKey: source.sourceKey,
          materialId: materialId,
          sourceFileName: source.name,
          updatedAt: DateTime.now().toUtc(),
        );
  }

  Future<ImportedAudio> _copyAndHash(
    AudioImportSource source,
    void Function(int bytesCopied, int? totalBytes)? onProgress,
  ) async {
    var bytesCopied = 0;
    return _mediaStore.copyAndHash(
      AudioImportSource(
        sourceKey: source.sourceKey,
        name: source.name,
        byteLength: source.byteLength,
        openRead: () async* {
          await for (final chunk in source.openRead()) {
            bytesCopied += chunk.length;
            onProgress?.call(bytesCopied, source.byteLength);
            yield chunk;
          }
        },
      ),
    );
  }

  String _titleFromName(String name) {
    final separator = name.lastIndexOf('.');
    return separator > 0 ? name.substring(0, separator) : name;
  }
}

final class ImportResult {
  const ImportResult({required this.material, required this.wasDuplicate});

  final LearningMaterial material;
  final bool wasDuplicate;
}
