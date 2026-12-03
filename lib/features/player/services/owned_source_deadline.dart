import 'dart:async';

/// Bound waiting for an owned resource before passing it to the consumer.
/// A timeout cannot cancel the producer: release a late result instead.
Future<T> awaitOwnedSource<T>(
  Future<T> pending, {
  required Duration budget,
  required FutureOr<void> Function(T) release,
}) {
  var expired = false;
  final owned = pending.then<T>((value) async {
    if (expired) {
      try {
        await release(value);
      } catch (_) {
        // The source's own cleanup journal may retry later.
      }
    }
    return value;
  });
  return owned.timeout(
    budget,
    onTimeout: () {
      expired = true;
      throw TimeoutException('Playback source preparation timed out', budget);
    },
  );
}
