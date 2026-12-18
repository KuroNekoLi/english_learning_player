import 'dart:convert';

import 'package:shared_preferences/shared_preferences.dart';

/// Only the listening preview uses this namespace. No ELP account data.
class EditionRepository {
  EditionRepository(this._prefs);
  final SharedPreferences? _prefs;
  static const key = 'elp.listening.preview.v1';
  static Future<EditionRepository> open() async {
    try {
      return EditionRepository(await SharedPreferences.getInstance());
    } catch (_) {
      return EditionRepository(null);
    }
  }

  bool get temporary => _prefs == null;
  Map<String, dynamic> read() {
    final raw = _prefs?.getString(key);
    return raw == null
        ? <String, dynamic>{}
        : jsonDecode(raw) as Map<String, dynamic>;
  }

  Future<bool> save(Map<String, dynamic> value) async =>
      await _prefs?.setString(key, jsonEncode(value)) ?? false;
}
