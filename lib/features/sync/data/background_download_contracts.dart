/// A validated, short-lived Firebase Storage request for an owner-scoped file.
final class BackgroundDownloadRequest {
  const BackgroundDownloadRequest({
    required this.taskId,
    required this.group,
    required this.url,
    required this.headers,
    required this.filename,
    required this.directory,
  });

  final String taskId;
  final String group;
  final Uri url;
  final Map<String, String> headers;
  final String filename;
  final String directory;
}

abstract interface class BackgroundDownloadedFile {
  Stream<List<int>> openRead();

  /// Removes both the app-private staging file and its persisted task record.
  Future<void> dispose();
}

abstract interface class BackgroundDownloadPort {
  Future<BackgroundDownloadedFile> download(
    BackgroundDownloadRequest request, {
    void Function(double progress)? onProgress,
  });

  Future<void> cancelOwner(String ownerUid);
}
