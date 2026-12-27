import 'playback_log_store_contract.dart';
import 'playback_log_store_native.dart'
    if (dart.library.js_interop) 'playback_log_store_web.dart'
    as platform;

export 'playback_log_store_contract.dart';

PlaybackLogStore createPlaybackLogStore() => platform.createStore();
