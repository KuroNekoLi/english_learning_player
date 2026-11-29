typedef FolderImportChoiceKey = ({String relativePath, String kind});

final class FolderImportConflict {
  const FolderImportConflict({
    required this.bindingId,
    required this.key,
    required this.options,
  });

  static const importSeparately = 'import-separately';
  static const skipMedia = 'skip-media';

  final String bindingId;
  final FolderImportChoiceKey key;
  final Map<String, String> options;
  bool get isFolder => key.kind == 'folder';
}

abstract interface class FolderImportChoiceRepository {
  Future<String> resolveBinding(String bindingId, String sourceIdentity);
  Future<Map<FolderImportChoiceKey, String>> choices(String bindingId);
  Future<void> remember(
    String bindingId,
    FolderImportChoiceKey key,
    String selection,
  );
  Future<Map<String, String>> originalMaterialTitles();
}
