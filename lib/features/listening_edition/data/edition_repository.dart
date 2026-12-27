import 'dart:async';
import 'dart:convert';

import 'package:shared_preferences/shared_preferences.dart';

import '../domain/edition_storage_keys.dart';

/// Keep saved items separate from the unscoped prototype and other accounts.
class EditionRepository {
  EditionRepository(this._prefs, [this._key = key]);
  final String _key;
  static const guestProfile = editionGuestProfile;
  static String journalKey(String profile) => editionJournalKey(profile);
  EditionRepository forProfile(String profile) =>
      EditionRepository(_prefs, journalKey(profile));
  final SharedPreferences? _prefs;
  static const key = editionDefaultStorageKey;
  static Future<EditionRepository> open() async {
    try {
      return EditionRepository(await SharedPreferences.getInstance());
    } catch (_) {
      return EditionRepository(null);
    }
  }

  bool get temporary => _prefs == null;
  bool get isGuestProfile => _key == journalKey(guestProfile);
  Map<String, dynamic> read() {
    final raw = _prefs?.getString(_key);
    return raw == null
        ? <String, dynamic>{}
        : jsonDecode(raw) as Map<String, dynamic>;
  }

  Future<bool> save(Map<String, dynamic> value) async =>
      await _prefs?.setString(_key, jsonEncode(value)) ?? false;

  /// One-time merge of unauthenticated guest bookmarks/done items into the
  /// first signed-in account, then immediately clears them from `local-default`
  /// so a second account on the same device never inherits them.
  Map<String, dynamic>? claimGuestProgress() {
    final prefs = _prefs;
    if (prefs == null || isGuestProfile || _key == key) return null;
    final guestKey = journalKey(guestProfile);
    final rawGuest = prefs.getString(guestKey);
    if (rawGuest == null || rawGuest.isEmpty) return null;
    final guest = jsonDecode(rawGuest) as Map<String, dynamic>;
    final guestSaved = (guest['saved'] as List? ?? const [])
        .whereType<String>()
        .toList();
    final guestDone = (guest['done'] as List? ?? const [])
        .whereType<String>()
        .toList();
    if (guestSaved.isEmpty && guestDone.isEmpty) return null;

    final current = read();
    final merged = <String, dynamic>{
      ...current,
      'saved': {
        ...(current['saved'] as List? ?? const []).whereType<String>(),
        ...guestSaved,
      }.toList(),
      'done': {
        ...(current['done'] as List? ?? const []).whereType<String>(),
        ...guestDone,
      }.toList(),
      'learned': {
        ...(current['learned'] as List? ?? const []).whereType<String>(),
        ...(guest['learned'] as List? ?? const []).whereType<String>(),
      }.toList(),
      'reviewAfter': {
        ...Map<String, int>.from(guest['reviewAfter'] as Map? ?? const {}),
        ...Map<String, int>.from(current['reviewAfter'] as Map? ?? const {}),
      },
    };
    final clearedGuest = <String, dynamic>{
      ...guest,
      'saved': const <String>[],
      'done': const <String>[],
      'learned': const <String>[],
      'reviewAfter': const <String, int>{},
    };
    unawaited(prefs.setString(guestKey, jsonEncode(clearedGuest)));
    unawaited(prefs.setString(_key, jsonEncode(merged)));
    return merged;
  }
}
