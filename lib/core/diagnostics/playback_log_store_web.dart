import 'package:shared_preferences/shared_preferences.dart';

import 'playback_log_store_contract.dart';

PlaybackLogStore createStore() => _WebStore();

final class _WebStore implements PlaybackLogStore {
  static const _key = 'elp.debug.playback.events.v1';
  final _prefs = SharedPreferencesAsync();
  @override
  Future<String> read() async => await _prefs.getString(_key) ?? '';
  @override
  Future<void> write(String content) => _prefs.setString(_key, content);
}
