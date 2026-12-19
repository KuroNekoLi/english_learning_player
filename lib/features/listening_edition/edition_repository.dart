import 'dart:convert';

import 'package:shared_preferences/shared_preferences.dart';

/// Keep saved items separate from the unscoped prototype and other accounts.
class EditionRepository {
  EditionRepository(this._prefs, [this._key = key]);
  final String _key;
  static String journalKey(String profile) =>
      'elp.newsroom.journal.v1.$profile';
  EditionRepository forProfile(String profile) =>
      EditionRepository(_prefs, journalKey(profile));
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
    final raw = _prefs?.getString(_key);
    return raw == null
        ? <String, dynamic>{}
        : jsonDecode(raw) as Map<String, dynamic>;
  }

  Future<bool> save(Map<String, dynamic> value) async =>
      await _prefs?.setString(_key, jsonEncode(value)) ?? false;
}
