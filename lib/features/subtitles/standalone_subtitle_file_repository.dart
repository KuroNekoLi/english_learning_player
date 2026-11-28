import 'domain/standalone_subtitle_file.dart';

abstract interface class StandaloneSubtitleFileRepository {
  Future<StandaloneSubtitleFile?> getStandaloneSubtitleFile(String id);

  Future<List<StandaloneSubtitleFile>> listStandaloneSubtitleFiles();

  Future<StandaloneSubtitleFile> importFolderSubtitle({
    required String bindingId,
    required String relativePath,
    required List<int> bytes,
    required String sha256,
    required int nowMs,
  });

  /// Stores a verified remote copy without creating another outbox operation.
  Future<void> saveDownloadedStandaloneSubtitle(StandaloneSubtitleFile file);
}
