import 'remote_playback_descriptor.dart';

/// Opaque identity; only the manager that issued it may use it.
final class CacheLease {
  CacheLease(this.descriptor);
  final RemotePlaybackDescriptor descriptor;
}
