final class CachePolicy {
  CachePolicy({
    required this.maxBytes,
    this.chunkBytes = 256 * 1024,
    this.ttl = const Duration(days: 30),
  }) {
    if (maxBytes < 0 || chunkBytes <= 0 || ttl <= Duration.zero) {
      throw ArgumentError('Invalid cache policy');
    }
  }

  static const gib = 1024 * 1024 * 1024;
  static const mib = 1024 * 1024;
  final int maxBytes;
  final int chunkBytes;
  final Duration ttl;
  bool get enabled => maxBytes > 0;
}
