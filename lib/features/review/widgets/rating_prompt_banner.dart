import 'dart:async';
import 'dart:convert';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:url_launcher/url_launcher.dart';

import '../../../core/account/account_scope_providers.dart';
import '../../listening_edition/presentation/widgets/edition_widgets.dart';
import '../domain/rating_prompt_policy.dart';

/// Calm inline banner inviting learners with a 5-day streak to leave a review.
class RatingPromptBanner extends ConsumerStatefulWidget {
  const RatingPromptBanner({
    super.key,
    required this.streakDays,
    required this.completedToday,
  });

  final int streakDays;
  final bool completedToday;

  @override
  ConsumerState<RatingPromptBanner> createState() => _RatingPromptBannerState();
}

class _RatingPromptBannerState extends ConsumerState<RatingPromptBanner> {
  static String _key(String ownerId) => 'elp_rating_prompt_$ownerId';
  bool _loaded = false;
  bool _dismissed = false;
  int? _lastPromptedAtMs;

  @override
  void initState() {
    super.initState();
    unawaited(_load());
  }

  Future<void> _load() async {
    final ownerId = ref.read(accountScopeProvider).ownerId;
    try {
      final prefs = await SharedPreferences.getInstance();
      final raw = prefs.getString(_key(ownerId));
      if (raw != null) {
        final decoded = jsonDecode(raw);
        if (decoded is Map) {
          _dismissed = decoded['dismissed'] == true;
          _lastPromptedAtMs = decoded['lastPromptedAtMs'] is int
              ? decoded['lastPromptedAtMs'] as int
              : null;
        }
      }
    } catch (_) {
      // Keep banner hidden if local preferences are unavailable.
      _dismissed = true;
    }
    if (mounted) setState(() => _loaded = true);
  }

  Future<void> _save({required bool dismissed}) async {
    final ownerId = ref.read(accountScopeProvider).ownerId;
    final nowMs = DateTime.now().millisecondsSinceEpoch;
    setState(() {
      _dismissed = dismissed;
      _lastPromptedAtMs = nowMs;
    });
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setString(
        _key(ownerId),
        jsonEncode({'dismissed': dismissed, 'lastPromptedAtMs': nowMs}),
      );
    } catch (_) {
      // Non-fatal preference failure.
    }
  }

  @override
  Widget build(BuildContext context) {
    if (!_loaded ||
        !shouldShowRatingPrompt(
          streakDays: widget.streakDays,
          completedToday: widget.completedToday,
          permanentlyDismissed: _dismissed,
          lastPromptedAtMs: _lastPromptedAtMs,
          now: DateTime.now(),
        )) {
      return const SizedBox.shrink();
    }
    return Container(
      margin: const EdgeInsets.only(top: 12),
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
      decoration: BoxDecoration(
        color: context.ink.activeSubtitle,
        border: Border.all(color: Theme.of(context).dividerColor),
      ),
      child: Wrap(
        spacing: 10,
        runSpacing: 6,
        crossAxisAlignment: WrapCrossAlignment.center,
        children: [
          Text(
            '已經連續通勤 ${widget.streakDays} 天了，ELP 有幫到你嗎？',
            style: context.meta.copyWith(color: context.ink.textPrimary),
          ),
          TextButton(
            onPressed: () {
              unawaited(_save(dismissed: true));
              unawaited(
                launchUrl(
                  Uri.https('english-learning-player-auth.web.app', '/welcome'),
                  mode: LaunchMode.externalApplication,
                ),
              );
            },
            child: const Text('前往評分'),
          ),
          TextButton(
            onPressed: () => unawaited(_save(dismissed: false)),
            child: const Text('暫時不用'),
          ),
        ],
      ),
    );
  }
}
