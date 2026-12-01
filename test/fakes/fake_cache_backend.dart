import 'dart:typed_data';

import 'package:english_learning_player/core/media_cache/cache_backend.dart';
import 'package:english_learning_player/core/media_cache/cache_index.dart';

/// In-memory test double; reuse the instance to model a process restart.
final class FakeCacheBackend implements CacheBackend {
  final index = <ChunkId, CacheEntry>{};
  final payloads = <ChunkId, Uint8List>{};
  int reads = 0;
  int writes = 0;

  @override
  Future<void> recover() async {
    index.removeWhere((id, _) => !payloads.containsKey(id));
    payloads.removeWhere((id, _) => !index.containsKey(id));
  }

  @override
  Future<List<CacheEntry>> entries() async => index.values.toList();
  @override
  Future<Uint8List?> read(ChunkId id) async {
    reads++;
    final bytes = payloads[id];
    return bytes == null ? null : Uint8List.fromList(bytes);
  }

  @override
  Future<void> put(CacheEntry entry, Uint8List bytes) async {
    writes++;
    payloads[entry.id] = Uint8List.fromList(bytes);
    index[entry.id] = entry;
  }

  @override
  Future<void> update(CacheEntry entry) async {
    index[entry.id] = entry;
  }

  @override
  Future<void> delete(ChunkId id) async {
    index.remove(id);
    payloads.remove(id);
  }
}
