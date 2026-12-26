import 'package:english_learning_player/core/entitlements/entitlement.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  final now = DateTime.utc(2026, 12, 26, 12, 0);

  test('defaults and limits match approved Early Access / Free / Pro tiers', () {
    expect(UserEntitlement.guest.archiveDaysLimit, 0);
    expect(UserEntitlement.guest.fsrsCardLimit, 0);

    expect(UserEntitlement.earlyAccessFree.isUnlimited, isTrue);
    expect(UserEntitlement.earlyAccessFree.archiveDaysLimit, isNull);
    expect(UserEntitlement.earlyAccessFree.fsrsCardLimit, isNull);

    expect(UserEntitlement.free.isUnlimited, isFalse);
    expect(UserEntitlement.free.archiveDaysLimit, 3);
    expect(UserEntitlement.free.fsrsCardLimit, 50);

    expect(UserEntitlement.pro.isUnlimited, isTrue);
    expect(UserEntitlement.pro.offlinePrefetchUnlimited, isTrue);
  });

  test('parses server entitlement fields and degrades expired Pro to Free', () {
    final activePro = UserEntitlement.fromFirestoreFields(
      {
        'tier': 'pro',
        'expiresAtMs': now.add(const Duration(days: 7)).millisecondsSinceEpoch,
      },
      now: now,
    );
    expect(activePro.tier, EntitlementTier.pro);
    expect(activePro.fromServer, isTrue);
    expect(activePro.isUnlimited, isTrue);

    final expiredPro = UserEntitlement.fromFirestoreFields(
      {
        'tier': 'pro',
        'expiresAtMs': now
            .subtract(const Duration(minutes: 1))
            .millisecondsSinceEpoch,
      },
      now: now,
    );
    expect(expiredPro.tier, EntitlementTier.free);
    expect(expiredPro.archiveDaysLimit, 3);
    expect(expiredPro.fsrsCardLimit, 50);

    final explicitFree = UserEntitlement.fromFirestoreFields(
      {'tier': 'free'},
      now: now,
    );
    expect(explicitFree.tier, EntitlementTier.free);

    final unknown = UserEntitlement.fromFirestoreFields(
      {'tier': 'mystery_plan'},
      now: now,
    );
    expect(unknown.tier, EntitlementTier.earlyAccessFree);
    expect(unknown.fromServer, isFalse);
  });
}
