/// Pure Dart model for server-authoritative user entitlements.
/// Client never grants Pro itself; missing server docs fall back to
/// [UserEntitlement.earlyAccessFree] during launch.
enum EntitlementTier {
  guest,
  earlyAccessFree,
  free,
  pro,
}

final class UserEntitlement {
  const UserEntitlement({
    required this.tier,
    required this.label,
    required this.archiveDaysLimit,
    required this.fsrsCardLimit,
    required this.offlinePrefetchUnlimited,
    this.expiresAtMs,
    this.fromServer = false,
  });

  final EntitlementTier tier;
  final String label;
  final int? archiveDaysLimit;
  final int? fsrsCardLimit;
  final bool offlinePrefetchUnlimited;
  final int? expiresAtMs;
  final bool fromServer;

  bool get isUnlimited => tier == EntitlementTier.earlyAccessFree || tier == EntitlementTier.pro;

  static const guest = UserEntitlement(
    tier: EntitlementTier.guest,
    label: '訪客試聽',
    archiveDaysLimit: 0,
    fsrsCardLimit: 0,
    offlinePrefetchUnlimited: false,
  );

  static const earlyAccessFree = UserEntitlement(
    tier: EntitlementTier.earlyAccessFree,
    label: '早鳥限時全解鎖',
    archiveDaysLimit: null,
    fsrsCardLimit: null,
    offlinePrefetchUnlimited: true,
  );

  static const free = UserEntitlement(
    tier: EntitlementTier.free,
    label: '免費方案',
    archiveDaysLimit: 3,
    fsrsCardLimit: 50,
    offlinePrefetchUnlimited: false,
  );

  static const pro = UserEntitlement(
    tier: EntitlementTier.pro,
    label: 'ELP Pro',
    archiveDaysLimit: null,
    fsrsCardLimit: null,
    offlinePrefetchUnlimited: true,
  );

  /// Parses Firestore REST scalar fields from `users/{uid}/entitlements/current`.
  static UserEntitlement fromFirestoreFields(
    Map<String, Object?> fields, {
    DateTime? now,
  }) {
    final rawTier = fields['tier'] as String?;
    final expiresAtMs = fields['expiresAtMs'] as int?;
    final clockMs = (now ?? DateTime.now()).millisecondsSinceEpoch;
    if (rawTier == 'pro') {
      if (expiresAtMs != null && expiresAtMs <= clockMs) {
        return UserEntitlement(
          tier: EntitlementTier.free,
          label: free.label,
          archiveDaysLimit: free.archiveDaysLimit,
          fsrsCardLimit: free.fsrsCardLimit,
          offlinePrefetchUnlimited: false,
          expiresAtMs: expiresAtMs,
          fromServer: true,
        );
      }
      return UserEntitlement(
        tier: EntitlementTier.pro,
        label: pro.label,
        archiveDaysLimit: null,
        fsrsCardLimit: null,
        offlinePrefetchUnlimited: true,
        expiresAtMs: expiresAtMs,
        fromServer: true,
      );
    }
    if (rawTier == 'free') {
      return UserEntitlement(
        tier: EntitlementTier.free,
        label: free.label,
        archiveDaysLimit: free.archiveDaysLimit,
        fsrsCardLimit: free.fsrsCardLimit,
        offlinePrefetchUnlimited: false,
        expiresAtMs: expiresAtMs,
        fromServer: true,
      );
    }
    return UserEntitlement(
      tier: EntitlementTier.earlyAccessFree,
      label: earlyAccessFree.label,
      archiveDaysLimit: null,
      fsrsCardLimit: null,
      offlinePrefetchUnlimited: true,
      expiresAtMs: expiresAtMs,
      fromServer: rawTier == 'early_access_free',
    );
  }
}
