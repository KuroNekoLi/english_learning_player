import 'cache_key.dart';

/// Created only from current authorized remote metadata, never a local asset.
final class RemotePlaybackDescriptor {
  RemotePlaybackDescriptor({
    required this.profileId,
    required this.cloudUid,
    required this.materialId,
    required this.sha256,
    required this.byteLength,
    required this.mediaType,
    required this.storagePath,
    required this.uri,
    required this.expiresAt,
  }) : key = CacheKey(
         profileId: profileId,
         cloudUid: cloudUid,
         materialId: materialId,
         mediaSha256: sha256,
       ) {
    if (byteLength <= 0 ||
        mediaType.isEmpty ||
        storagePath.isEmpty ||
        uri.scheme != 'https' ||
        uri.host.isEmpty ||
        uri.userInfo.isNotEmpty) {
      throw ArgumentError('Invalid remote playback descriptor');
    }
  }
  final String profileId, cloudUid, materialId, sha256, mediaType, storagePath;
  final int byteLength;
  final Uri uri;
  final DateTime expiresAt;
  final CacheKey key;
}
