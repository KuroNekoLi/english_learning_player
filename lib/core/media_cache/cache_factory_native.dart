import 'dart:io';

import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

import 'cache_policy.dart';
import 'media_cache_manager.dart';
import 'native_cache_backend.dart';
import 'native_range_reader.dart';
import 'range_fetcher.dart';

/// Native-only factory. WP-31.3 will own one instance per application.
final class NativeMediaCache {
  const NativeMediaCache(this.manager, this.reader);
  final MediaCacheManager manager;
  final NativeRangeReader reader;

  static Future<NativeMediaCache> create({required String bucket}) async {
    if (!Platform.isAndroid && !Platform.isIOS && !Platform.isMacOS) {
      throw UnsupportedError('Native media cache platform');
    }
    final base = await getApplicationCacheDirectory();
    final backend = NativeCacheBackend(
      Directory(p.join(base.path, 'stream-media-v1')),
    );
    final manager = MediaCacheManager(
      backend,
      CachePolicy(
        maxBytes: Platform.isMacOS ? 2 * CachePolicy.gib : CachePolicy.gib,
      ),
    );
    return NativeMediaCache(
      manager,
      NativeRangeReader(manager, NativeRangeFetcher(bucket: bucket)),
    );
  }

  Future<void> revokeProfile(String profileId) async {
    reader.cancelScope(profileId);
    await manager.revokeScope(profileId);
  }

  Future<void> close() async {
    reader.close();
    await manager.close();
  }
}
