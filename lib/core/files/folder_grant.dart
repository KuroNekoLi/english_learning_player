typedef FolderHandle = ({String bindingId, String displayLabel});

enum GrantStatus { valid, stale, denied, missing }

enum FolderFailure {
  permissionDenied,
  providerUnavailable,
  fileNotDownloaded,
  notFound,
  transientIo,
}

final class FolderAccessException implements Exception {
  const FolderAccessException(this.failure);

  final FolderFailure failure;
}

enum FolderEntryStatus { available, pendingDownload }

typedef FolderEntry = ({
  String relativePath,
  FolderEntryStatus status,
  int? byteLength,
  DateTime? modifiedAt,
});

typedef FolderSourceInventory = ({
  String sourceIdentity,
  String displayLabel,
  List<FolderEntry> entries,
});
