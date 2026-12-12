/// Scope is part of content identity, never inferred from a media hash.
enum ContentScope { platform, private }

/// Immutable reference to a specific material release. Authorization is a
/// separate server-side concern; a valid reference never grants access.
final class ContentRef {
  ContentRef.platform({required this.materialId, required this.releaseId})
    : scope = ContentScope.platform,
      ownerId = null {
    _validate();
  }

  ContentRef.private({
    required this.ownerId,
    required this.materialId,
    required this.releaseId,
  }) : scope = ContentScope.private {
    _validate();
  }

  final ContentScope scope;
  final String? ownerId;
  final String materialId;
  final String releaseId;

  void _validate() {
    final id = RegExp(r'^[A-Za-z0-9_-]{1,128}$');
    if (!id.hasMatch(materialId) ||
        !id.hasMatch(releaseId) ||
        (scope == ContentScope.private && !id.hasMatch(ownerId ?? ''))) {
      throw const FormatException('Invalid content reference');
    }
  }

  ({ContentScope scope, String? ownerId, String materialId}) get materialKey =>
      (scope: scope, ownerId: ownerId, materialId: materialId);

  @override
  bool operator ==(Object other) =>
      other is ContentRef &&
      other.materialKey == materialKey &&
      other.releaseId == releaseId;

  @override
  int get hashCode => Object.hash(materialKey, releaseId);
}
