import 'cache_key.dart';

typedef ChunkId = ({CacheKey key, int chunkBytes, int index});

final class CacheEntry {
  const CacheEntry({
    required this.id,
    required this.length,
    required this.digest,
    required this.lastAccess,
    this.pendingDelete = false,
  });
  final ChunkId id;
  final int length;
  final String digest;
  final DateTime lastAccess;
  final bool pendingDelete;

  CacheEntry copyWith({DateTime? lastAccess, bool? pendingDelete}) =>
      CacheEntry(
        id: id,
        length: length,
        digest: digest,
        lastAccess: lastAccess ?? this.lastAccess,
        pendingDelete: pendingDelete ?? this.pendingDelete,
      );
}
