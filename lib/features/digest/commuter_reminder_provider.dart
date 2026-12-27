import 'dart:convert';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../../core/account/account_scope_providers.dart';

final class CommuterReminderPreference {
  const CommuterReminderPreference({
    this.enabled = false,
    this.hour = 8,
    this.minute = 0,
  });

  final bool enabled;
  final int hour;
  final int minute;

  String get formattedTime =>
      '${hour.toString().padLeft(2, '0')}:${minute.toString().padLeft(2, '0')}';

  CommuterReminderPreference copyWith({bool? enabled, int? hour, int? minute}) =>
      CommuterReminderPreference(
        enabled: enabled ?? this.enabled,
        hour: hour ?? this.hour,
        minute: minute ?? this.minute,
      );
}

final commuterReminderProvider =
    AsyncNotifierProvider<CommuterReminderNotifier, CommuterReminderPreference>(
      CommuterReminderNotifier.new,
    );

final class CommuterReminderNotifier
    extends AsyncNotifier<CommuterReminderPreference> {
  static String _key(String ownerId) => 'elp_commuter_reminder_$ownerId';

  @override
  Future<CommuterReminderPreference> build() async {
    final ownerId = ref.watch(accountScopeProvider).ownerId;
    try {
      final prefs = await SharedPreferences.getInstance();
      final raw = prefs.getString(_key(ownerId));
      if (raw == null) return const CommuterReminderPreference();
      final map = jsonDecode(raw);
      if (map is! Map) return const CommuterReminderPreference();
      final hour = map['hour'];
      final minute = map['minute'];
      return CommuterReminderPreference(
        enabled: map['enabled'] == true,
        hour: hour is int ? hour.clamp(5, 22) : 8,
        minute: minute is int ? minute.clamp(0, 59) : 0,
      );
    } catch (_) {
      return const CommuterReminderPreference();
    }
  }

  Future<void> setEnabled(bool enabled) async {
    final current = state.asData?.value ?? const CommuterReminderPreference();
    final updated = current.copyWith(enabled: enabled);
    state = AsyncData(updated);
    final ownerId = ref.read(accountScopeProvider).ownerId;
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setString(
        _key(ownerId),
        jsonEncode({
          'enabled': updated.enabled,
          'hour': updated.hour,
          'minute': updated.minute,
        }),
      );
    } catch (_) {
      // Non-fatal preference failure.
    }
  }
}
