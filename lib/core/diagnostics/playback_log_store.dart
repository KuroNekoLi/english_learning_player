import 'playback_log_store_native.dart'
    if (dart.library.js_interop) 'playback_log_store_web.dart'
    as platform;

abstract interface class PlaybackLogStore {
  Future<String> read();
  Future<void> write(String content);
}

PlaybackLogStore createPlaybackLogStore() => platform.createStore();
