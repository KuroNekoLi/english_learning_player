import 'dart:async';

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

/// Optional capability; direct streaming and Web do not implement it.
abstract interface class PlaybackPrewarmGateway {
  Future<void> initializeCache();

  /// One bounded chunk: resume hint if an authorized cached index supports
  /// it; otherwise chunk zero. Return reserved bytes, not network bytes.
  Future<int> prefetchFirstChunk(
    RemotePlaybackDescriptor descriptor, {
    required Future<bool> Function(RemotePlaybackDescriptor) isCurrent,
    required PrewarmCancellation cancellation,
    required bool Function(int bytes) reserve,
    int? resumePositionMs,
    void Function(int bytes)? onOriginReceived,
  });
}

final class PrewarmCancellation {
  final _done = Completer<void>();
  bool get cancelled => _done.isCompleted;
  Future<void> get whenCancelled => _done.future;
  void cancel() {
    if (!cancelled) _done.complete();
  }
}

/// Web and tests default to direct streaming. Native main explicitly overrides.
final mediaCachePlaybackGatewayProvider = Provider<MediaCachePlaybackGateway?>(
  (_) => null,
);
