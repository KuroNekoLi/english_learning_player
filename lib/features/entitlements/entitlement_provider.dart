import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/account/account_scope_providers.dart';
import '../../core/entitlements/entitlement.dart';
import '../auth/data/firebase_identity_session.dart';
import '../auth/firebase_session_controller.dart';
import '../sync/data/firebase_sync_session_native.dart'
    if (dart.library.js_interop) '../sync/data/firebase_sync_session_web.dart'
    as platform;

final _entitlementSyncSessionProvider = Provider<FirebaseIdentitySession?>(
  (ref) => platform.watchSyncSession(ref),
);

/// Reads server-only `users/{uid}/entitlements/current` and gracefully falls
/// back to [UserEntitlement.earlyAccessFree] while Phase 3 rules aren't live.
final userEntitlementProvider = FutureProvider<UserEntitlement>((ref) async {
  final scope = ref.watch(accountScopeProvider);
  final session = ref.watch(_entitlementSyncSessionProvider);
  final endpoint = ref.watch(platform.firebaseMediaEndpointProvider);
  final uid = session?.uid;
  if (uid == null || uid.isEmpty || scope.ownerId == 'local-default') {
    return UserEntitlement.guest;
  }
  if (session == null || endpoint == null) {
    return UserEntitlement.earlyAccessFree;
  }
  try {
    final http = ref.read(firebaseHttpProvider);
    final res = await http.send(
      'GET',
      endpoint.firestore(['users', uid, 'entitlements', 'current']),
      authorization: () async => 'Bearer ${await session.tokenFor(uid)}',
    );
    if (res.statusCode == 404 || res.statusCode == 403) {
      return UserEntitlement.earlyAccessFree;
    }
    await http.requireSuccess(res);
    final json = await http.json(res);
    final rawFields = json['fields'];
    if (rawFields is! Map) return UserEntitlement.earlyAccessFree;
    final parsed = <String, Object?>{};
    for (final entry in rawFields.entries) {
      final value = entry.value;
      if (entry.key is! String || value is! Map) continue;
      if (value.containsKey('stringValue')) {
        parsed[entry.key as String] = value['stringValue'];
      } else if (value.containsKey('integerValue')) {
        parsed[entry.key as String] = int.tryParse(
          value['integerValue'].toString(),
        );
      }
    }
    return UserEntitlement.fromFirestoreFields(parsed);
  } catch (_) {
    return UserEntitlement.earlyAccessFree;
  }
});
