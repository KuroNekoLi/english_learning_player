import 'dart:typed_data';

import 'cache_index.dart';
import 'cache_key.dart';

/// All methods called serially by a single manager. Implementations must
/// atomically publish payload + index, reconcile partial/orphan files on recover,
/// and persist pending-delete metadata. No credentials or URLs are stored.
abstract interface class CacheBackend {
  Future<void> recover();
  Future<List<CacheEntry>> entries();
  Future<Uint8List?> read(ChunkId id);
  Future<void> put(CacheEntry entry, Uint8List bytes);
  Future<void> update(CacheEntry entry);
  Future<void> delete(ChunkId id);
}

/// Conservative logical storage charge including metadata and temporary
/// publication overhead. Not a filesystem allocation measurement.
abstract interface class CacheAccounting {
  int charge(int payloadBytes);
}

/// Persist deletion intent before destructive account/version cleanup.
abstract interface class CacheCleanupJournal {
  Future<void> beginScopeCleanup(String scope);
  Future<void> finishScopeCleanup(String scope);
  Future<void> beginVersionCleanup(CacheKey key);
  Future<void> finishVersionCleanup(CacheKey key);
}
