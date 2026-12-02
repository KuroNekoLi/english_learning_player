import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../audio/audio_engine.dart';
import 'remote_playback_descriptor.dart';

const nativeStreamingCacheEnabled = bool.fromEnvironment(
  'ELP_NATIVE_STREAM_CACHE',
  defaultValue: false,
);

abstract interface class MediaCachePlaybackGateway {
  Future<MediaSource> open(
    RemotePlaybackDescriptor descriptor, {
    required Future<bool> Function(RemotePlaybackDescriptor) isCurrent,
    required Future<RemotePlaybackDescriptor?> Function(
      RemotePlaybackDescriptor,
    )
    refresh,
  });
  int generation(String profileId);
  bool hasActiveSource(String profileId);
  Future<void> revokeProfile(String profileId);
}

/// Web and tests default to direct streaming. Native main explicitly overrides.
final mediaCachePlaybackGatewayProvider = Provider<MediaCachePlaybackGateway?>(
  (_) => null,
);
