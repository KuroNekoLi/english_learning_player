import 'dart:async';
import 'dart:convert';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../../core/account/account_scope_providers.dart';
import '../auth/data/firebase_identity_session.dart';
import '../auth/firebase_session_controller.dart';
import '../sync/data/firebase_sync_session_native.dart'
    if (dart.library.js_interop) '../sync/data/firebase_sync_session_web.dart'
    as platform;

final class DigestPreference {
  const DigestPreference({
    this.enabled = false,
    this.hourTaipei = 8,
    this.syncedToCloud = false,
  });

  final bool enabled;
  final int hourTaipei;
  final bool syncedToCloud;

  DigestPreference copyWith({
    bool? enabled,
    int? hourTaipei,
    bool? syncedToCloud,
  }) => DigestPreference(
    enabled: enabled ?? this.enabled,
    hourTaipei: hourTaipei ?? this.hourTaipei,
    syncedToCloud: syncedToCloud ?? this.syncedToCloud,
  );
}

final _digestSyncSessionProvider = Provider<FirebaseIdentitySession?>(
  (ref) => platform.watchSyncSession(ref),
);

final digestPreferenceProvider =
    AsyncNotifierProvider<DigestPreferenceNotifier, DigestPreference>(
      DigestPreferenceNotifier.new,
    );

final class DigestPreferenceNotifier extends AsyncNotifier<DigestPreference> {
  static String _storageKey(String ownerId) => 'elp_digest_pref_$ownerId';

  @override
  Future<DigestPreference> build() async {
    final scope = ref.watch(accountScopeProvider);
    try {
      final prefs = await SharedPreferences.getInstance();
      final raw = prefs.getString(_storageKey(scope.ownerId));
      if (raw == null) return const DigestPreference();
      final map = jsonDecode(raw);
      if (map is! Map) return const DigestPreference();
      final hour = map['hourTaipei'];
      return DigestPreference(
        enabled: map['enabled'] == true,
        hourTaipei: hour is int ? hour.clamp(5, 22) : 8,
        syncedToCloud: map['syncedToCloud'] == true,
      );
    } catch (_) {
      return const DigestPreference();
    }
  }

  Future<void> setEnabled(bool enabled) async {
    final current = state.asData?.value ?? const DigestPreference();
    final updated = current.copyWith(enabled: enabled, syncedToCloud: false);
    state = AsyncData(updated);
    final scope = ref.read(accountScopeProvider);
    await _saveLocal(scope.ownerId, updated);
    unawaited(_syncRemote(scope.ownerId, scope.cloudUid, updated));
  }

  Future<void> _saveLocal(String ownerId, DigestPreference pref) async {
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setString(
        _storageKey(ownerId),
        jsonEncode({
          'enabled': pref.enabled,
          'hourTaipei': pref.hourTaipei,
          'syncedToCloud': pref.syncedToCloud,
        }),
      );
    } catch (_) {
      // Keep UI responsive if local preferences are unavailable.
    }
  }

  Future<void> _syncRemote(
    String ownerId,
    String? cloudUid,
    DigestPreference pref,
  ) async {
    final session = ref.read(_digestSyncSessionProvider);
    final endpoint = ref.read(platform.firebaseMediaEndpointProvider);
    final uid = session?.uid;
    if (session == null || endpoint == null || uid == null) return;
    if (cloudUid != ownerId || uid != ownerId) return;
    try {
      final http = ref.read(firebaseHttpProvider);
      final res = await http.send(
        'PATCH',
        endpoint.firestore(['users', uid, 'preferences', 'digest']),
        authorization: () async => 'Bearer ${await session.tokenFor(uid)}',
        contentType: 'application/json',
        bytes: utf8.encode(
          jsonEncode({
            'fields': {
              'schemaVersion': {'integerValue': '1'},
              'ownerId': {'stringValue': uid},
              'enabled': {'booleanValue': pref.enabled},
              'hourTaipei': {'integerValue': pref.hourTaipei.toString()},
              'updatedAtMs': {
                'integerValue': DateTime.now().millisecondsSinceEpoch
                    .toString(),
              },
            },
          }),
        ),
      );
      await http.requireSuccess(res);
      final synced = pref.copyWith(syncedToCloud: true);
      await _saveLocal(ownerId, synced);
      if (ref.mounted && ref.read(accountScopeProvider).ownerId == ownerId) {
        state = AsyncData(synced);
      }
    } catch (_) {
      // Phase 3 Firestore rules may not be deployed yet; retain local choice.
    }
  }
}
